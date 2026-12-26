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

    let presentation: ViewerPresentation

    @State private var currentIndex: Int
    @State private var items: [TimelineItem]
    @State private var chromeVisible = true
    @State private var isInteractiveDragging = false
    @State private var detailCache: [String: Asset] = [:]
    @State private var showInspector = false
    @State private var showAddToAlbum = false
    @State private var showDeleteConfirm = false
    @State private var showSimilarSheet = false
    @State private var showStackSheet = false
    @State private var showEditSheet = false
    @State private var isSlideshowActive = false
    @State private var slideshowInterval: TimeInterval = 4.0
    @State private var imageReloadNonce = UUID()
    @State private var shareFileURL: URL?
    @State private var shareLinkURL: URL?
    @State private var isPreparingExport = false
    @State private var favoriteBounce = 0

    init(presentation: ViewerPresentation) {
        self.presentation = presentation
        _currentIndex = State(initialValue: min(max(presentation.initialIndex, 0), max(presentation.items.count - 1, 0)))
        _items = State(initialValue: presentation.items)
    }

    private var currentItem: TimelineItem? {
        guard items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    private var currentAsset: Asset? {
        guard let id = currentItem?.id else { return nil }
        return detailCache[id]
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
        NavigationStack {
            ZStack {
                if !items.isEmpty,
                   let account = appState.activeAccount,
                   let client = appState.activeClient
                {
                    AssetPagerView(
                        items: items,
                        currentIndex: $currentIndex,
                        accountID: account.id,
                        client: client,
                        imagePipeline: appState.imagePipeline,
                        reloadNonce: imageReloadNonce,
                        hdrItemID: hdrItemID,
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
                            withTransaction(tx) {
                                appState.activeViewer = nil
                            }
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

                if isPreparingExport {
                    ProgressView("Downloading Original…")
                        .padding(18)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .background(Color.clear)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if shouldShowChrome && items.count > 1 {
                    filmstripBar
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
                    VStack(spacing: 1) {
                        if let title = formattedCaptureHeader {
                            Text(title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        if let location = currentAsset?.exifInfo?.locationSummary ?? fallbackLocation {
                            Text(location)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let stack = currentAsset?.stack, stack.assetCount > 1 {
                        Button {
                            Haptics.selection()
                            showStackSheet = true
                        } label: {
                            Label("\(stack.assetCount)", systemImage: "square.stack.fill")
                        }
                        .accessibilityLabel("Photo Stack (\(stack.assetCount))")
                    }

                    Menu {
                        // Immich cannot edit videos or Live Photos.
                        if currentItem?.isVideo != true, currentItem?.isLivePhoto != true {
                            Button {
                                Haptics.selection()
                                showEditSheet = true
                            } label: {
                                Label("Edit (Crop & Rotate)", systemImage: "crop.rotate")
                            }
                        }

                        if items.count > 1 {
                            Button {
                                startSlideshow()
                            } label: {
                                Label("Start Slideshow", systemImage: "play.rectangle.on.rectangle")
                            }
                        }

                        Button {
                            Haptics.selection()
                            showSimilarSheet = true
                        } label: {
                            Label("Find Similar Photos", systemImage: "sparkles.rectangle.stack")
                        }

                        Button {
                            showAddToAlbum = true
                        } label: {
                            Label("Add to Album", systemImage: "rectangle.stack.badge.plus")
                        }

                        Button {
                            Task { await saveCurrentToPhotoLibrary() }
                        } label: {
                            Label("Save Original to Photos", systemImage: "square.and.arrow.down")
                        }

                        Button {
                            Task { await createPublicShareLink() }
                        } label: {
                            Label("Create Share Link", systemImage: "link")
                        }

                        Divider()

                        Button {
                            Task { await toggleArchiveCurrent() }
                        } label: {
                            let isArchived = (currentAsset?.effectiveVisibility ?? currentItem?.visibility) == .archive
                            Label(
                                isArchived ? "Unarchive" : "Archive",
                                systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
                            )
                        }

                        Button {
                            Task { await toggleLockedCurrent() }
                        } label: {
                            let isLocked = (currentAsset?.effectiveVisibility ?? currentItem?.visibility) == .locked
                            Label(
                                isLocked ? "Remove from Locked Folder" : "Move to Locked Folder",
                                systemImage: isLocked ? "lock.open" : "lock"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("More Actions")
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        Haptics.softImpact()
                        Task { await shareOriginalFile() }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share")

                    Spacer()

                    Button {
                        Task { await toggleFavoriteCurrent() }
                    } label: {
                        let isFav = currentItem?.isFavorite ?? false
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .foregroundStyle(isFav ? .red : .primary)
                            .symbolEffect(.bounce, value: favoriteBounce)
                    }
                    .accessibilityLabel("Favorite")

                    Spacer()

                    Button {
                        Haptics.lightImpact()
                        showInspector = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("Info")

                    Spacer()

                    Button(role: .destructive) {
                        Haptics.warning()
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete")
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
            Task { await toggleFavoriteCurrent() }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "iI")) { _ in
            showInspector.toggle()
            return .handled
        }
        .task(id: currentItem?.id) {
            await loadCurrentAssetDetails()
            await prefetchAdjacentPreviews()
        }
        .task(id: "\(isSlideshowActive)-\(slideshowInterval)-\(currentIndex)") {
            guard isSlideshowActive, items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(slideshowInterval))
            guard !Task.isCancelled, isSlideshowActive else { return }
            currentIndex = (currentIndex + 1) % items.count
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showEditSheet) {
            if let item = currentItem {
                AssetEditSheet(item: item, asset: detailCache[item.id]) {
                    imageReloadNonce = UUID()
                    detailCache[item.id] = nil
                    Task { await loadCurrentAssetDetails() }
                }
            }
        }
        .sheet(isPresented: $showInspector) {
            if let item = currentItem {
                AssetInspectorSheet(
                    item: item,
                    asset: detailCache[item.id],
                    onAssetUpdated: { updated in
                        detailCache[updated.id] = updated
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showAddToAlbum) {
            if let item = currentItem {
                AddToAlbumPickerSheet(assetIDs: [item.id])
            }
        }
        .sheet(isPresented: $showSimilarSheet) {
            if let item = currentItem {
                SimilarPhotosSheet(sourceAssetID: item.id) { selectedItems, idx in
                    showSimilarSheet = false
                    items = selectedItems
                    currentIndex = idx
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showStackSheet) {
            if let stackID = currentAsset?.stack?.id {
                StackDetailSheet(stackID: stackID) { selectedItems, idx in
                    showStackSheet = false
                    items = selectedItems
                    currentIndex = idx
                } onUnstacked: {
                    showStackSheet = false
                    detailCache = [:]
                    appState.notifyLibraryChanged()
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil || shareLinkURL != nil },
            set: { if !$0 { shareFileURL = nil; shareLinkURL = nil } }
        )) {
            if let url = shareFileURL {
                ActivityShareSheet(items: [url])
            } else if let link = shareLinkURL {
                ActivityShareSheet(items: [link])
            }
        }
        .confirmationDialog(
            isCurrentTrashed ? "Delete Permanently?" : "Move to Trash?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(isCurrentTrashed ? "Delete Permanently" : "Move to Trash", role: .destructive) {
                Task { await trashCurrentAsset() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var filmstripBar: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        // Indices, not items: copying a library of 50,000 on every change of the toolbar is slow.
                        ForEach(items.indices, id: \.self) { idx in
                            let item = items[idx]
                            let isSelected = idx == currentIndex
                            Button {
                                Haptics.selection()
                                currentIndex = idx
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
                            .id(idx)
                        }
                    }
                    .padding(.horizontal, 24)
                    .frame(minWidth: geo.size.width)
                }
                .onChange(of: currentIndex) { _, next in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentIndex, anchor: .center)
                }
            }
        }
        .frame(height: 46)
    }

    private var formattedCaptureHeader: String? {
        (currentAsset?.captureDate ?? currentItem?.captureDate)?
            .wallClockFormatted(date: .abbreviated, time: .shortened)
    }

    private var fallbackLocation: String? {
        guard let item = currentItem else { return nil }
        let parts = [item.city, item.country].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func loadCurrentAssetDetails() async {
        guard let item = currentItem,
              detailCache[item.id] == nil,
              let client = appState.activeClient
        else { return }
        if let asset = try? await client.fetchAsset(id: item.id) {
            detailCache[item.id] = asset
            // Map and widget entries do not know that they are videos, Live Photos or favorites.
            let detailed = TimelineItem(asset: asset)
            updateItem(item.id) { current in
                if current.isVideo != detailed.isVideo || current.livePhotoVideoId != detailed.livePhotoVideoId {
                    current = detailed
                } else {
                    current.isFavorite = detailed.isFavorite
                }
            }
        }
    }

    /// By id: the user may have swiped on, or the item may be gone, by the time the server has answered.
    private func updateItem(_ id: String, _ change: (inout TimelineItem) -> Void) {
        let index = items.indices.contains(currentIndex) && items[currentIndex].id == id
            ? currentIndex
            : items.firstIndex { $0.id == id }
        if let index { change(&items[index]) }
    }

    private var isCurrentTrashed: Bool {
        currentAsset?.isTrashed ?? currentItem?.isTrashed ?? false
    }

    private func prefetchAdjacentPreviews() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        var keys: [ImagePipeline.RequestKey] = []
        for offset in [-1, 1, -2, 2] {
            let idx = currentIndex + offset
            guard items.indices.contains(idx), !items[idx].isVideo else { continue }
            keys.append(
                ImagePipeline.RequestKey(
                    accountID: account.id,
                    resourceID: items[idx].id,
                    variant: .preview,
                    maxPixelSize: 2400,
                    isPrivate: items[idx].visibility == .locked
                )
            )
        }
        if !keys.isEmpty {
            await appState.imagePipeline.prefetch(keys: keys, client: client)
        }
    }

    private func toggleFavoriteCurrent() async {
        guard let item = currentItem,
              let client = appState.activeClient
        else { return }
        let next = !item.isFavorite
        updateItem(item.id) { $0.isFavorite = next }
        favoriteBounce += 1
        Haptics.favorite(added: next)
        do {
            _ = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(isFavorite: next))
            if var cached = detailCache[item.id] {
                cached.isFavorite = next
                detailCache[item.id] = cached
            }
            appState.notifyLibraryChanged()
        } catch {
            updateItem(item.id) { $0.isFavorite = !next }
            Haptics.error()
            appState.showError(error)
        }
    }

    private func toggleArchiveCurrent() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        let currentlyArchived = (currentAsset?.effectiveVisibility ?? item.visibility) == .archive
        let nextVis: AssetVisibility = currentlyArchived ? .timeline : .archive
        do {
            let updated = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(visibility: nextVis))
            detailCache[item.id] = updated
            updateItem(item.id) { $0.visibility = nextVis }
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast(nextVis == .archive ? "Archived" : "Unarchived", icon: "archivebox.fill")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func toggleLockedCurrent() async {
        guard let item = currentItem, let account = appState.activeAccount, let client = appState.activeClient
        else { return }
        let currentlyLocked = (currentAsset?.effectiveVisibility ?? item.visibility) == .locked
        let nextVis: AssetVisibility = currentlyLocked ? .timeline : .locked
        do {
            _ = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(visibility: nextVis))
            if nextVis == .locked {
                await appState.imagePipeline.invalidateAsset(item.id, accountID: account.id)
                await appState.widgetStore.clear()
                MediaPlaybackFactory.removeExports()
            }
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast(
                nextVis == .locked ? "Moved to Locked Folder" : "Removed from Locked Folder",
                icon: nextVis == .locked ? "lock.fill" : "lock.open.fill"
            )
            removeFromViewer(item.id)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func trashCurrentAsset() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        do {
            let isPermanent = isCurrentTrashed
            try await client.deleteAssets(ids: [item.id], force: isPermanent)
            Haptics.warning()
            appState.notifyLibraryChanged()
            appState.showToast(isPermanent ? "Deleted permanently" : "Moved to Trash", icon: "trash.fill")
            removeFromViewer(item.id)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func removeFromViewer(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items.count == 1 {
            dismiss()
            return
        }
        if index < currentIndex || currentIndex == items.count - 1 { currentIndex -= 1 }
        items.remove(at: index)
    }

    private func shareOriginalFile() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }
        do {
            let filename = currentAsset?.originalFileName ?? "\(item.id).\(item.isVideo ? "mp4" : "jpg")"
            let fileURL = try await MediaPlaybackFactory.downloadOriginalToTemporaryFile(
                assetID: item.id,
                suggestedFilename: filename,
                edited: currentAsset?.isEdited ?? false,
                client: client
            )
            shareFileURL = fileURL
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func saveCurrentToPhotoLibrary() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        isPreparingExport = true
        defer { isPreparingExport = false }
        do {
            let filename = currentAsset?.originalFileName ?? "\(item.id).\(item.isVideo ? "mp4" : "jpg")"
            let fileURL = try await MediaPlaybackFactory.downloadOriginalToTemporaryFile(
                assetID: item.id,
                suggestedFilename: filename,
                client: client
            )
            try await MediaPlaybackFactory.saveToPhotoLibrary(fileURL: fileURL, isVideo: item.isVideo)
            Haptics.success()
            appState.showToast("Saved to Apple Photos", icon: "checkmark.circle.fill")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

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
    }

    private func stopSlideshow() {
        Haptics.softImpact()
        UIApplication.shared.isIdleTimerDisabled = false
        withAnimation(.easeInOut(duration: 0.25)) {
            isSlideshowActive = false
            chromeVisible = true
        }
    }

    private func createPublicShareLink() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        do {
            let link = try await client.createSharedLink(
                CreateSharedLinkRequest(type: "INDIVIDUAL", assetIds: [item.id])
            )
            Haptics.success()
            shareLinkURL = appState.publicShareURL(for: link)
            await appState.refreshActiveAccountMetadata()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}

// MARK: - Native UIKit Pager + Smooth Interactive Swipe-to-Dismiss

private protocol ViewerPageController: UIViewController {
    var pageIndex: Int { get }
    var itemID: String { get }
    var isZoomedIn: Bool { get }
    func reloadMedia()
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
            isPrivate: visibility == .locked
        )
    }

    func showsSamePage(as other: TimelineItem) -> Bool {
        id == other.id && isVideo == other.isVideo && livePhotoVideoId == other.livePhotoVideoId
    }
}

private struct AssetPagerView: UIViewControllerRepresentable {
    let items: [TimelineItem]
    @Binding var currentIndex: Int
    let accountID: UUID
    let client: ImmichClient
    let imagePipeline: ImagePipeline
    let reloadNonce: UUID
    let hdrItemID: String?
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
            reloadNonce: reloadNonce,
            onIndexChanged: { newIndex in
                if currentIndex != newIndex {
                    currentIndex = newIndex
                }
            },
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
            reloadNonce: reloadNonce,
            onIndexChanged: { newIndex in
                if currentIndex != newIndex {
                    currentIndex = newIndex
                }
            },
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
    private var lastReloadNonce: UUID

    private var onIndexChanged: (Int) -> Void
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
    private var pendingChangeTask: Task<Void, Never>?

    init(
        items: [TimelineItem],
        initialIndex: Int,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        reloadNonce: UUID,
        onIndexChanged: @escaping (Int) -> Void,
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
        self.lastReloadNonce = reloadNonce
        self.onIndexChanged = onIndexChanged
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
        reloadNonce: UUID,
        onIndexChanged: @escaping (Int) -> Void,
        onSingleTap: @escaping () -> Void,
        onInteractiveDragChanged: @escaping (Bool) -> Void,
        onInteractiveDismissComplete: @escaping () -> Void,
        onSwipeUpInspector: @escaping () -> Void
    ) {
        self.onIndexChanged = onIndexChanged
        self.onSingleTap = onSingleTap
        self.onInteractiveDragChanged = onInteractiveDragChanged
        self.onInteractiveDismissComplete = onInteractiveDismissComplete
        self.onSwipeUpInspector = onSwipeUpInspector

        let itemsChanged = newItems.count != items.count
            || !newItems.indices.contains(currentIndex)
            || !items.indices.contains(currentIndex)
            || !newItems[currentIndex].showsSamePage(as: items[currentIndex])
        let nonceChanged = (reloadNonce != lastReloadNonce)

        self.items = newItems
        self.lastReloadNonce = reloadNonce

        let clampedTarget = min(max(targetIndex, 0), max(newItems.count - 1, 0))

        if isPaging, itemsChanged || clampedTarget != currentIndex {
            pendingIndex = clampedTarget
            pendingItemsChanged = pendingItemsChanged || itemsChanged
            applyPendingChangeWhenIdle()
        } else if itemsChanged || clampedTarget != currentIndex {
            let direction: UIPageViewController.NavigationDirection = clampedTarget >= currentIndex ? .forward : .reverse
            let shouldAnimate = !itemsChanged && pendingIndex == nil && abs(clampedTarget - currentIndex) == 1
            show(clampedTarget, direction: direction, animated: shouldAnimate)
        } else if nonceChanged, let current = currentPage {
            current.reloadMedia()
        }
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
            guard let index = pendingIndex, !Task.isCancelled else { return }
            show(min(max(index, 0), max(items.count - 1, 0)), animated: false)
            onIndexChanged(currentIndex)
        }
    }

    /// Where the page's item is now. Items may have been removed since the page was made.
    private func position(of page: any ViewerPageController) -> Int {
        if items.indices.contains(page.pageIndex), items[page.pageIndex].id == page.itemID { return page.pageIndex }
        return items.firstIndex { $0.id == page.itemID } ?? page.pageIndex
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
        onIndexChanged(currentIndex)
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
    let item: TimelineItem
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

    func reloadMedia() {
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
        if let cachedThumb = imagePipeline.cachedImage(for: thumbKey) {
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
    let item: TimelineItem
    var itemID: String { item.id }
    var isZoomedIn: Bool { false }

    private let accountID: UUID
    private let client: ImmichClient
    private let imagePipeline: ImagePipeline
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
        playerController?.player?.pause()
    }

    deinit {
        loadTask?.cancel()
    }

    func reloadMedia() {
        loadPoster()
        prepareAndPlay()
    }

    @objc private func handleTap() {
        onSingleTap()
    }

    private func loadPoster() {
        let previewKey = item.imageKey(.preview, maxPixelSize: 1600, accountID: accountID)
        if let cached = imagePipeline.cachedImage(for: previewKey) {
            posterImageView.image = cached
        } else if let thumbHashImg = imagePipeline.thumbHashImage(for: item.thumbhash) {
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
        if let existing = playerController?.player {
            existing.play()
            return
        }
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
                player.play()
            } catch {
                self?.spinner.stopAnimating()
            }
        }
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
