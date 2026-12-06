import LightwellApple
import LightwellCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct UploadSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isPreparingSelection = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: 50,
                        matching: .any(of: [.images, .videos]),
                        photoLibrary: .shared()
                    ) {
                        HStack(spacing: 14) {
                            Image(systemName: "photo.badge.plus.fill")
                                .font(.title2)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Choose Photos & Videos")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("Duplicates are skipped automatically via SHA-1 checksum.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .disabled(appState.uploadService.isUploading || isPreparingSelection)
                }

                if isPreparingSelection {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Preparing selected items…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !appState.uploadService.items.isEmpty {
                    Section {
                        ForEach(appState.uploadService.items) { item in
                            HStack(spacing: 12) {
                                statusIcon(for: item.state)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.filename)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(statusSubtitle(for: item))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    } header: {
                        HStack {
                            Text("Upload Queue")
                            Spacer()
                            if !appState.uploadService.isUploading {
                                Button("Clear") {
                                    appState.uploadService.clearFinished()
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Upload to Immich")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: pickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task { await handleSelectedItems(newItems) }
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for state: UploadQueueItem.State) -> some View {
        switch state {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .checking, .uploading:
            ProgressView()
                .controlSize(.small)
        case .uploaded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .duplicate:
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private func statusSubtitle(for item: UploadQueueItem) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)
        switch item.state {
        case .queued: return "Queued • \(size)"
        case .checking: return "Checking duplicates • \(size)"
        case .uploading: return "Uploading • \(size)"
        case .uploaded: return "Uploaded • \(size)"
        case .duplicate: return "Already on server • \(size)"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private func handleSelectedItems(_ items: [PhotosPickerItem]) async {
        guard let client = appState.activeClient else { return }
        isPreparingSelection = true
        var payloads: [(data: Data, filename: String, mimeType: String, createdAt: Date)] = []

        for (index, item) in items.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let utType = item.supportedContentTypes.first
                let ext = utType?.preferredFilenameExtension ?? "jpg"
                let mime = PhotoUploadService.mimeType(for: utType)
                let name = "IMG_\(Int(Date().timeIntervalSince1970))_\(index + 1).\(ext)"
                payloads.append((data: data, filename: name, mimeType: mime, createdAt: Date()))
            }
        }
        pickerItems = []
        isPreparingSelection = false

        let uploaded = await appState.uploadService.upload(payloads: payloads, using: client)
        if uploaded > 0 {
            appState.notifyLibraryChanged()
            appState.showToast("Uploaded \(uploaded) item\(uploaded == 1 ? "" : "s")")
        }
    }
}
