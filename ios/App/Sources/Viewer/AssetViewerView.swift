import AVKit
import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// Edge-to-edge full-screen asset viewer with horizontal paging, progressive HDR zoom,
/// Live Photo press-and-hold playback, authenticated AVPlayer video playback, filmstrip scrubber,
/// iPad keyboard shortcuts, swipe-down dismiss, and EXIF/Map inspector sheet.
struct AssetViewerView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let presentation: ViewerPresentation

    @State private var currentIndex: Int
    @State private var items: [TimelineItem]
    @State private var chromeVisible = true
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
    @State private var dismissDragY: CGFloat = 0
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

    var body: some View {
        ZStack {
            Color.black
                .opacity(max(0.25, 1.0 - Double(abs(dismissDragY)) / 420.0))
                .ignoresSafeArea()

            if !items.isEmpty {
                TabView(selection: $currentIndex) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        ViewerPageView(
                            item: item,
                            reloadNonce: imageReloadNonce,
                            onSingleTap: {
                                if isSlideshowActive {
                                    stopSlideshow()
                                } else {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        chromeVisible.toggle()
                                    }
                                }
                            }
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .offset(y: dismissDragY)
                .scaleEffect(max(0.86, 1.0 - abs(dismissDragY) / 1400.0))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { value in
                            guard abs(value.translation.height) > abs(value.translation.width) * 1.4 else { return }
                            if value.translation.height > 0 {
                                dismissDragY = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if value.translation.height > 120 {
                                Haptics.softImpact()
                                dismiss()
                            } else if value.translation.height < -90 && abs(value.translation.height) > abs(value.translation.width) * 1.4 {
                                dismissDragY = 0
                                Haptics.lightImpact()
                                showInspector = true
                            } else {
                                withAnimation(.spring(duration: 0.28)) {
                                    dismissDragY = 0
                                }
                            }
                        }
                )
            }

            if isSlideshowActive {
                VStack {
                    Spacer()
                    slideshowControlPill
                        .padding(.bottom, 22)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if chromeVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    if items.count > 1 {
                        filmstripBar
                            .padding(.bottom, 10)
                    }
                    bottomBar
                }
                .transition(.opacity)
            }

            if isPreparingExport {
                ProgressView("Downloading Original…")
                    .padding(18)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!chromeVisible)
        .focusable()
        .onKeyPress(.leftArrow) {
            if currentIndex > 0 {
                withAnimation(.snappy) { currentIndex -= 1 }
                Haptics.selection()
            }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            if currentIndex + 1 < items.count {
                withAnimation(.snappy) { currentIndex += 1 }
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
        }
        .task(id: "\(isSlideshowActive)-\(slideshowInterval)-\(currentIndex)") {
            guard isSlideshowActive, items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(slideshowInterval))
            guard !Task.isCancelled, isSlideshowActive else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                currentIndex = (currentIndex + 1) % items.count
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showEditSheet) {
            if let item = currentItem {
                AssetEditSheet(item: item, asset: detailCache[item.id]) {
                    imageReloadNonce = UUID()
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
                StackDetailSheet(stackID: stackID) {
                    showStackSheet = false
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
            "Move to Trash?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                Task { await trashCurrentAsset() }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                Haptics.softImpact()
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close")

            VStack(alignment: .leading, spacing: 2) {
                if let title = formattedCaptureHeader {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                if let location = currentAsset?.exifInfo?.locationSummary ?? fallbackLocation {
                    Text(location)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }

            Spacer()

            if currentItem?.isLivePhoto == true {
                Label("LIVE", systemImage: "livephoto")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            if let stack = currentAsset?.stack, stack.assetCount > 1 {
                Button {
                    Haptics.selection()
                    showStackSheet = true
                } label: {
                    Label("\(stack.assetCount)", systemImage: "square.stack.fill")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }

            Menu {
                if currentItem?.isVideo != true {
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
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("More Actions")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.65), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var filmstripBar: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            let isSelected = idx == currentIndex
                            Button {
                                Haptics.selection()
                                withAnimation(.snappy(duration: 0.24)) {
                                    currentIndex = idx
                                }
                            } label: {
                                AsyncAssetImage(
                                    resourceID: item.id,
                                    variant: .thumbnail,
                                    thumbhash: item.thumbhash,
                                    maxPixelSize: 120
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
        .frame(height: 48)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                Haptics.softImpact()
                Task { await shareOriginalFile() }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Share")

            Spacer()

            Button {
                Task { await toggleFavoriteCurrent() }
            } label: {
                let isFav = currentItem?.isFavorite ?? false
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundStyle(isFav ? .red : .white)
                    .symbolEffect(.bounce, value: favoriteBounce)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Favorite")

            Spacer()

            Button {
                Haptics.lightImpact()
                showInspector = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Info")

            Spacer()

            Button(role: .destructive) {
                Haptics.warning()
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Delete")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .padding(.horizontal, 28)
        .padding(.bottom, 14)
    }

    private var formattedCaptureHeader: String? {
        let date = currentAsset?.captureDate ?? ImmichDateParser.parse(currentItem?.fileCreatedAt)
        guard let date else { return nil }
        return date.formatted(date: .abbreviated, time: .shortened)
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
        }
    }

    private func toggleFavoriteCurrent() async {
        guard let item = currentItem,
              let client = appState.activeClient
        else { return }
        let next = !item.isFavorite
        items[currentIndex].isFavorite = next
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
            items[currentIndex].isFavorite = !next
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func toggleArchiveCurrent() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        let currentlyArchived = (currentAsset?.effectiveVisibility ?? item.visibility) == .archive
        let nextVis: AssetVisibility = currentlyArchived ? .timeline : .archive
        do {
            let updated = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(visibility: nextVis))
            detailCache[item.id] = updated
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast(nextVis == .archive ? "Archived" : "Unarchived", icon: "archivebox.fill")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func toggleLockedCurrent() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        let currentlyLocked = (currentAsset?.effectiveVisibility ?? item.visibility) == .locked
        let nextVis: AssetVisibility = currentlyLocked ? .timeline : .locked
        do {
            let updated = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(visibility: nextVis))
            detailCache[item.id] = updated
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast(
                nextVis == .locked ? "Moved to Locked Folder" : "Removed from Locked Folder",
                icon: nextVis == .locked ? "lock.fill" : "lock.open.fill"
            )
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func trashCurrentAsset() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        do {
            try await client.deleteAssets(ids: [item.id], force: false)
            Haptics.warning()
            items.remove(at: currentIndex)
            appState.notifyLibraryChanged()
            appState.showToast("Moved to Trash", icon: "trash.fill")
            if items.isEmpty {
                dismiss()
            } else {
                currentIndex = min(currentIndex, items.count - 1)
            }
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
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
                client: client
            )
            shareFileURL = fileURL
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
            shareLinkURL = client.publicShareURL(for: link)
            await appState.refreshActiveAccountMetadata()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}

// MARK: - Single Page (Photo, Live Photo, or Video)

private struct ViewerPageView: View {
    @Environment(AppState.self) private var appState

    let item: TimelineItem
    let reloadNonce: UUID
    let onSingleTap: () -> Void

    @State private var displayImage: UIImage?
    @State private var hasLoadedOriginal = false
    @State private var livePlayer: AVPlayer?
    @State private var isPlayingLivePhoto = false

    var body: some View {
        ZStack {
            if item.isVideo {
                AuthenticatedVideoPlayerView(item: item, onSingleTap: onSingleTap)
            } else {
                ZoomablePhotoView(
                    image: displayImage,
                    onSingleTap: onSingleTap,
                    onZoomPastThreshold: {
                        guard !hasLoadedOriginal else { return }
                        Task { await upgradeToOriginal() }
                    }
                )
                .ignoresSafeArea()

                if isPlayingLivePhoto, let livePlayer {
                    LivePhotoPlayerLayerView(player: livePlayer)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
        }
        .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
            guard item.livePhotoVideoId != nil else { return }
            if pressing {
                Task { await startLivePhotoPlayback() }
            } else {
                stopLivePhotoPlayback()
            }
        }, perform: {})
        .task(id: "\(item.id)-\(reloadNonce.uuidString)") {
            if !item.isVideo {
                await loadProgressivePhoto()
            }
        }
        .onDisappear {
            stopLivePhotoPlayback()
        }
    }

    private func loadProgressivePhoto() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        let thumbKey = ImagePipeline.RequestKey(accountID: account.id, resourceID: item.id, variant: .thumbnail, maxPixelSize: 400)
        if let cached = appState.imagePipeline.cachedImage(for: thumbKey) {
            displayImage = cached
        } else if let thumbHashImg = appState.imagePipeline.thumbHashImage(for: item.thumbhash) {
            displayImage = thumbHashImg
        }

        let previewKey = ImagePipeline.RequestKey(accountID: account.id, resourceID: item.id, variant: .preview, maxPixelSize: 2400)
        if let preview = try? await appState.imagePipeline.image(for: previewKey, client: client),
           !Task.isCancelled
        {
            displayImage = preview
        }
    }

    private func upgradeToOriginal() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        hasLoadedOriginal = true
        let origKey = ImagePipeline.RequestKey(accountID: account.id, resourceID: item.id, variant: .original, maxPixelSize: 0)
        if let orig = try? await appState.imagePipeline.image(for: origKey, client: client),
           !Task.isCancelled
        {
            displayImage = orig
        }
    }

    private func startLivePhotoPlayback() async {
        guard let videoID = item.livePhotoVideoId,
              let client = appState.activeClient,
              !isPlayingLivePhoto
        else { return }
        Haptics.lightImpact()
        if let avAsset = try? await MediaPlaybackFactory.makeVideoAsset(assetID: videoID, client: client) {
            let player = AVPlayer(playerItem: AVPlayerItem(asset: avAsset))
            livePlayer = player
            withAnimation(.easeIn(duration: 0.16)) {
                isPlayingLivePhoto = true
            }
            player.play()
        }
    }

    private func stopLivePhotoPlayback() {
        guard isPlayingLivePhoto || livePlayer != nil else { return }
        livePlayer?.pause()
        withAnimation(.easeOut(duration: 0.2)) {
            isPlayingLivePhoto = false
        }
        livePlayer = nil
    }
}

private struct LivePhotoPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class PlayerLayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - Zoomable HDR Photo (UIScrollView)

private struct ZoomablePhotoView: UIViewRepresentable {
    let image: UIImage?
    let onSingleTap: () -> Void
    let onZoomPastThreshold: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap, onZoomPastThreshold: onZoomPastThreshold)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.preferredImageDynamicRange = .high
        imageView.isUserInteractionEnabled = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        return scrollView
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        let onSingleTap: () -> Void
        let onZoomPastThreshold: () -> Void

        init(onSingleTap: @escaping () -> Void, onZoomPastThreshold: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
            self.onZoomPastThreshold = onZoomPastThreshold
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            if scrollView.zoomScale >= 1.6 {
                onZoomPastThreshold()
            }
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            Haptics.softImpact()
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let size = CGSize(
                    width: scrollView.bounds.width / 2.5,
                    height: scrollView.bounds.height / 2.5
                )
                let rect = CGRect(
                    x: point.x - size.width / 2,
                    y: point.y - size.height / 2,
                    width: size.width,
                    height: size.height
                )
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}

// MARK: - Authenticated Video Player

private struct AuthenticatedVideoPlayerView: View {
    @Environment(AppState.self) private var appState

    let item: TimelineItem
    let onSingleTap: () -> Void

    @State private var player: AVPlayer?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
            } else {
                AsyncAssetImage(
                    resourceID: item.id,
                    variant: .preview,
                    thumbhash: item.thumbhash,
                    maxPixelSize: 1600,
                    contentMode: .fit
                )
                .ignoresSafeArea()

                if isLoading {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                        .padding(18)
                        .background(.ultraThinMaterial, in: Circle())
                } else if let errorMessage {
                    ContentUnavailableView("Video Unavailable", systemImage: "video.slash", description: Text(errorMessage))
                }
            }
        }
        .onTapGesture { onSingleTap() }
        .task(id: item.id) {
            await preparePlayer()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func preparePlayer() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        errorMessage = nil
        do {
            let avAsset = try await MediaPlaybackFactory.makeVideoAsset(assetID: item.id, client: client)
            let playerItem = AVPlayerItem(asset: avAsset)
            let avPlayer = AVPlayer(playerItem: playerItem)
            if !Task.isCancelled {
                self.player = avPlayer
                self.isLoading = false
                avPlayer.play()
            }
        } catch {
            if !Task.isCancelled {
                self.errorMessage = error.localizedDescription
                self.isLoading = false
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
