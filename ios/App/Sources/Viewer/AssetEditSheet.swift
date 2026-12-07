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
    @State private var rotationDegrees: Int = 0
    @State private var mirroredHorizontal = false
    @State private var mirroredVertical = false
    @State private var cropPreset: CropAspectPreset = .original
    @State private var hasServerEdits = false
    @State private var isSaving = false

    private var hasPendingEdits: Bool {
        rotationDegrees != 0 || mirroredHorizontal || mirroredVertical || cropPreset != .original
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 8)

                ZStack {
                    if let img = previewImage {
                        Image(uiImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .rotationEffect(.degrees(Double(rotationDegrees)))
                            .scaleEffect(
                                x: mirroredHorizontal ? -1 : 1,
                                y: mirroredVertical ? -1 : 1
                            )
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
                        rotationDegrees = (rotationDegrees + 270) % 360
                    }
                    editToolButton(title: "Rotate Right", icon: "rotate.right") {
                        Haptics.lightImpact()
                        rotationDegrees = (rotationDegrees + 90) % 360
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
                    .disabled(!hasPendingEdits || isSaving)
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
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        let key = ImagePipeline.RequestKey(accountID: account.id, resourceID: item.id, variant: .preview, maxPixelSize: 1600)
        previewImage = try? await appState.imagePipeline.image(for: key, client: client)
        if let existing = try? await client.fetchAssetEdits(id: item.id) {
            hasServerEdits = !existing.edits.isEmpty
        }
    }

    private func applyEdits() async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        var actions: [AssetEditActionItem] = []
        if rotationDegrees != 0 {
            actions.append(.rotate(RotateParameters(angle: rotationDegrees)))
        }
        if mirroredHorizontal {
            actions.append(.mirror(MirrorParameters(axis: .horizontal)))
        }
        if mirroredVertical {
            actions.append(.mirror(MirrorParameters(axis: .vertical)))
        }
        if let targetRatio = cropPreset.ratio {
            let rawW = asset?.pixelWidth ?? Int(previewImage?.size.width ?? 1000)
            let rawH = asset?.pixelHeight ?? Int(previewImage?.size.height ?? 1000)
            let rotatedSwap = (rotationDegrees == 90 || rotationDegrees == 270)
            let effW = Double(rotatedSwap ? rawH : rawW)
            let effH = Double(rotatedSwap ? rawW : rawH)
            let currentRatio = effW / max(effH, 1)
            let cropW: Double
            let cropH: Double
            if currentRatio > targetRatio {
                cropH = effH
                cropW = effH * targetRatio
            } else {
                cropW = effW
                cropH = effW / targetRatio
            }
            let x = Int(((effW - cropW) / 2.0).rounded())
            let y = Int(((effH - cropH) / 2.0).rounded())
            actions.append(.crop(CropParameters(x: x, y: y, width: Int(cropW.rounded()), height: Int(cropH.rounded()))))
        }

        guard !actions.isEmpty else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await client.applyAssetEdits(id: item.id, edits: actions)
            await appState.imagePipeline.invalidateAsset(item.id, accountID: account.id)
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast("Edits saved", icon: "crop.rotate")
            onSaved()
            dismiss()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
            await appState.imagePipeline.invalidateAsset(item.id, accountID: account.id)
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast("Reverted to original", icon: "arrow.uturn.backward")
            onSaved()
            dismiss()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}
