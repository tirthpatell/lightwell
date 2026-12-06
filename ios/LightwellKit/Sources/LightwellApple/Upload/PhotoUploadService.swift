import CryptoKit
import Foundation
import LightwellCore
import Observation
import UniformTypeIdentifiers

public struct UploadQueueItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case queued
        case checking
        case uploading
        case uploaded
        case duplicate
        case failed(String)
    }

    public let id: UUID
    public let filename: String
    public let byteCount: Int
    public var state: State

    public init(id: UUID = UUID(), filename: String, byteCount: Int, state: State = .queued) {
        self.id = id
        self.filename = filename
        self.byteCount = byteCount
        self.state = state
    }
}

/// Manages photo/video uploads with SHA-1 deduplication against the Immich server.
@MainActor
@Observable
public final class PhotoUploadService {
    public private(set) var items: [UploadQueueItem] = []
    public private(set) var isUploading: Bool = false

    public init() {}

    public var completedCount: Int {
        items.filter {
            switch $0.state {
            case .uploaded, .duplicate: return true
            default: return false
            }
        }.count
    }

    public var progress: Double {
        guard !items.isEmpty else { return 0 }
        return Double(completedCount) / Double(items.count)
    }

    public func clearFinished() {
        items.removeAll {
            switch $0.state {
            case .uploaded, .duplicate, .failed: return true
            default: return false
            }
        }
    }

    public func upload(
        payloads: [(data: Data, filename: String, mimeType: String, createdAt: Date)],
        using client: ImmichClient
    ) async -> Int {
        guard !payloads.isEmpty else { return 0 }
        isUploading = true
        defer { isUploading = false }

        var queuedEntries: [(id: UUID, data: Data, filename: String, mimeType: String, createdAt: Date, sha1: String)] = []
        for entry in payloads {
            let id = UUID()
            let digest = Insecure.SHA1.hash(data: entry.data)
            let sha1 = digest.map { String(format: "%02x", $0) }.joined()
            items.insert(UploadQueueItem(id: id, filename: entry.filename, byteCount: entry.data.count, state: .checking), at: 0)
            queuedEntries.append((id, entry.data, entry.filename, entry.mimeType, entry.createdAt, sha1))
        }

        // Pre-flight bulk duplicate check
        var duplicateIDs: Set<String> = []
        let checkItems = queuedEntries.map { BulkUploadCheckItem(id: $0.id.uuidString, checksum: $0.sha1) }
        if let checkResp = try? await client.checkBulkUpload(items: checkItems) {
            for r in checkResp.results where r.action == "reject" && r.reason == "duplicate" {
                duplicateIDs.insert(r.id)
            }
        }

        var uploadedCount = 0
        for entry in queuedEntries {
            if duplicateIDs.contains(entry.id.uuidString) {
                updateState(.duplicate, for: entry.id)
                continue
            }
            updateState(.uploading, for: entry.id)
            do {
                let response = try await client.uploadAsset(
                    data: entry.data,
                    filename: entry.filename,
                    mimeType: entry.mimeType,
                    createdAt: entry.createdAt,
                    modifiedAt: entry.createdAt,
                    sha1Hex: entry.sha1
                )
                if response.status == "duplicate" {
                    updateState(.duplicate, for: entry.id)
                } else {
                    updateState(.uploaded, for: entry.id)
                    uploadedCount += 1
                }
            } catch {
                updateState(.failed(error.localizedDescription), for: entry.id)
            }
        }
        return uploadedCount
    }

    private func updateState(_ state: UploadQueueItem.State, for id: UUID) {
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].state = state
        }
    }

    public static func mimeType(for contentType: UTType?) -> String {
        contentType?.preferredMIMEType ?? "image/jpeg"
    }
}
