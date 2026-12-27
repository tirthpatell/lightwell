import Foundation

/// A finished multipart body on disk, ready for `ImmichClient.uploadAsset`. Call `discard()` when done with it.
public struct PreparedUpload: Sendable {
    public let bodyURL: URL
    public let boundary: String
    public let sha1Hex: String

    public init(bodyURL: URL, boundary: String, sha1Hex: String) {
        self.bodyURL = bodyURL
        self.boundary = boundary
        self.sha1Hex = sha1Hex
    }

    public func discard() {
        try? FileManager.default.removeItem(at: bodyURL)
    }
}

/// What Immich wants to know about a file besides its bytes.
public struct UploadMetadata: Sendable {
    public var filename: String
    public var mimeType: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var isFavorite: Bool
    public var visibility: AssetVisibility
    public var duration: TimeInterval?

    public init(
        filename: String,
        mimeType: String,
        createdAt: Date,
        modifiedAt: Date,
        isFavorite: Bool = false,
        visibility: AssetVisibility = .timeline,
        duration: TimeInterval? = nil
    ) {
        self.filename = filename
        self.mimeType = mimeType
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.isFavorite = isFavorite
        self.visibility = visibility
        self.duration = duration
    }
}

/// Writes the multipart body of an upload straight to a temporary file, chunk by chunk, so a video of any
/// size needs neither its size in memory nor a second copy on disk. Not thread-safe.
public final class UploadBodyWriter {
    public static var directory: URL {
        FileManager.default.temporaryDirectory.appending(path: "LightwellUploads", directoryHint: .isDirectory)
    }

    public let url: URL
    public let boundary: String
    private let handle: FileHandle
    private let visibility: AssetVisibility

    public init(metadata: UploadMetadata) throws {
        boundary = "Lightwell-\(UUID().uuidString)"
        visibility = metadata.visibility
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        url = Self.directory.appending(path: "\(boundary).body")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)

        try writeField("fileCreatedAt", ImmichDateParser.iso8601String(from: metadata.createdAt))
        try writeField("fileModifiedAt", ImmichDateParser.iso8601String(from: metadata.modifiedAt))
        try writeField("filename", metadata.filename)
        try writeField("isFavorite", metadata.isFavorite ? "true" : "false")
        if let duration = metadata.duration, duration > 0 {
            try writeField("duration", "\(Int((duration * 1000).rounded()))")
        }
        try write("--\(boundary)\r\n")
        try write("Content-Disposition: form-data; name=\"assetData\"; filename=\"\(Self.quoted(metadata.filename))\"\r\n")
        try write("Content-Type: \(metadata.mimeType)\r\n\r\n")
    }

    public func append(_ chunk: Data) throws {
        try handle.write(contentsOf: chunk)
    }

    /// Closes the file part and the body. `livePhotoVideoID` links a still to its already uploaded motion video,
    /// `visibility` replaces the one in the metadata.
    public func finish(
        sha1Hex: String,
        livePhotoVideoID: String? = nil,
        visibility: AssetVisibility? = nil
    ) throws -> PreparedUpload {
        try write("\r\n")
        try writeField("visibility", (visibility ?? self.visibility).rawValue)
        if let livePhotoVideoID {
            try writeField("livePhotoVideoId", livePhotoVideoID)
        }
        try write("--\(boundary)--\r\n")
        try handle.close()
        return PreparedUpload(bodyURL: url, boundary: boundary, sha1Hex: sha1Hex)
    }

    public func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// Bodies left behind when the app was killed in the middle of an upload.
    public static func removeLeftovers() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeField(_ name: String, _ value: String) throws {
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    private func write(_ text: String) throws {
        try handle.write(contentsOf: Data(text.utf8))
    }

    /// Quotes and line breaks in a file name would end the header early.
    private static func quoted(_ filename: String) -> String {
        filename
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
