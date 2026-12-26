import Foundation
import LightwellCore
import Observation

public struct UploadQueueItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case preparing
        case uploading
        case uploaded
        case duplicate
        case failed(String)
    }

    public let id: UUID
    public var filename: String
    public var byteCount: Int64
    public var state: State

    public init(id: UUID = UUID(), filename: String, byteCount: Int64 = 0, state: State = .preparing) {
        self.id = id
        self.filename = filename
        self.byteCount = byteCount
        self.state = state
    }
}

/// A picked file waiting in a temporary location; the upload service deletes it when done.
public struct PickedMediaFile: Sendable {
    public let url: URL
    public let metadata: UploadMetadata

    public init(url: URL, metadata: UploadMetadata) {
        self.url = url
        self.metadata = metadata
    }
}

/// Uploads hand-picked photos and videos one at a time, so only one of them is on disk twice.
@MainActor
@Observable
public final class PhotoUploadService {
    public private(set) var items: [UploadQueueItem] = []
    public private(set) var isUploading: Bool = false

    public init() {}

    public var completedCount: Int {
        items.count { $0.state == .uploaded || $0.state == .duplicate }
    }

    public var progress: Double {
        guard !items.isEmpty else { return 0 }
        let settled = items.count {
            switch $0.state {
            case .uploaded, .duplicate, .failed: true
            case .preparing, .uploading: false
            }
        }
        return Double(settled) / Double(items.count)
    }

    public func clearFinished() {
        guard !isUploading else { return }
        items.removeAll()
    }

    /// `loaders` fetch one picked item each; they run only when it is that item's turn.
    public func upload(
        _ loaders: [@Sendable () async throws -> PickedMediaFile],
        using client: ImmichClient
    ) async -> Int {
        guard !loaders.isEmpty, !isUploading else { return 0 }
        isUploading = true
        defer { isUploading = false }

        let ids = loaders.map { _ in UUID() }
        items.insert(
            contentsOf: ids.enumerated().map { UploadQueueItem(id: $1, filename: "Item \($0 + 1)") },
            at: 0
        )

        var uploadedCount = 0
        for (id, load) in zip(ids, loaders) {
            do {
                let file = try await load()
                defer { try? FileManager.default.removeItem(at: file.url) }
                let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                update(id) {
                    $0.filename = file.metadata.filename
                    $0.byteCount = Int64(size)
                    $0.state = .uploading
                }
                let outcome = try await MediaFileUploader.upload(fileURL: file.url, metadata: file.metadata, using: client)
                update(id) { $0.state = outcome == .uploaded ? .uploaded : .duplicate }
                if outcome == .uploaded { uploadedCount += 1 }
            } catch {
                update(id) { $0.state = .failed(error.localizedDescription) }
            }
        }
        return uploadedCount
    }

    private func update(_ id: UUID, _ change: (inout UploadQueueItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
