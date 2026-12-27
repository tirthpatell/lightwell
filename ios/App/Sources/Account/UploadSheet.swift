import LightwellApple
import LightwellCore
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct UploadSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var pickerItems: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: 50,
                        matching: .any(of: [.images, .videos]),
                        // A converted copy would not be recognized as the same photo.
                        preferredItemEncoding: .current,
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
                                Text("Photos already on the server are not sent again; those in its trash are restored.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .disabled(uploads.isUploading)

                    if libraryAccess == .notDetermined {
                        Button("Allow Photo Library Access") {
                            Task { await appState.backupService.requestLibraryAccess() }
                        }
                    } else if libraryAccess != .authorized {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                } footer: {
                    if libraryAccess != .authorized {
                        Text("Without full access to your photo library, Live Photos are uploaded without their motion, favorites lose their mark, and pictures without a date inside may appear under today.")
                    }
                }

                if !uploads.items.isEmpty {
                    Section {
                        ForEach(uploads.items) { item in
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
                            if !uploads.isUploading {
                                if uploads.failedCount > 0 {
                                    Button("Retry Failed") { retryFailed() }
                                        .font(.caption)
                                }
                                Button("Clear") { uploads.clearFinished() }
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
                upload(newItems)
            }
            // iOS suspends the app when the screen locks, which would stop the uploads.
            .onChange(of: uploads.isUploading, initial: true) { _, isRunning in
                UIApplication.shared.isIdleTimerDisabled = isRunning
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    private var uploads: PhotoUploadService { appState.uploadService }

    private var libraryAccess: PHAuthorizationStatus { appState.backupService.authorizationStatus }

    @ViewBuilder
    private func statusIcon(for state: UploadQueueItem.State) -> some View {
        switch state {
        case .waiting, .uploading:
            ProgressView()
                .controlSize(.small)
        case .uploaded, .restored:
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
        let size = item.byteCount == 0
            ? ""
            : " • " + ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
        switch item.state {
        case .waiting: return "Waiting…"
        case .uploading: return "Uploading" + size
        case .uploaded: return "Uploaded" + size
        case .duplicate: return "Already on server" + size
        case .restored: return "Restored from the server’s trash"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private func upload(_ picked: [PhotosPickerItem]) {
        pickerItems = []
        guard let accountID = appState.activeAccount?.id, let client = appState.activeClient else { return }
        // Asking for the item without permission would bring up the system's question.
        let canReadLibrary = appState.backupService.hasLibraryAccess
        let sources = picked.map { item -> UploadSource in
            if canReadLibrary, let id = item.itemIdentifier, let source = UploadSource.library(ifAvailable: id) {
                return source
            }
            return .file { try await PickedFile.load(item) }
        }
        Task { appState.uploadsFinished(await uploads.upload(sources, account: accountID, using: client)) }
    }

    private func retryFailed() {
        guard let accountID = appState.activeAccount?.id, let client = appState.activeClient else { return }
        Task { appState.uploadsFinished(await uploads.retryFailed(account: accountID, using: client)) }
    }
}

/// Receives a picked item as a file, so long videos do not have to fit in memory and names are kept.
struct PickedFile: Transferable {
    static let folder = FileManager.default.temporaryDirectory
        .appending(path: "LightwellPicked", directoryHint: .isDirectory)

    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        // First the image: a Live Photo offers both.
        FileRepresentation(importedContentType: .image) { try PickedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .movie) { try PickedFile(copying: $0.file) }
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
        let isVideo = !item.supportedContentTypes.contains { $0.conforms(to: .image) }
        let created = MediaFileUploader.creationDate(of: file.url)
        return PickedMediaFile(
            url: file.url,
            metadata: UploadMetadata(
                filename: String(file.url.lastPathComponent.dropFirst(37)),
                mimeType: MediaFileUploader.mimeType(forExtension: file.url.pathExtension, isVideo: isVideo),
                createdAt: created,
                modifiedAt: created
            )
        )
    }
}
