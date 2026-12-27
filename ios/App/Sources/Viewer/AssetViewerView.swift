import AVKit
import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// Edge-to-edge full-screen asset viewer backed by native UIKit `UIPageViewController`:
/// - 120fps horizontal paging with zero gesture competition against `UIScrollView` zoom
/// - Fluid velocity-matched interactive swipe-down dismiss over a transparent cover backdrop
/// - Swipe-up to open EXIF/Map/OCR inspector
/// - Native iOS 26 Liquid Glass navigation bar and bottom toolbar
/// - Live Photo press-and-hold playback, authenticated AVPlayer video playback, filmstrip, slideshow, and iPad shortcuts
struct AssetViewerView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var currentIndex: Int
    @State private var items: [TimelineItem]
    /// Nil as soon as the list is replaced by a stack or by similar photos.
    @State private var loadMore: (@MainActor (ViewerPresentation.Edge, String) async throws -> [TimelineItem])?
    @State private var loadMoreTask: Task<Void, Never>?
    @State private var finishedEdges: Set<ViewerPresentation.Edge> = []
    /// How many photos were added in front, so that the filmstrip can keep its cells.
    @State private var prependedCount = 0
    @State private var chromeVisible = true
    @State private var isInteractiveDragging = false
    @State private var detailCache: [String: Asset] = [:]
    @State private var enteredMetadata: [String: EnteredMetadata] = [:]
    /// Hearts set here. They win over details that were requested before the tap.
    @State private var chosenFavorites: [String: Bool] = [:]
    @State private var favoriteTask: Task<Void, Never>?
    /// What the server last confirmed, for when a change fails.
    @State private var savedFavorites: [String: Bool] = [:]
    /// A stack's new cover takes over the place of the old one; paging still goes by the photo that was there first.
    @State private var replacedIDs: [String: String] = [:]
    @State private var playback = VideoPlayback()
    @State private var change: PhotoChange?
    @State private var isAskingAboutChange = false
    @State private var isPreparingChange = false
    @State private var needsPIN = false
    @State private var showInspector = false
    @State private var showAddToAlbum = false
    @State private var showSimilarSheet = false
    @State private var showStackSheet = false
    @State private var showEditSheet = false
    @State private var showShareLink = false
    @State private var isSlideshowActive = false
    @State private var slideshowInterval: TimeInterval = 4.0
    @State private var shareFileURL: URL?
    @State private var isPreparingExport = false
    @State private var favoriteBounce = 0

    init(presentation: ViewerPresentation) {
        _currentIndex = State(initialValue: min(max(presentation.initialIndex, 0), max(presentation.items.count - 1, 0)))
        _items = State(initialValue: presentation.items)
        _loadMore = State(initialValue: presentation.loadMore)
    }

    private var currentItem: TimelineItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    private var currentAsset: Asset? {
        guard let id = currentItem?.id else { return nil }
        return detailCache[id]
    }

    private var isOwn: Bool {
        appState.isOwn(currentAsset?.ownerId ?? currentItem?.ownerID)
    }

    private var isTrashed: Bool {
        currentAsset?.isTrashed ?? currentItem?.isTrashed ?? false
    }

    private var visibility: AssetVisibility {
        currentAsset?.effectiveVisibility ?? currentItem?.visibility ?? .timeline
    }

    private var isLocked: Bool { visibility == .locked }
    private var canEdit: Bool { isOwn && !isTrashed }

    /// Photos in the Locked Folder never reach the Trash screen, and a server without Trash erases them anyway.
    private var isDeletionPermanent: Bool {
        isTrashed || isLocked || !appState.isTrashEnabled
    }

    /// Immich 3 lets people share only their own and their partners' photos.
    private var canCreateShareLink: Bool {
        if isOwn { return true }
        let ownerID = currentAsset?.ownerId ?? currentItem?.ownerID
        let version = appState.activeAccount?.serverVersion ?? ""
        let major = Int(version.drop { !$0.isNumber }.prefix { $0.isNumber }) ?? 0
        return major >= 4 || appState.partners.contains { $0.id == ownerID }
    }

    /// The photo on screen, when its original should replace the server's preview for the sake of HDR.
    private var hdrItemID: String? {
        guard let asset = currentAsset, asset.mayContainHDR, appState.backupService.allowsLargeDownloads
        else { return nil }
        return asset.id
    }

    private var shouldShowChrome: Bool {
        chromeVisible && !isSlideshowActive && !isInteractiveDragging
    }

    var body: some View {
        viewer
            .sheet(isPresented: $showEditSheet) {
                if let item = currentItem, let asset = currentAsset {
                    AssetEditSheet(item: item, asset: asset) { photoEdited(asset, fresh: $0) }
                }
            }
            .sheet(isPresented: $showInspector) {
                if let item = currentItem {
                    AssetInspectorSheet(
                        item: item,
                        asset: detailCache[item.id],
                        entered: enteredMetadata[item.id],
                        canEdit: canEdit,
                        loadDetails: { _ = try await details(of: item.id) },
                        onAssetUpdated: { store($0) },
                        onMetadataEntered: { metadataEntered($0, $1) },
                        onTagsChanged: { await reloadDetails(of: item.id) }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    // The default glass is hard to read over a bright photo.
                    .presentationBackground(.thickMaterial)
                }
            }
            .sheet(isPresented: $showAddToAlbum) {
                if let item = currentItem {
                    AddToAlbumPickerSheet(assetIDs: [item.id])
                }
            }
            .sheet(isPresented: $showShareLink) {
                if let item = currentItem {
                    ShareLinkSheet(item: item)
                        .presentationDetents([.medium, .large])
                }
            }
            .sheet(isPresented: $showSimilarSheet) {
                if let item = currentItem {
                    SimilarPhotosSheet(sourceAssetID: item.id) { selectedItems, idx in
                        showSimilarSheet = false
                        replaceItems(selectedItems, index: idx)
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: $showStackSheet) {
                if let stackID = currentAsset?.stack?.id {
                    StackDetailSheet(stackID: stackID) { selectedItems, idx in
                        showStackSheet = false
                        replaceItems(selectedItems, index: idx)
                    } onUnstacked: {
                        showStackSheet = false
                        detailCache = [:]
                        if let item = currentItem { Task { await reloadDetails(of: item.id) } }
                        appState.notifyLibraryChanged()
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: Binding(
                get: { shareFileURL != nil },
                set: { if !$0 { shareFileURL = nil } }
            )) {
                if let url = shareFileURL {
                    ActivityShareSheet(items: [url])
                }
            }
            .confirmationDialog(
                change?.title ?? "",
                isPresented: $isAskingAboutChange,
                titleVisibility: .visible,
                presenting: change
            ) { change in
                if change.stackMembers.isEmpty {
                    Button(change.confirmTitle, role: change.role) {
                        Task { await perform(change, onWholeStack: false) }
                    }
                } else {
                    Button("Only This Photo", role: change.role) {
                        Task { await perform(change, onWholeStack: false) }
                    }
                    Button("All \(change.stackMembers.count) Photos", role: change.role) {
                        Task { await perform(change, onWholeStack: true) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { change in
                if let message = change.message(isTrashOff: !appState.isTrashEnabled) { Text(message) }
            }
            .alert("Create a PIN First", isPresented: $needsPIN) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The Locked Folder opens with a PIN, and your Immich account has none yet. Open Locked Folder in Collections to create one, then move the photo.")
            }
    }

    private var viewer: some View {
        NavigationStack {
            ZStack {
                if !items.isEmpty,
                   let account = appState.activeAccount,
                   let client = appState.activeClient
                {
                    AssetPagerView(
                        items: items,
                        currentIndex: currentIndex,
                        accountID: account.id,
                        client: client,
                        imagePipeline: appState.imagePipeline,
                        playback: playback,
                        hdrItemID: hdrItemID,
                        onPageChanged: { showPage($0, id: $1) },
                        onSingleTap: {
                            if isSlideshowActive {
                                stopSlideshow()
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    chromeVisible.toggle()
                                }
                            }
                        },
                        onInteractiveDragChanged: { dragging in
                            if isInteractiveDragging != dragging {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isInteractiveDragging = dragging
                                }
                            }
                        },
                        onInteractiveDismissComplete: {
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) { dismiss() }
                        },
                        onSwipeUpInspector: {
                            Haptics.lightImpact()
                            showInspector = true
                        }
                    )
                    .ignoresSafeArea()
                } else {
                    Color.black.ignoresSafeArea()
                }

                if isSlideshowActive {
                    VStack {
                        Spacer()
                        slideshowControlPill
                            .padding(.bottom, 22)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if let failure = playback.failure, failure.itemID == currentItem?.id {
                    VStack(spacing: 10) {
                        Label("Unable to Play", systemImage: "play.slash.fill")
                            .font(.headline)
                        Text(failure.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Try Again") { playback.tryAgain() }
                            .buttonStyle(.bordered)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(32)
                }

                if isPreparingExport {
                    ProgressView("Downloading Original…")
                        .padding(18)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .background(Color.clear)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if shouldShowChrome {
                    VStack(spacing: 10) {
                        if let id = playback.itemID, id == currentItem?.id, playback.failure?.itemID != id {
                            VideoControlsBar(playback: playback)
                        }
                        if items.count > 1 {
                            filmstripBar
                        }
                    }
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .bottomBar)
            .toolbarVisibility(shouldShowChrome ? .visible : .hidden, for: .navigationBar, .bottomBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Haptics.softImpact()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }

                ToolbarItem(placement: .principal) {
                    titleView
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    // Only the owner can open a stack.
                    if canEdit, let stack = currentAsset?.stack, stack.assetCount > 1 {
                        Button {
                            Haptics.selection()
                            showStackSheet = true
                        } label: {
                            Label("\(stack.assetCount)", systemImage: "square.stack.fill")
                        }
                        .accessibilityLabel("Photo Stack (\(stack.assetCount))")
                    }

                    Menu {
                        menuItems
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("More Actions")
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    if isTrashed {
                        Button {
                            Task { await restoreCurrent() }
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .accessibilityLabel("Restore")
                    } else {
                        Button {
                            Haptics.softImpact()
                            Task { await shareOriginalFile() }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share")
                    }

                    Spacer()

                    if canEdit {
                        Button {
                            toggleFavoriteCurrent()
                        } label: {
                            let isFav = currentItem?.isFavorite ?? false
                            Image(systemName: isFav ? "heart.fill" : "heart")
                                .foregroundStyle(isFav ? .red : .primary)
                                .symbolEffect(.bounce, value: favoriteBounce)
                        }
                        .accessibilityLabel("Favorite")

                        Spacer()
                    }

                    Button {
                        Haptics.lightImpact()
                        showInspector = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("Info")

                    if isOwn {
                        Spacer()

                        Button(role: .destructive) {
                            Haptics.warning()
                            Task { await prepare(isDeletionPermanent ? .delete : .trash) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel(isDeletionPermanent ? "Delete Permanently" : "Delete")
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if shouldShowChrome && currentItem?.isLivePhoto == true {
                    Label("LIVE", systemImage: "livephoto")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.leading, 16)
                        .padding(.top, 8)
                }
            }
            .containerBackground(.clear, for: .navigation)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!shouldShowChrome)
        .focusable()
        .onKeyPress(.leftArrow) {
            if currentIndex > 0 {
                currentIndex -= 1
                Haptics.selection()
            }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            if currentIndex + 1 < items.count {
                currentIndex += 1
                Haptics.selection()
            }
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "fF")) { _ in
            toggleFavoriteCurrent()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "iI")) { _ in
            showInspector.toggle()
            return .handled
        }
        .task(id: currentItem?.id) {
            if let item = currentItem { _ = try? await details(of: item.id) }
            guard !Task.isCancelled else { return }
            await prefetchAdjacentPreviews()
        }
        .task(id: slideID) { await waitForNextSlide() }
        .onChange(of: [currentIndex, items.count], initial: true) { loadMoreIfNeeded() }
        .onChange(of: showInspector) { _, isShown in
            if isShown, isSlideshowActive { stopSlideshow() }
        }
        .onDisappear {
            loadMoreTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            VideoPlayback.releaseSound()
        }
    }

    private var titleView: some View {
        VStack(spacing: 1) {
            if let title = formattedCaptureHeader {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            if let location = currentLocation {
                Text(location)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
    }

    @ViewBuilder
    private var menuItems: some View {
        if isTrashed {
            Button("Restore", systemImage: "arrow.uturn.backward") {
                Task { await restoreCurrent() }
            }
            Button("Delete Permanently", systemImage: "trash", role: .destructive) {
                Task { await prepare(.delete) }
            }
        } else if isLocked {
            Button("Save Original to Photos", systemImage: "square.and.arrow.down") {
                Task { await saveCurrentToPhotoLibrary() }
            }
            Button("Share", systemImage: "square.and.arrow.up") {
                Task { await shareOriginalFile() }
            }
            Divider()
            Button("Remove from Locked Folder", systemImage: "lock.open") {
                Task { await prepare(.unlock) }
            }
            Button("Delete Permanently", systemImage: "trash", role: .destructive) {
                Task { await prepare(.delete) }
            }
        } else {
            if isOwn, currentAsset?.isEditable == true {
                Button("Edit (Crop & Rotate)", systemImage: "crop.rotate") {
                    Haptics.selection()
                    showEditSheet = true
                }
            }
            if items.count > 1 {
                Button("Start Slideshow", systemImage: "play.rectangle.on.rectangle") {
                    startSlideshow()
                }
            }
            if appState.supportsSmartSearch {
                Button("Find Similar Photos", systemImage: "sparkles.rectangle.stack") {
                    Haptics.selection()
                    showSimilarSheet = true
                }
            }
            Button("Add to Album", systemImage: "rectangle.stack.badge.plus") {
                showAddToAlbum = true
            }
            Button("Save Original to Photos", systemImage: "square.and.arrow.down") {
                Task { await saveCurrentToPhotoLibrary() }
            }
            if canCreateShareLink {
                Button("Create Share Link", systemImage: "link") {
                    showShareLink = true
                }
            }
            if isOwn {
                Divider()
                if visibility == .archive {
                    Button("Unarchive", systemImage: "tray.and.arrow.up") {
                        Task { await prepare(.unarchive) }
                    }
                } else {
                    Button("Archive", systemImage: "archivebox") {
                        Task { await prepare(.archive) }
                    }
                }
                // The folder opens only in a session, never with an API key.
                if appState.activeAccount?.authMethod == .sessionToken {
                    Button("Move to Locked Folder", systemImage: "lock") {
                        Task { await prepare(.lock) }
                    }
                }
            }
        }
    }

    private var filmstripBar: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        // Positions, not items: copying a library of 50,000 on every change of the toolbar is slow.
                        // Counted from the first photo shown, so cells stay the same when others are added in front.
                        ForEach(-prependedCount..<(items.count - prependedCount), id: \.self) { position in
                            filmstripCell(at: position + prependedCount)
                                .id(position)
                        }
                    }
                    .padding(.horizontal, 24)
                    .frame(minWidth: geo.size.width)
                }
                .onChange(of: [currentIndex, items.count]) { old, new in
                    if old[1] == new[1] {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(currentIndex - prependedCount, anchor: .center)
                        }
                    } else {
                        proxy.scrollTo(currentIndex - prependedCount, anchor: .center)
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentIndex - prependedCount, anchor: .center)
                }
            }
        }
        .frame(height: 46)
    }

    @ViewBuilder
    private func filmstripCell(at index: Int) -> some View {
        if items.indices.contains(index) {
            let item = items[index]
            let isSelected = index == currentIndex
            Button {
                Haptics.selection()
                currentIndex = index
            } label: {
                AsyncAssetImage(
                    resourceID: item.id,
                    variant: .thumbnail,
                    thumbhash: item.thumbhash,
                    maxPixelSize: 120,
                    isPrivate: item.visibility == .locked
                )
                .frame(width: isSelected ? 40 : 28, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.white : Color.clear, lineWidth: 2)
                )
                .padding(.horizontal, isSelected ? 4 : 0)
                .animation(.spring(duration: 0.24, bounce: 0.15), value: isSelected)
            }
            .buttonStyle(.plain)
        }
    }

    private var formattedCaptureHeader: String? {
        (currentItem.flatMap { enteredMetadata[$0.id]?.date } ?? currentAsset?.captureDate ?? currentItem?.captureDate)?
            .wallClockFormatted(date: .abbreviated, time: .shortened)
    }

    private var currentLocation: String? {
        guard let item = currentItem else { return nil }
        let parts = [item.city, item.country].compactMap { $0 }.filter { !$0.isEmpty }
        return enteredMetadata[item.id].placeName(
            or: currentAsset?.exifInfo?.locationSummary ?? (parts.isEmpty ? nil : parts.joined(separator: ", "))
        )
    }

    // MARK: - The list

    /// By id: the pager may still count without photos that were just added in front.
    private func showPage(_ index: Int, id: String) {
        let position = items.indices.contains(index) && items[index].id == id
            ? index
            : items.firstIndex { $0.id == id }
        if let position, position != currentIndex { currentIndex = position }
    }

    private func replaceItems(_ newItems: [TimelineItem], index: Int) {
        loadMoreTask?.cancel()
        loadMore = nil
        prependedCount = 0
        items = newItems
        currentIndex = index
    }

    private func isUnfinished(_ edge: ViewerPresentation.Edge) -> Bool {
        loadMore != nil && !finishedEdges.contains(edge)
    }

    private var edgeToLoad: ViewerPresentation.Edge? {
        let margin = 30
        if currentIndex >= items.count - margin, isUnfinished(.end) { return .end }
        if currentIndex < margin, isUnfinished(.start) { return .start }
        return nil
    }

    /// One request at a time; a failed one is repeated while the end is still near.
    private func loadMoreIfNeeded() {
        guard let loadMore, loadMoreTask == nil, edgeToLoad != nil else { return }
        loadMoreTask = Task {
            defer { loadMoreTask = nil }
            while !Task.isCancelled, let edge = edgeToLoad,
                  let next = edge == .start ? items.first?.id : items.last?.id
            {
                do {
                    let more = try await loadMore(edge, replacedIDs[next] ?? next)
                    guard !Task.isCancelled else { return }
                    let known = Set(items.map(\.id))
                    let fresh = more.filter { !known.contains($0.id) }
                    if fresh.isEmpty {
                        finishedEdges.insert(edge)
                    } else if edge == .end {
                        items += fresh
                    } else {
                        items = fresh + items
                        currentIndex += fresh.count
                        prependedCount += fresh.count
                    }
                } catch {
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private func removeFromViewer(_ ids: Set<String>) {
        let remaining = items.filter { !ids.contains($0.id) }
        guard !remaining.isEmpty else {
            dismiss()
            return
        }
        let removedBefore = items[..<currentIndex].count { ids.contains($0.id) }
        items = remaining
        currentIndex = min(currentIndex - removedBefore, remaining.count - 1)
    }

    /// By id: the user may have swiped on, or the item may be gone, by the time the server has answered.
    private func updateItem(_ id: String, _ change: (inout TimelineItem) -> Void) {
        let index = items.indices.contains(currentIndex) && items[currentIndex].id == id
            ? currentIndex
            : items.firstIndex { $0.id == id }
        if let index { change(&items[index]) }
    }

    // MARK: - Details

    private func details(of id: String) async throws -> Asset {
        if let known = detailCache[id] { return known }
        guard let client = appState.activeClient else { throw ImmichError.unauthorized }
        let asset = try await client.fetchAsset(id: id)
        // Another request may have been faster, and its answer edited since.
        if let known = detailCache[id] { return known }
        store(asset)
        return asset
    }

    private func reloadDetails(of id: String) async {
        guard let client = appState.activeClient else { return }
        if let asset = try? await client.fetchAsset(id: id) {
            store(asset)
        } else {
            // Better nothing than the old state: Info then offers to try again.
            detailCache[id] = nil
        }
    }

    private func store(_ asset: Asset) {
        var asset = asset
        if let isFavorite = chosenFavorites[asset.id] { asset.isFavorite = isFavorite }
        detailCache[asset.id] = asset
        let item = TimelineItem(asset: asset)
        updateItem(asset.id) { $0 = item }
    }

    private func prefetchAdjacentPreviews() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        let keys = [-1, 1, -2, 2]
            .map { currentIndex + $0 }
            .filter { items.indices.contains($0) && !items[$0].isVideo }
            .map { items[$0].imageKey(.preview, maxPixelSize: 2400, accountID: account.id) }
        if !keys.isEmpty {
            await appState.imagePipeline.prefetch(keys: keys, client: client)
        }
    }

    // MARK: - Changing the photo

    private func toggleFavoriteCurrent() {
        guard canEdit, let id = currentItem?.id, let isFavorite = currentItem?.isFavorite,
              let client = appState.activeClient
        else { return }
        let next = !isFavorite
        if savedFavorites[id] == nil { savedFavorites[id] = isFavorite }
        setFavorite(next, for: id)
        favoriteBounce += 1
        Haptics.favorite(added: next)
        // One after the other, so that quick taps reach the server in order.
        let previous = favoriteTask
        favoriteTask = Task {
            await previous?.value
            do {
                _ = try await client.updateAsset(id: id, update: UpdateAssetRequest(isFavorite: next))
                savedFavorites[id] = next
                appState.libraryChanged(.favorite(next), assetIDs: [id])
            } catch {
                if chosenFavorites[id] == next, let saved = savedFavorites[id] { setFavorite(saved, for: id) }
                Haptics.error()
                appState.showError(error)
            }
        }
    }

    private func setFavorite(_ isFavorite: Bool, for id: String) {
        chosenFavorites[id] = isFavorite
        detailCache[id]?.isFavorite = isFavorite
        updateItem(id) { $0.isFavorite = isFavorite }
    }

    /// Collects what the question has to say, then asks it. Archiving a single photo needs no question.
    private func prepare(_ kind: PhotoChange.Kind) async {
        guard let item = currentItem, let client = appState.activeClient, !isPreparingChange else { return }
        isPreparingChange = true
        defer { isPreparingChange = false }
        var next = PhotoChange(kind: kind, itemID: item.id)
        do {
            if kind == .lock {
                let status = try await client.fetchAuthStatus()
                guard status.pinCode else {
                    needsPIN = true
                    return
                }
            }
            if kind != .unarchive, !isTrashed, !isLocked,
               // Fresh: the cover may have changed since the details were loaded.
               let stack = try await client.fetchAsset(id: item.id).stack, stack.primaryAssetId == item.id
            {
                let members = try await StackActions.memberIDs(of: stack.id, client: client)
                if members.count > 1 { (next.stackID, next.stackMembers) = (stack.id, members) }
            }
        } catch {
            Haptics.error()
            report(error)
            return
        }
        guard currentItem?.id == item.id else { return }
        if kind == .unarchive || (kind == .archive && next.stackMembers.isEmpty) {
            await perform(next, onWholeStack: false)
        } else {
            change = next
            isAskingAboutChange = true
        }
    }

    private func perform(_ change: PhotoChange, onWholeStack: Bool) async {
        guard let client = appState.activeClient else { return }
        let ids = onWholeStack ? Array(Set(change.stackMembers + [change.itemID])) : [change.itemID]
        var newCover: String?
        do {
            if !onWholeStack, let stackID = change.stackID {
                newCover = try await StackActions.handOverCover(of: stackID, from: change.itemID, client: client)
            }
            switch change.kind {
            case .trash, .delete:
                try await client.deleteAssets(ids: ids, force: change.kind == .delete)
            case .archive, .unarchive, .lock, .unlock:
                try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, visibility: change.visibility))
            }
        } catch {
            Haptics.error()
            report(error)
            return
        }
        Haptics.success()
        appState.libraryChanged(change.libraryChange, assetIDs: ids)
        appState.showToast(
            ids.count > 1 ? "\(counted(ids.count, "Photo")): \(change.doneMessage)" : change.doneMessage,
            icon: change.doneIcon
        )

        // Their stack has another cover or fewer photos now.
        for id in change.stackMembers where !ids.contains(id) { detailCache[id] = nil }
        if change.kind == .archive || change.kind == .unarchive {
            for id in ids {
                detailCache[id]?.visibility = change.visibility
                detailCache[id]?.isArchived = change.kind == .archive
                updateItem(id) { $0.visibility = change.visibility }
            }
            if change.stackID != nil { await reloadDetails(of: change.itemID) }
            return
        }
        ids.forEach { detailCache[$0] = nil }
        // The stack's new cover takes the place of the old one.
        if let next = newCover, !items.contains(where: { $0.id == next }),
           let cover = try? await client.fetchAsset(id: next)
        {
            replacedIDs[next] = replacedIDs[change.itemID] ?? change.itemID
            updateItem(change.itemID) { $0 = TimelineItem(asset: cover) }
            detailCache[next] = cover
        } else {
            removeFromViewer(Set(ids))
        }
    }

    private func report(_ error: any Error) {
        if TimelineModel.isLostElevation(error) {
            // Closes the viewer as well.
            appState.lockLockedFolder()
            appState.showToast("The Locked Folder has locked itself. Enter your PIN again.", icon: "lock.fill")
        } else {
            appState.showError(error)
        }
    }

    private func restoreCurrent() async {
        guard let id = currentItem?.id, let client = appState.activeClient else { return }
        do {
            _ = try await client.restoreAssets(ids: [id])
            Haptics.success()
            appState.libraryChanged(.restored, assetIDs: [id])
            appState.showToast("Restored", icon: "arrow.uturn.backward")
            removeFromViewer([id])
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func photoEdited(_ old: Asset, fresh: Asset?) {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        let (id, thumbhash) = (old.id, old.thumbhash)
        Task {
            var asset = fresh
            if asset == nil {
                asset = await client.asset(id, changedWithin: .seconds(120)) { $0.thumbhash != thumbhash }
            }
            await appState.imagePipeline.refreshAsset(id, accountID: accountID, client: client, version: asset?.thumbhash)
            guard appState.activeAccount?.id == accountID else { return }
            if let asset { store(asset) }
            appState.libraryChanged(.edited, assetIDs: [id])
        }
    }

    /// Shows the entered values until the server's jobs have stored the new date and looked up the new place.
    private func metadataEntered(_ updated: Asset, _ new: EnteredMetadata) {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        let id = updated.id
        var entered = new
        entered.date = new.date ?? enteredMetadata[id]?.date
        entered.place = new.place ?? enteredMetadata[id]?.place
        enteredMetadata[id] = entered
        store(updated)
        let changesDate = new.date != nil
        Task { [entered] in
            let isDone = await client.asset(id, changedWithin: .seconds(60)) {
                changesDate ? $0.localDateTime != updated.localDateTime : $0.updatedAt != updated.updatedAt
            } != nil
            // The place is written right after the date.
            try? await Task.sleep(for: .seconds(1))
            guard appState.activeAccount?.id == accountID else { return }
            if isDone, enteredMetadata[id]?.id == entered.id, let fresh = try? await client.fetchAsset(id: id) {
                enteredMetadata[id] = nil
                store(fresh)
            }
            appState.libraryChanged(.edited, assetIDs: [id])
        }
    }

    // MARK: - Share and save

    private func shareOriginalFile() async {
        await export { client, asset in
            shareFileURL = try await MediaPlaybackFactory.downloadOriginalToTemporaryFile(
                assetID: asset.id,
                suggestedFilename: asset.originalFileName,
                edited: asset.isEdited ?? false,
                client: client
            )
        }
    }

    private func saveCurrentToPhotoLibrary() async {
        await export { client, asset in
            let fileURL = try await MediaPlaybackFactory.downloadOriginalToTemporaryFile(
                assetID: asset.id,
                suggestedFilename: asset.originalFileName,
                client: client
            )
            var motionURL: URL?
            if let motionID = asset.livePhotoVideoId, let motion = try? await client.fetchAsset(id: motionID) {
                motionURL = try? await MediaPlaybackFactory.downloadOriginalToTemporaryFile(
                    assetID: motionID,
                    suggestedFilename: motion.originalFileName,
                    client: client
                )
            }
            let isComplete = try await MediaPlaybackFactory.saveToPhotoLibrary(
                fileURL: fileURL,
                isVideo: asset.isVideo,
                motionURL: motionURL
            )
            Haptics.success()
            if asset.isLivePhoto, motionURL == nil || !isComplete {
                appState.showToast("Saved as a still photo, without the motion", icon: "photo")
            } else {
                appState.showToast("Saved to Apple Photos", icon: "checkmark.circle.fill")
            }
        }
    }

    /// The details come first: they hold the file's real name and tell whether it was edited.
    private func export(_ work: @MainActor (ImmichClient, Asset) async throws -> Void) async {
        guard let id = currentItem?.id, let client = appState.activeClient, !isPreparingExport else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }
        do {
            try await work(client, details(of: id))
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    // MARK: - Slideshow

    private var slideshowControlPill: some View {
        HStack(spacing: 16) {
            Menu {
                Button("Fast (3s)") { slideshowInterval = 3.0 }
                Button("Normal (4s)") { slideshowInterval = 4.0 }
                Button("Relaxed (7s)") { slideshowInterval = 7.0 }
            } label: {
                Label("\(Int(slideshowInterval))s", systemImage: "timer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }

            Divider().frame(height: 16)

            Button {
                stopSlideshow()
            } label: {
                Label("Stop Slideshow", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
    }

    private func startSlideshow() {
        Haptics.lightImpact()
        UIApplication.shared.isIdleTimerDisabled = true
        withAnimation(.easeInOut(duration: 0.25)) {
            isSlideshowActive = true
            chromeVisible = false
        }
        if currentItem?.isVideo == true { playback.play() }
    }

    private func stopSlideshow() {
        Haptics.softImpact()
        UIApplication.shared.isIdleTimerDisabled = false
        withAnimation(.easeInOut(duration: 0.25)) {
            isSlideshowActive = false
            chromeVisible = true
        }
    }

    private var hasVideoEnded: Bool {
        playback.hasEnded && playback.itemID == currentItem?.id
    }

    /// How long the current slide stays. A video plays to its end; the limit is for one that does not load.
    private var slideDuration: TimeInterval {
        guard let item = currentItem, item.isVideo else { return slideshowInterval }
        return hasVideoEnded ? 0.5 : (item.duration?.seconds ?? 0) + 30
    }

    /// The wait starts over whenever one of these changes.
    private var slideID: [String] {
        [isSlideshowActive.description, slideDuration.description, currentItem?.id ?? ""]
    }

    private func waitForNextSlide() async {
        guard isSlideshowActive, items.count > 1 else { return }
        try? await Task.sleep(for: .seconds(slideDuration))
        // The next month may still be loading. Without a connection the show starts over.
        for _ in 0..<20 where currentIndex == items.count - 1 && isUnfinished(.end) {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled, isSlideshowActive, !items.isEmpty else { return }
        currentIndex = (currentIndex + 1) % items.count
    }
}

/// A change of the photo on screen, asked about before it happens.
private struct PhotoChange {
    enum Kind { case trash, delete, archive, unarchive, lock, unlock }

    let kind: Kind
    let itemID: String
    /// Set when the photo is the cover of a stack: the timeline would hide the other photos along with it.
    var stackID: String?
    var stackMembers: [String] = []

    var title: String {
        switch kind {
        case .trash: "Move to Trash?"
        case .delete: "Delete Permanently?"
        case .archive: "Archive?"
        case .unarchive: "Unarchive?"
        case .lock: "Move to Locked Folder?"
        case .unlock: "Remove from Locked Folder?"
        }
    }

    var confirmTitle: String {
        switch kind {
        case .trash: "Move to Trash"
        case .delete: "Delete Permanently"
        case .archive: "Archive"
        case .unarchive: "Unarchive"
        case .lock: "Move to Locked Folder"
        case .unlock: "Remove from Locked Folder"
        }
    }

    var role: ButtonRole? {
        kind == .trash || kind == .delete ? .destructive : nil
    }

    func message(isTrashOff: Bool) -> String? {
        var parts: [String] = []
        switch kind {
        case .delete:
            if isTrashOff { parts.append("Trash is turned off on your server.") }
            parts.append("The original is deleted from your Immich server and can’t be restored.")
        case .lock:
            parts.append("It is taken out of all albums and shown only in the Locked Folder.")
        case .unlock:
            parts.append("It appears in your library and in searches again.")
        case .trash, .archive, .unarchive:
            break
        }
        if !stackMembers.isEmpty {
            parts.append("This photo is the cover of a stack of \(stackMembers.count).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    var visibility: AssetVisibility {
        switch kind {
        case .archive: .archive
        case .lock: .locked
        case .trash, .delete, .unarchive, .unlock: .timeline
        }
    }

    var libraryChange: LibraryChange.Kind {
        switch kind {
        case .trash: .trashed
        case .delete: .deleted
        case .archive, .unarchive, .lock, .unlock: .visibility(visibility)
        }
    }

    var doneMessage: String {
        switch kind {
        case .trash: "Moved to Trash"
        case .delete: "Deleted permanently"
        case .archive: "Archived"
        case .unarchive: "Unarchived"
        case .lock: "Moved to Locked Folder"
        case .unlock: "Removed from Locked Folder"
        }
    }

    var doneIcon: String {
        switch kind {
        case .trash, .delete: "trash.fill"
        case .archive, .unarchive: "archivebox.fill"
        case .lock: "lock.fill"
        case .unlock: "lock.open.fill"
        }
    }
}

// MARK: - Native UIKit Pager + Smooth Interactive Swipe-to-Dismiss

private protocol ViewerPageController: UIViewController {
    var pageIndex: Int { get }
    var itemID: String { get }
    var isZoomedIn: Bool { get }
    /// Loads the picture again when the photo was edited.
    func update(to item: TimelineItem)
}

private extension TimelineItem {
    func imageKey(
        _ variant: ImagePipeline.RequestKey.Variant,
        maxPixelSize: Int,
        accountID: UUID
    ) -> ImagePipeline.RequestKey {
        ImagePipeline.RequestKey(
            accountID: accountID,
            resourceID: id,
            variant: variant,
            maxPixelSize: maxPixelSize,
            isPrivate: visibility == .locked,
            version: thumbhash
        )
    }

    func showsSamePage(as other: TimelineItem) -> Bool {
        id == other.id && isVideo == other.isVideo && livePhotoVideoId == other.livePhotoVideoId
    }
}

private struct AssetPagerView: UIViewControllerRepresentable {
    let items: [TimelineItem]
    let currentIndex: Int
    let accountID: UUID
    let client: ImmichClient
    let imagePipeline: ImagePipeline
    let playback: VideoPlayback
    let hdrItemID: String?
    let onPageChanged: (Int, String) -> Void
    let onSingleTap: () -> Void
    let onInteractiveDragChanged: (Bool) -> Void
    let onInteractiveDismissComplete: () -> Void
    let onSwipeUpInspector: () -> Void

    func makeUIViewController(context: Context) -> AssetPagerContainerViewController {
        AssetPagerContainerViewController(
            items: items,
            initialIndex: currentIndex,
            accountID: accountID,
            client: client,
            imagePipeline: imagePipeline,
            playback: playback,
            onPageChanged: onPageChanged,
            onSingleTap: onSingleTap,
            onInteractiveDragChanged: onInteractiveDragChanged,
            onInteractiveDismissComplete: onInteractiveDismissComplete,
            onSwipeUpInspector: onSwipeUpInspector
        )
    }

    func updateUIViewController(_ uiViewController: AssetPagerContainerViewController, context: Context) {
        uiViewController.sync(
            items: items,
            targetIndex: currentIndex,
            onPageChanged: onPageChanged,
            onSingleTap: onSingleTap,
            onInteractiveDragChanged: onInteractiveDragChanged,
            onInteractiveDismissComplete: onInteractiveDismissComplete,
            onSwipeUpInspector: onSwipeUpInspector
        )
        uiViewController.showHDR(itemID: hdrItemID)
    }
}

@MainActor
private final class AssetPagerContainerViewController: UIViewController,
    UIPageViewControllerDataSource,
    UIPageViewControllerDelegate,
    UIGestureRecognizerDelegate
{
    private var items: [TimelineItem]
    private var currentIndex: Int
    private let accountID: UUID
    private let client: ImmichClient
    private let imagePipeline: ImagePipeline
    private let playback: VideoPlayback

    private var onPageChanged: (Int, String) -> Void
    private var onSingleTap: () -> Void
    private var onInteractiveDragChanged: (Bool) -> Void
    private var onInteractiveDismissComplete: () -> Void
    private var onSwipeUpInspector: () -> Void

    private let backdropView: UIView = {
        let v = UIView()
        v.backgroundColor = .black
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private lazy var pageViewController: UIPageViewController = {
        let pvc = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 20]
        )
        pvc.dataSource = self
        pvc.delegate = self
        pvc.view.backgroundColor = .clear
        return pvc
    }()

    private lazy var verticalPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleVerticalPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    private var isDismissing = false
    private var isAnimatingPageChange = false
    /// A change that arrived while pages were moving; applied by `pendingChangeTask` once they rest.
    private var pendingIndex: Int?
    private var pendingItemsChanged = false
    private var pendingNeighborChange = false
    private var pendingChangeTask: Task<Void, Never>?

    init(
        items: [TimelineItem],
        initialIndex: Int,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        playback: VideoPlayback,
        onPageChanged: @escaping (Int, String) -> Void,
        onSingleTap: @escaping () -> Void,
        onInteractiveDragChanged: @escaping (Bool) -> Void,
        onInteractiveDismissComplete: @escaping () -> Void,
        onSwipeUpInspector: @escaping () -> Void
    ) {
        self.items = items
        self.currentIndex = min(max(initialIndex, 0), max(items.count - 1, 0))
        self.accountID = accountID
        self.client = client
        self.imagePipeline = imagePipeline
        self.playback = playback
        self.onPageChanged = onPageChanged
        self.onSingleTap = onSingleTap
        self.onInteractiveDragChanged = onInteractiveDragChanged
        self.onInteractiveDismissComplete = onInteractiveDismissComplete
        self.onSwipeUpInspector = onSwipeUpInspector
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        view.addSubview(backdropView)
        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        addChild(pageViewController)
        pageViewController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageViewController.view)
        NSLayoutConstraint.activate([
            pageViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            pageViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pageViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        pageViewController.didMove(toParent: self)

        if let initialPage = makePage(at: currentIndex) {
            pageViewController.setViewControllers([initialPage], direction: .forward, animated: false)
        }

        view.addGestureRecognizer(verticalPanGesture)
    }

    func sync(
        items newItems: [TimelineItem],
        targetIndex: Int,
        onPageChanged: @escaping (Int, String) -> Void,
        onSingleTap: @escaping () -> Void,
        onInteractiveDragChanged: @escaping (Bool) -> Void,
        onInteractiveDismissComplete: @escaping () -> Void,
        onSwipeUpInspector: @escaping () -> Void
    ) {
        self.onPageChanged = onPageChanged
        self.onSingleTap = onSingleTap
        self.onInteractiveDragChanged = onInteractiveDragChanged
        self.onInteractiveDismissComplete = onInteractiveDismissComplete
        self.onSwipeUpInspector = onSwipeUpInspector

        let target = min(max(targetIndex, 0), max(newItems.count - 1, 0))

        // Photos added or removed elsewhere in the list only change the number of the page on screen.
        if pendingIndex == nil, items.indices.contains(currentIndex), newItems.indices.contains(target),
           newItems[target].showsSamePage(as: items[currentIndex])
        {
            let oldNeighbors = neighborIDs(of: currentIndex)
            items = newItems
            currentIndex = target
            updateCurrentPage()
            if neighborIDs(of: target) != oldNeighbors {
                pendingNeighborChange = true
                applyPendingChangeWhenIdle()
            }
            return
        }

        let itemsChanged = newItems.count != items.count
            || !newItems.indices.contains(currentIndex)
            || !items.indices.contains(currentIndex)
            || !newItems[currentIndex].showsSamePage(as: items[currentIndex])
        items = newItems

        if isPaging {
            pendingIndex = target
            pendingItemsChanged = pendingItemsChanged || itemsChanged
            applyPendingChangeWhenIdle()
        } else {
            let direction: UIPageViewController.NavigationDirection = target >= currentIndex ? .forward : .reverse
            let shouldAnimate = !itemsChanged && pendingIndex == nil && abs(target - currentIndex) == 1
            show(target, direction: direction, animated: shouldAnimate)
        }
    }

    private func neighborIDs(of index: Int) -> [String?] {
        [index - 1, index + 1].map { items.indices.contains($0) ? items[$0].id : nil }
    }

    /// The page keeps its own copy of the item, which may have been edited since.
    private func updateCurrentPage() {
        guard let page = currentPage, items.indices.contains(currentIndex), items[currentIndex].id == page.itemID
        else { return }
        page.update(to: items[currentIndex])
    }

    func showHDR(itemID: String?) {
        guard let itemID, let page = currentPage as? PhotoPageViewController, page.itemID == itemID else { return }
        page.showHDR()
    }

    private func show(_ index: Int, direction: UIPageViewController.NavigationDirection = .forward, animated: Bool) {
        pendingIndex = nil
        pendingItemsChanged = false
        currentIndex = index
        guard let page = makePage(at: index) else { return }
        isAnimatingPageChange = animated
        pageViewController.setViewControllers([page], direction: direction, animated: animated) { [weak self] _ in
            if animated { self?.isAnimatingPageChange = false }
        }
    }

    private var currentPage: (any ViewerPageController)? {
        pageViewController.viewControllers?.first as? any ViewerPageController
    }

    /// Replacing the pages in the middle of a swipe or another change makes UIPageViewController throw.
    private var isPaging: Bool {
        isAnimatingPageChange || pageViewController.view.subviews.contains {
            guard let scrollView = $0 as? UIScrollView else { return false }
            return scrollView.isDragging || scrollView.isDecelerating
        }
    }

    /// Checks repeatedly because UIPageViewController does not report every swipe that springs back.
    private func applyPendingChangeWhenIdle() {
        guard pendingChangeTask == nil else { return }
        pendingChangeTask = Task { [weak self] in
            while self?.isPaging == true, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self else { return }
            pendingChangeTask = nil
            guard !Task.isCancelled else { return }
            if let index = pendingIndex {
                show(min(max(index, 0), max(items.count - 1, 0)), animated: false)
                reportPage()
            } else if pendingNeighborChange {
                // UIPageViewController remembers the neighbors, also that there was none; this makes it ask again.
                pageViewController.dataSource = nil
                pageViewController.dataSource = self
            }
            pendingNeighborChange = false
        }
    }

    private func reportPage() {
        guard items.indices.contains(currentIndex) else { return }
        onPageChanged(currentIndex, items[currentIndex].id)
    }

    /// Where the page's item is now. Items may have been removed since the page was made.
    private func position(of page: any ViewerPageController) -> Int {
        if items.indices.contains(page.pageIndex), items[page.pageIndex].id == page.itemID { return page.pageIndex }
        return items.firstIndex { $0.id == page.itemID } ?? currentIndex
    }

    private func makePage(at index: Int) -> (any ViewerPageController)? {
        guard items.indices.contains(index) else { return nil }
        let item = items[index]
        if item.isVideo {
            return VideoPageViewController(
                index: index,
                item: item,
                accountID: accountID,
                client: client,
                imagePipeline: imagePipeline,
                playback: playback,
                onSingleTap: { [weak self] in self?.onSingleTap() }
            )
        } else {
            return PhotoPageViewController(
                index: index,
                item: item,
                accountID: accountID,
                client: client,
                imagePipeline: imagePipeline,
                onSingleTap: { [weak self] in self?.onSingleTap() }
            )
        }
    }

    // MARK: - UIPageViewControllerDataSource

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? any ViewerPageController else { return nil }
        return makePage(at: position(of: page) - 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? any ViewerPageController else { return nil }
        return makePage(at: position(of: page) + 1)
    }

    // MARK: - UIPageViewControllerDelegate

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let current = currentPage else { return }
        // A jump requested during the swipe wins over the swipe; changed items only move its target.
        if pendingIndex != nil {
            guard pendingItemsChanged else { return }
            pendingIndex = position(of: current)
        }
        currentIndex = min(max(position(of: current), 0), max(items.count - 1, 0))
        updateCurrentPage()
        reportPage()
    }

    // MARK: - UIGestureRecognizerDelegate & Interactive Vertical Dismiss

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === verticalPanGesture, !isDismissing else { return false }
        if let current = pageViewController.viewControllers?.first as? any ViewerPageController, current.isZoomedIn {
            return false
        }
        let velocity = verticalPanGesture.velocity(in: view)
        // Require a clearly vertical gesture so horizontal paging is never interrupted
        return abs(velocity.y) > abs(velocity.x) * 1.25
    }

    @objc private func handleVerticalPan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: view)
        let velocity = recognizer.velocity(in: view)

        switch recognizer.state {
        case .began:
            if translation.y >= 0 || velocity.y >= 0 {
                onInteractiveDragChanged(true)
            }

        case .changed:
            if translation.y > 0 {
                let progress = min(translation.y / 380.0, 1.0)
                let scale = max(0.74, 1.0 - progress * 0.24)
                let dx = translation.x * 0.35
                pageViewController.view.transform = CGAffineTransform(translationX: dx, y: translation.y)
                    .scaledBy(x: scale, y: scale)
                backdropView.alpha = max(0.0, 1.0 - progress * 1.15)
                onInteractiveDragChanged(true)
            } else {
                // Gentle rubber-band resistance for upward pull (inspector)
                let resistedY = max(-52, translation.y * 0.28)
                pageViewController.view.transform = CGAffineTransform(translationX: 0, y: resistedY)
                backdropView.alpha = 1.0
            }

        case .ended, .cancelled, .failed:
            let shouldDismiss = recognizer.state == .ended
                && (translation.y > 100 || (translation.y > 24 && velocity.y > 620))
            let shouldOpenInspector = recognizer.state == .ended
                && (translation.y < -70 || (translation.y < -20 && velocity.y < -620))

            if shouldDismiss {
                isDismissing = true
                Haptics.softImpact()
                let exitY = max(view.bounds.height * 0.72, translation.y + 220)
                let exitX = translation.x * 0.45
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    options: [.curveEaseOut, .beginFromCurrentState]
                ) {
                    self.pageViewController.view.transform = CGAffineTransform(translationX: exitX, y: exitY)
                        .scaledBy(x: 0.68, y: 0.68)
                    self.pageViewController.view.alpha = 0
                    self.backdropView.alpha = 0
                } completion: { _ in
                    self.onInteractiveDismissComplete()
                }
            } else {
                UIView.animate(
                    withDuration: 0.34,
                    delay: 0,
                    usingSpringWithDamping: 0.86,
                    initialSpringVelocity: 0.35,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.pageViewController.view.transform = .identity
                    self.pageViewController.view.alpha = 1.0
                    self.backdropView.alpha = 1.0
                } completion: { _ in
                    self.onInteractiveDragChanged(false)
                    if shouldOpenInspector {
                        self.onSwipeUpInspector()
                    }
                }
            }

        default:
            break
        }
    }
}

// MARK: - Single Photo / Live Photo Page (Pure UIKit UIScrollView)

@MainActor
private final class PhotoPageViewController: UIViewController, UIScrollViewDelegate, ViewerPageController {
    let pageIndex: Int
    private(set) var item: TimelineItem
    var itemID: String { item.id }
    var isZoomedIn: Bool { scrollView.zoomScale > 1.02 }

    private let accountID: UUID
    private let client: ImmichClient
    private let imagePipeline: ImagePipeline
    private let onSingleTap: () -> Void

    private var hasRequestedOriginal = false
    private var isShowingOriginal = false
    private var loadTask: Task<Void, Never>?
    private var originalTask: Task<Void, Never>?
    private var hdrTask: Task<Void, Never>?
    private var isShowingHDR = false
    private var livePhotoTask: Task<Void, Never>?
    private var livePlayer: AVPlayer?
    private var livePlayerLayer: AVPlayerLayer?

    private lazy var scrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.delegate = self
        sv.minimumZoomScale = 1.0
        sv.maximumZoomScale = 5.0
        sv.bouncesZoom = true
        sv.alwaysBounceHorizontal = false
        sv.alwaysBounceVertical = false
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.backgroundColor = .clear
        // Disable UIScrollView panning at 1x zoom so UIPageViewController horizontal swipe
        // and vertical swipe-to-dismiss work with zero gesture competition.
        sv.panGestureRecognizer.isEnabled = false
        sv.translatesAutoresizingMaskIntoConstraints = false
        return sv
    }()

    private let imageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.preferredImageDynamicRange = .high
        iv.isUserInteractionEnabled = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    init(
        index: Int,
        item: TimelineItem,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        onSingleTap: @escaping () -> Void
    ) {
        self.pageIndex = index
        self.item = item
        self.accountID = accountID
        self.client = client
        self.imagePipeline = imagePipeline
        self.onSingleTap = onSingleTap
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        view.addSubview(scrollView)
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        if item.livePhotoVideoId != nil {
            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLiveLongPress(_:)))
            longPress.minimumPressDuration = 0.35
            scrollView.addGestureRecognizer(longPress)
        }

        loadProgressivePhoto()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        livePlayerLayer?.frame = view.bounds
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopLivePhoto()
        hdrTask?.cancel()
        hdrTask = nil
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: false)
            scrollView.panGestureRecognizer.isEnabled = false
        }
    }

    deinit {
        loadTask?.cancel()
        originalTask?.cancel()
        hdrTask?.cancel()
        livePhotoTask?.cancel()
    }

    func update(to newItem: TimelineItem) {
        let isEdited = newItem.thumbhash != item.thumbhash
        item = newItem
        guard isEdited else { return }
        originalTask?.cancel()
        hdrTask?.cancel()
        hdrTask = nil
        isShowingHDR = false
        hasRequestedOriginal = false
        isShowingOriginal = false
        scrollView.setZoomScale(1, animated: false)
        loadProgressivePhoto()
    }

    private func loadProgressivePhoto() {
        loadTask?.cancel()

        // 1. Instant paint from memory cache (preview -> thumb -> thumbhash)
        let previewKey = item.imageKey(.preview, maxPixelSize: 2400, accountID: accountID)
        if let cachedPreview = imagePipeline.cachedImage(for: previewKey) {
            imageView.image = cachedPreview
            return
        }

        let thumbKey = item.imageKey(.thumbnail, maxPixelSize: 400, accountID: accountID)
        if imageView.image != nil {
            // After an edit the old picture stays until the new one is there.
        } else if let cachedThumb = imagePipeline.cachedImage(for: thumbKey) {
            imageView.image = cachedThumb
        } else if let thumbHashImg = imagePipeline.thumbHashImage(for: item.thumbhash) {
            imageView.image = thumbHashImg
        }

        // 2. Async upgrade to crisp 2400px preview
        let pipeline = imagePipeline
        let client = client
        loadTask = Task { @MainActor [weak self] in
            guard let preview = try? await pipeline.image(for: previewKey, client: client),
                  !Task.isCancelled,
                  let self, !self.isShowingOriginal, !self.isShowingHDR
            else { return }
            self.imageView.image = preview
        }
    }

    /// Replaces the preview with the original at screen size, which brings out its HDR.
    func showHDR() {
        guard hdrTask == nil, !isShowingHDR, !isShowingOriginal else { return }
        let key = item.imageKey(.original, maxPixelSize: 2400, accountID: accountID)
        let pipeline = imagePipeline
        let client = client
        hdrTask = Task { @MainActor [weak self] in
            // Swiping past a photo should not download it.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let image = try? await pipeline.image(for: key, client: client),
                  !Task.isCancelled, let self, !self.isShowingOriginal
            else { return }
            self.isShowingHDR = true
            UIView.transition(with: self.imageView, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.imageView.image = image
            }
        }
    }

    private func upgradeToOriginalIfNeeded() {
        guard !hasRequestedOriginal else { return }
        hasRequestedOriginal = true
        let origKey = item.imageKey(.original, maxPixelSize: 0, accountID: accountID)
        let pipeline = imagePipeline
        let client = client
        originalTask?.cancel()
        originalTask = Task { @MainActor [weak self] in
            let original = try? await pipeline.image(for: origKey, client: client)
            guard !Task.isCancelled, let self else { return }
            guard let original else {
                self.hasRequestedOriginal = false
                return
            }
            self.isShowingOriginal = true
            self.imageView.image = original
        }
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > 1.01
        if scrollView.zoomScale >= 1.6 {
            upgradeToOriginalIfNeeded()
        }
    }

    // MARK: - Gestures

    @objc private func handleSingleTap() {
        onSingleTap()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        Haptics.softImpact()
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
            scrollView.panGestureRecognizer.isEnabled = false
        } else {
            let point = recognizer.location(in: imageView)
            let size = CGSize(
                width: scrollView.bounds.width / 2.6,
                height: scrollView.bounds.height / 2.6
            )
            let rect = CGRect(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2,
                width: size.width,
                height: size.height
            )
            scrollView.panGestureRecognizer.isEnabled = true
            scrollView.zoom(to: rect, animated: true)
        }
    }

    @objc private func handleLiveLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            startLivePhoto()
        case .ended, .cancelled, .failed:
            stopLivePhoto()
        default:
            break
        }
    }

    private func startLivePhoto() {
        guard let videoID = item.livePhotoVideoId, livePlayer == nil else { return }
        Haptics.lightImpact()
        let client = client
        livePhotoTask?.cancel()
        livePhotoTask = Task { @MainActor [weak self] in
            guard let avAsset = try? await MediaPlaybackFactory.makeVideoAsset(assetID: videoID, client: client),
                  !Task.isCancelled,
                  let self
            else { return }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            layer.frame = self.view.bounds
            layer.opacity = 0
            VideoPlayback.useLivePhotoSound()
            self.view.layer.addSublayer(layer)
            self.livePlayer = player
            self.livePlayerLayer = layer
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.16)
            layer.opacity = 1
            CATransaction.commit()
            player.play()
        }
    }

    private func stopLivePhoto() {
        livePhotoTask?.cancel()
        livePhotoTask = nil
        livePlayer?.pause()
        livePlayer = nil
        livePlayerLayer?.removeFromSuperlayer()
        livePlayerLayer = nil
    }
}

// MARK: - Single Video Page (Pure UIKit AVPlayerViewController)

@MainActor
private final class VideoPageViewController: UIViewController, ViewerPageController {
    let pageIndex: Int
    private(set) var item: TimelineItem
    var itemID: String { item.id }
    var isZoomedIn: Bool { false }

    private let accountID: UUID
    private let client: ImmichClient
    private let imagePipeline: ImagePipeline
    private let playback: VideoPlayback
    private let onSingleTap: () -> Void

    private var playerController: AVPlayerViewController?
    private var loadTask: Task<Void, Never>?

    private let posterImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let spinner: UIActivityIndicatorView = {
        let sp = UIActivityIndicatorView(style: .large)
        sp.color = .white
        sp.translatesAutoresizingMaskIntoConstraints = false
        return sp
    }()

    init(
        index: Int,
        item: TimelineItem,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        playback: VideoPlayback,
        onSingleTap: @escaping () -> Void
    ) {
        self.pageIndex = index
        self.item = item
        self.accountID = accountID
        self.client = client
        self.imagePipeline = imagePipeline
        self.playback = playback
        self.onSingleTap = onSingleTap
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        view.addSubview(posterImageView)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            posterImageView.topAnchor.constraint(equalTo: view.topAnchor),
            posterImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            posterImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            posterImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        view.addGestureRecognizer(tap)

        loadPoster()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        prepareAndPlay()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A video that finishes loading later must not start playing off screen.
        loadTask?.cancel()
        playback.detach(item.id)
    }

    deinit {
        loadTask?.cancel()
    }

    func update(to newItem: TimelineItem) {
        let isEdited = newItem.thumbhash != item.thumbhash
        item = newItem
        if isEdited { loadPoster() }
    }

    @objc private func handleTap() {
        onSingleTap()
    }

    private func loadPoster() {
        let previewKey = item.imageKey(.preview, maxPixelSize: 1600, accountID: accountID)
        if let cached = imagePipeline.cachedImage(for: previewKey) {
            posterImageView.image = cached
        } else if posterImageView.image == nil, let thumbHashImg = imagePipeline.thumbHashImage(for: item.thumbhash) {
            posterImageView.image = thumbHashImg
        }
        let pipeline = imagePipeline
        let client = client
        Task { @MainActor [weak self] in
            if let img = try? await pipeline.image(for: previewKey, client: client) {
                self?.posterImageView.image = img
            }
        }
    }

    private func prepareAndPlay() {
        if let existing = playerController?.player, existing.currentItem?.status != .failed {
            play(existing)
            return
        }
        playerController?.willMove(toParent: nil)
        playerController?.view.removeFromSuperview()
        playerController?.removeFromParent()
        playerController = nil
        playback.clearFailure(of: item.id)
        spinner.startAnimating()
        let client = client
        let assetID = item.id
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            do {
                let avAsset = try await MediaPlaybackFactory.makeVideoAsset(assetID: assetID, client: client)
                guard !Task.isCancelled, let self else { return }
                let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
                let pvc = AVPlayerViewController()
                pvc.player = player
                // `VideoControlsBar` has the controls, clear of the viewer's own bars.
                pvc.showsPlaybackControls = false
                pvc.view.isUserInteractionEnabled = false
                pvc.view.backgroundColor = .clear
                pvc.view.translatesAutoresizingMaskIntoConstraints = false
                self.addChild(pvc)
                self.view.addSubview(pvc.view)
                NSLayoutConstraint.activate([
                    pvc.view.topAnchor.constraint(equalTo: self.view.topAnchor),
                    pvc.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
                    pvc.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
                    pvc.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
                ])
                pvc.didMove(toParent: self)
                self.playerController = pvc
                self.spinner.stopAnimating()
                self.play(player)
            } catch {
                self?.spinner.stopAnimating()
                if !Task.isCancelled { self?.reportFailure(error.localizedDescription) }
            }
        }
    }

    private func reportFailure(_ message: String) {
        playback.fail(item.id, message: message) { [weak self] in self?.prepareAndPlay() }
    }

    private func play(_ player: AVPlayer) {
        VideoPlayback.useVideoSound()
        playback.attach(player, itemID: item.id, duration: item.duration?.seconds ?? 0) { [weak self] in
            self?.prepareAndPlay()
        }
        playback.play()
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
