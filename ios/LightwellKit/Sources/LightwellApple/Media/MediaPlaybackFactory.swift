#if canImport(AVFoundation)
import AVFoundation
import Foundation
import LightwellCore
import Photos

/// Creates authenticated media playback assets and handles downloading/saving originals.
public enum MediaPlaybackFactory {
    /// Returns an `AVURLAsset` authenticated via the public `AVURLAssetHTTPCookiesKey`
    /// when signed in with a session token. For API-key accounts, downloads to a temporary
    /// file so playback works reliably without undocumented header keys.
    public static func makeVideoAsset(assetID: String, client: ImmichClient) async throws -> AVURLAsset {
        let url = client.videoPlaybackURL(assetID: assetID)
        let cookies = client.videoSessionCookies()
        if !cookies.isEmpty {
            return AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
        }
        // Fallback for API-key accounts where session cookies are not available
        let data = try await client.fetchData(url: url)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "lightwell-video-\(assetID).mp4")
        try data.write(to: tempURL, options: .atomic)
        return AVURLAsset(url: tempURL)
    }

    /// Downloads the original asset bytes into a temporary file suitable for Share Sheet or Save.
    public static func downloadOriginalToTemporaryFile(
        assetID: String,
        suggestedFilename: String,
        client: ImmichClient
    ) async throws -> URL {
        let data = try await client.fetchData(url: client.originalURL(assetID: assetID))
        let safeName = suggestedFilename.isEmpty ? "\(assetID).bin" : suggestedFilename
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "LightwellExport-\(assetID)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: safeName)
        try data.write(to: dest, options: .atomic)
        return dest
    }

    /// Saves a downloaded local file (image or video) to the user's Apple Photos library.
    public static func saveToPhotoLibrary(fileURL: URL, isVideo: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            if isVideo {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            } else {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }
        }
    }
}

public enum PhotoLibrarySaveError: Error, LocalizedError, Sendable {
    case permissionDenied

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Photo Library access is required to save media."
        }
    }
}
#endif
