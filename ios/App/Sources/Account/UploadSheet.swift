import LightwellApple
import LightwellCore
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct UploadSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var pickerItems: [PhotosPickerItem] = []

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
                    .disabled(appState.uploadService.isUploading)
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
        case .preparing, .uploading:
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
        let size = ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
        switch item.state {
        case .preparing: return "Waiting…"
        case .uploading: return "Uploading • \(size)"
        case .uploaded: return "Uploaded • \(size)"
        case .duplicate: return "Already on server • \(size)"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private func handleSelectedItems(_ items: [PhotosPickerItem]) async {
        guard let client = appState.activeClient else { return }
        pickerItems = []
        let loaders = items.map { item in
            { @Sendable () async throws -> PickedMediaFile in try await PickedFile.load(item) }
        }
        let uploaded = await appState.uploadService.upload(loaders, using: client)
        if uploaded > 0 {
            appState.notifyLibraryChanged()
            appState.showToast("Uploaded \(uploaded) item\(uploaded == 1 ? "" : "s")")
        }
    }
}

/// Receives a picked item as a file, so long videos do not have to fit in memory and names are kept.
struct PickedFile: Transferable {
    static let folder = FileManager.default.temporaryDirectory
        .appending(path: "LightwellPicked", directoryHint: .isDirectory)

    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedFile(copying: $0.file) }
    }

    /// The system deletes its file as soon as the import closure returns.
    private init(copying source: URL) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        url = Self.folder.appending(path: "\(UUID().uuidString)-\(source.lastPathComponent)")
        try FileManager.default.copyItem(at: source, to: url)
    }

    static func load(_ item: PhotosPickerItem) async throws -> PickedMediaFile {
        guard let file = try await item.loadTransferable(type: PickedFile.self) else {
            throw CocoaError(.fileReadUnknown)
        }
        // Known when the user has given access to the library; the server prefers the date inside the file anyway.
        let asset = item.itemIdentifier.flatMap {
            PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined
                ? nil
                : PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        let created = asset?.creationDate
            ?? (try? file.url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            ?? Date()
        let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        return PickedMediaFile(
            url: file.url,
            metadata: UploadMetadata(
                filename: String(file.url.lastPathComponent.dropFirst(37)),
                mimeType: MediaFileUploader.mimeType(forExtension: file.url.pathExtension, isVideo: isVideo),
                createdAt: created,
                modifiedAt: asset?.modificationDate ?? created
            )
        )
    }
}
