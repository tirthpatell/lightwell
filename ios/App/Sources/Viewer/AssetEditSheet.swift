import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

enum CropAspectPreset: String, CaseIterable, Identifiable {
    case original = "Original"
    case square = "1:1"
    case fourThree = "4:3"
    case threeTwo = "3:2"
    case sixteenNine = "16:9"

    var id: String { rawValue }

    var ratio: Double? {
        switch self {
        case .original: return nil
        case .square: return 1.0
        case .fourThree: return 4.0 / 3.0
        case .threeTwo: return 3.0 / 2.0
        case .sixteenNine: return 16.0 / 9.0
        }
    }
}

/// Non-destructive photo editor backed by Immich's `/api/assets/{id}/edits`
/// supporting 90° rotation, horizontal/vertical mirroring, aspect crop, and revert.
struct AssetEditSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let item: TimelineItem
    let asset: Asset?
    let onSaved: () -> Void

    @State private var previewImage: UIImage?
    @State private var fetchedAsset: Asset?
    @State private var rotationDegrees: Int = 0
    @State private var mirroredHorizontal = false
    @State private var mirroredVertical = false
    @State private var cropPreset: CropAspectPreset = .original
    @State private var hasServerEdits = false
    @State private var isSaving = false

    private var details: Asset? { asset ?? fetchedAsset }

    private var plan: PhotoEditPlan {
        PhotoEditPlan(
            rotation: ((rotationDegrees % 360) + 360) % 360,
            mirroredHorizontal: mirroredHorizontal,
            mirroredVertical: mirroredVertical,
            cropRatio: cropPreset.ratio
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 8)

                ZStack {
                    if let img = previewImage {
                        // The rotated photo's own frame, so a sideways photo fits and the crop box matches it.
                        let size = img.size
                        Color.clear
                            .aspectRatio(
                                plan.isSideways ? size.height / size.width : size.width / size.height,
                                contentMode: .fit
                            )
                            .overlay {
                                GeometryReader { geo in
                                    Image(uiImage: img)
                                        .resizable()
                                        .frame(
                                            width: plan.isSideways ? geo.size.height : geo.size.width,
                                            height: plan.isSideways ? geo.size.width : geo.size.height
                                        )
                                        .rotationEffect(.degrees(Double(rotationDegrees)))
                                        .scaleEffect(
                                            x: mirroredHorizontal ? -1 : 1,
                                            y: mirroredVertical ? -1 : 1
                                        )
                                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                                }
                            }
                            .overlay {
                                if let ratio = cropPreset.ratio {
                                    cropOverlay(targetRatio: ratio)
                                }
                            }
                            .animation(.spring(duration: 0.28, bounce: 0.15), value: rotationDegrees)
                            .animation(.spring(duration: 0.24), value: mirroredHorizontal)
                            .animation(.spring(duration: 0.24), value: mirroredVertical)
                            .animation(.snappy, value: cropPreset)
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 420)
                .padding(.horizontal, 20)

                Spacer(minLength: 8)

                // Crop aspect presets
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(CropAspectPreset.allCases) { preset in
                            Button {
                                Haptics.selection()
                                cropPreset = preset
                            } label: {
                                Text(preset.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(
                                        cropPreset == preset ? Color.accentColor : Color.white.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }

                // Rotate & Mirror action bar
                HStack(spacing: 28) {
                    editToolButton(title: "Rotate Left", icon: "rotate.left") {
                        Haptics.lightImpact()
                        rotationDegrees -= 90
                    }
                    editToolButton(title: "Rotate Right", icon: "rotate.right") {
                        Haptics.lightImpact()
                        rotationDegrees += 90
                    }
                    editToolButton(title: "Flip H", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        Haptics.selection()
                        mirroredHorizontal.toggle()
                    }
                    editToolButton(title: "Flip V", icon: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                        Haptics.selection()
                        mirroredVertical.toggle()
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)

                if hasServerEdits {
                    Button(role: .destructive) {
                        Task { await revertEdits() }
                    } label: {
                        Label("Revert to Original", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.medium))
                    }
                    .disabled(isSaving)
                }
            }
            .padding(.bottom, 20)
            .background(Color.black.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .navigationTitle("Edit Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        Task { await applyEdits() }
                    }
                    .fontWeight(.semibold)
                    .disabled(plan == PhotoEditPlan() || isSaving)
                }
            }
            .task {
                await loadPreviewAndStatus()
            }
        }
    }

    private func editToolButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func cropOverlay(targetRatio: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let currentRatio = w / max(h, 1)
            let boxW = currentRatio > targetRatio ? h * targetRatio : w
            let boxH = currentRatio > targetRatio ? h : w / targetRatio
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 2)
                .frame(width: boxW, height: boxH)
                .position(x: w / 2, y: h / 2)
                .shadow(color: .black.opacity(0.6), radius: 4)
        }
    }

    private func loadPreviewAndStatus() async {
        guard let client = appState.activeClient else { return }
        // New edits replace the old ones, so the editor starts from the untouched photo.
        do {
            let data = try await client.fetchData(url: client.thumbnailURL(assetID: item.id, size: .preview, edited: false))
            previewImage = await UIImage(data: data)?.byPreparingForDisplay()
        } catch {
            appState.showError(error)
        }
        if asset == nil { fetchedAsset = try? await client.fetchAsset(id: item.id) }
        if let existing = try? await client.fetchAssetEdits(id: item.id) {
            hasServerEdits = !existing.edits.isEmpty
        }
    }

    private func applyEdits() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        let size = details?.originalPixelSize
        // Without the real size the crop would cut out the wrong part.
        guard size != nil || plan.cropRatio == nil else {
            appState.showToast("The photo’s size is unknown, so it can’t be cropped.", icon: "exclamationmark.triangle.fill")
            return
        }
        let actions = plan.actions(originalWidth: size?.width ?? 0, originalHeight: size?.height ?? 0)
        guard !actions.isEmpty else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await client.applyAssetEdits(id: item.id, edits: actions)
            await waitForNewPreview(client: client)
            await appState.imagePipeline.refreshAsset(item.id, accountID: account.id, client: client)
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast("Edits saved", icon: "crop.rotate")
            onSaved()
            dismiss()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    /// The server renders the new preview in the background; loading it earlier would bring back the old one.
    /// The edit itself is already saved, so a slow connection must not keep the editor open for long.
    private func waitForNewPreview(client: ImmichClient) async {
        let (id, old) = (item.id, details?.thumbhash ?? item.thumbhash)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    if let current = try? await client.fetchAsset(id: id), current.thumbhash != old { return }
                }
            }
            group.addTask { try? await Task.sleep(for: .seconds(10)) }
            await group.next()
            group.cancelAll()
        }
    }

    private func revertEdits() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await client.removeAssetEdits(id: item.id)
            await waitForNewPreview(client: client)
            await appState.imagePipeline.refreshAsset(item.id, accountID: account.id, client: client)
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast("Reverted to original", icon: "arrow.uturn.backward")
            onSaved()
            dismiss()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}
