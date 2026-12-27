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
        // API-key accounts have no session cookie, so the video is downloaded first.
        let file = exportDirectory.appending(path: "video-\(assetID).mp4")
        if !FileManager.default.fileExists(atPath: file.path) {
            try createExportDirectory(exportDirectory)
            try await client.downloadFile(url: url, to: file)
        }
        return AVURLAsset(url: file)
    }

    /// Holds files for playback, sharing and saving. Emptied at every launch.
    private static var exportDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "LightwellExports", directoryHint: .isDirectory)
    }

    private static func createExportDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public static func removeExports() {
        try? FileManager.default.removeItem(at: exportDirectory)
    }

    /// Downloads an asset into a temporary file suitable for Share Sheet or Save.
    /// `edited` asks for the cropped or rotated version, which the server renders as JPEG.
    public static func downloadOriginalToTemporaryFile(
        assetID: String,
        suggestedFilename: String,
        edited: Bool = false,
        client: ImmichClient
    ) async throws -> URL {
        let directory = exportDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try createExportDirectory(directory)
        var name = (suggestedFilename as NSString).lastPathComponent
        if name.isEmpty || name == "/" { name = assetID }
        if edited { name = (name as NSString).deletingPathExtension + ".jpg" }
        let destination = directory.appending(path: name)
        try await client.downloadFile(url: client.originalURL(assetID: assetID, edited: edited), to: destination)
        return destination
    }

    /// Saves a downloaded local file (image or video) to the user's Apple Photos library.
    /// With `motionURL` it becomes a Live Photo. Returns false when Photos did not accept the pair and only the
    /// still was saved, as happens with the motion photos of other phones.
    @discardableResult
    public static func saveToPhotoLibrary(fileURL: URL, isVideo: Bool, motionURL: URL? = nil) async throws -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.permissionDenied
        }
        if let motionURL {
            do {
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: fileURL, options: nil)
                    request.addResource(with: .pairedVideo, fileURL: motionURL, options: nil)
                }
                return true
            } catch {
                try await saveToPhotoLibrary(fileURL: fileURL, isVideo: false)
                return false
            }
        }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            if isVideo {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            } else {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }
        }
        return true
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
