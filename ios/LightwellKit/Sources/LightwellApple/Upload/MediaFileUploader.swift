import CryptoKit
import Foundation
import LightwellCore
import UniformTypeIdentifiers

public enum UploadOutcome: Sendable, Equatable {
    case uploaded
    case duplicate
}

/// Uploads a file that is already on disk, without ever holding it in memory.
public enum MediaFileUploader {
    private static let chunkSize = 1 << 20

    public static func upload(
        fileURL: URL,
        metadata: UploadMetadata,
        using client: ImmichClient
    ) async throws -> UploadOutcome {
        let upload = try prepare(fileURL: fileURL, metadata: metadata)
        defer { upload.discard() }

        if try await existing(sha1Hex: upload.sha1Hex, using: client) != nil { return .duplicate }
        let response = try await client.uploadAsset(upload)
        return response.status == "duplicate" ? .duplicate : .uploaded
    }

    /// The server's entry for a file it already has.
    static func existing(sha1Hex: String, using client: ImmichClient) async throws -> BulkUploadCheckResult? {
        let check = try await client.checkBulkUpload(items: [BulkUploadCheckItem(id: "0", checksum: sha1Hex)])
        return check.results.first(where: \.isDuplicate)
    }

    private static func prepare(fileURL: URL, metadata: UploadMetadata) throws -> PreparedUpload {
        let writer = try UploadBodyWriter(metadata: metadata)
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            var hasher = Insecure.SHA1()
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                try writer.append(chunk)
                return true
            }) {
                try Task.checkCancellation()
            }
            return try writer.finish(sha1Hex: hasher.finalize().hexString)
        } catch {
            writer.discard()
            throw error
        }
    }

    public static func mimeType(forExtension ext: String, isVideo: Bool) -> String {
        UTType(filenameExtension: ext)?.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg")
    }
}

extension BulkUploadCheckResult {
    var isDuplicate: Bool { action == "reject" && reason == "duplicate" }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
