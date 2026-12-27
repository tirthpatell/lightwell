import CryptoKit
import Foundation
import LightwellCore
import UniformTypeIdentifiers

public enum UploadOutcome: Sendable, Equatable {
    case uploaded
    case duplicate
    /// Was in the server's trash and has been taken out of it.
    case restored(assetID: String)
    /// Is in the server's trash and was left there.
    case inTrash
}

/// The server refuses every further file of this account.
public struct QuotaExceededError: LocalizedError {
    public var errorDescription: String? { "Your storage quota on the server is used up." }
}

/// Uploads a file that is already on disk, without ever holding it in memory. For files a person chose: one that is
/// in the server's trash is restored.
public enum MediaFileUploader {
    private static let chunkSize = 1 << 20

    public static func upload(
        fileURL: URL,
        metadata: UploadMetadata,
        using client: ImmichClient
    ) async throws -> UploadOutcome {
        let upload = try prepare(fileURL: fileURL, metadata: metadata)
        defer { upload.discard() }

        if let match = try await existing(sha1Hex: upload.sha1Hex, using: client) {
            guard match.isTrashed == true, let assetID = match.assetId else { return .duplicate }
            _ = try await client.restoreAssets(ids: [assetID])
            return .restored(assetID: assetID)
        }
        let response = try await client.send(upload)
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

    /// For files without a date inside. Handing over a file gives the copy a new creation date, but often keeps the
    /// date of the last change.
    public static func creationDate(of fileURL: URL) -> Date {
        let values = try? fileURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return [values?.creationDate, values?.contentModificationDate].compactMap { $0 }.min() ?? Date()
    }

    public static func mimeType(forExtension ext: String, isVideo: Bool) -> String {
        UTType(filenameExtension: ext)?.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg")
    }
}

extension ImmichClient {
    func send(_ upload: PreparedUpload) async throws -> UploadAssetResponse {
        do {
            return try await uploadAsset(upload)
        } catch ImmichError.serverError(400, let message?) where message.localizedCaseInsensitiveContains("quota") {
            throw QuotaExceededError()
        }
    }
}

extension BulkUploadCheckResult {
    var isDuplicate: Bool { action == "reject" && reason == "duplicate" }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
