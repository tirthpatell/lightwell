import AVKit
import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// Edge-to-edge full-screen asset viewer with horizontal paging, progressive HDR zoom,
/// authenticated AVPlayer video playback, swipe-down dismiss, and EXIF/Map inspector sheet.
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
    @State private var shareFileURL: URL?
    @State private var shareLinkURL: URL?
    @State private var isPreparingExport = false
    @State private var dismissDragY: CGFloat = 0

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
                            onSingleTap: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    chromeVisible.toggle()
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
                            // Vertical swipe down to dismiss; swipe up opens inspector
                            guard abs(value.translation.height) > abs(value.translation.width) * 1.4 else { return }
                            if value.translation.height > 0 {
                                dismissDragY = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if value.translation.height > 120 {
                                dismiss()
                            } else if value.translation.height < -90 && abs(value.translation.height) > abs(value.translation.width) * 1.4 {
                                dismissDragY = 0
                                showInspector = true
                            } else {
                                withAnimation(.spring(duration: 0.28)) {
                                    dismissDragY = 0
                                }
                            }
                        }
                )
            }

            if chromeVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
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
        .task(id: currentItem?.id) {
            await loadCurrentAssetDetails()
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

            Menu {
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

                Button {
                    Task { await toggleArchiveCurrent() }
                } label: {
                    let isArchived = (currentAsset?.effectiveVisibility ?? currentItem?.visibility) == .archive
                    Label(
                        isArchived ? "Unarchive" : "Archive",
                        systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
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

    private var bottomBar: some View {
        HStack {
            Button {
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
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Favorite")

            Spacer()

            Button {
                showInspector = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Info")

            Spacer()

            Button(role: .destructive) {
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
        do {
            _ = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(isFavorite: next))
            if var cached = detailCache[item.id] {
                cached.isFavorite = next
                detailCache[item.id] = cached
            }
            appState.notifyLibraryChanged()
        } catch {
            items[currentIndex].isFavorite = !next
            appState.showToast(error.localizedDescription)
        }
    }

    private func toggleArchiveCurrent() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        let currentlyArchived = (currentAsset?.effectiveVisibility ?? item.visibility) == .archive
        let nextVis: AssetVisibility = currentlyArchived ? .timeline : .archive
        do {
            let updated = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(visibility: nextVis))
            detailCache[item.id] = updated
            appState.notifyLibraryChanged()
            appState.showToast(nextVis == .archive ? "Archived" : "Unarchived")
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }

    private func trashCurrentAsset() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        do {
            try await client.deleteAssets(ids: [item.id], force: false)
            items.remove(at: currentIndex)
            appState.notifyLibraryChanged()
            appState.showToast("Moved to Trash")
            if items.isEmpty {
                dismiss()
            } else {
                currentIndex = min(currentIndex, items.count - 1)
            }
        } catch {
            appState.showToast(error.localizedDescription)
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
            appState.showToast(error.localizedDescription)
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
            appState.showToast("Saved to Apple Photos")
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }

    private func createPublicShareLink() async {
        guard let item = currentItem, let client = appState.activeClient else { return }
        do {
            let link = try await client.createSharedLink(
                CreateSharedLinkRequest(type: "INDIVIDUAL", assetIds: [item.id])
            )
            shareLinkURL = client.publicShareURL(for: link)
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }
}

// MARK: - Single Page (Photo or Video)

private struct ViewerPageView: View {
    @Environment(AppState.self) private var appState

    let item: TimelineItem
    let onSingleTap: () -> Void

    @State private var displayImage: UIImage?
    @State private var hasLoadedOriginal = false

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
            }
        }
        .task(id: item.id) {
            if !item.isVideo {
                await loadProgressivePhoto()
            }
        }
    }

    private func loadProgressivePhoto() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        // 1. Instant ThumbHash or cached grid thumbnail
        let thumbKey = ImagePipeline.RequestKey(accountID: account.id, resourceID: item.id, variant: .thumbnail, maxPixelSize: 400)
        if let cached = appState.imagePipeline.cachedImage(for: thumbKey) {
            displayImage = cached
        } else if let thumbHashImg = appState.imagePipeline.thumbHashImage(for: item.thumbhash) {
            displayImage = thumbHashImg
        }

        // 2. High-resolution preview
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
