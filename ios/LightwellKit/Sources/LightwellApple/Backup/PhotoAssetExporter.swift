#if canImport(Photos)
import CryptoKit
import Foundation
import LightwellCore
import Photos
import UniformTypeIdentifiers

/// What the backup needs to know about a library item, detached from PhotoKit objects.
struct BackupCandidate: Sendable {
    let localIdentifier: String
    let createdAt: Date
    let modifiedAt: Date
    let isFavorite: Bool
    let isLivePhoto: Bool
}

/// Reads originals out of PhotoKit. Deliberately not tied to any actor: Photos calls the data handlers on its
/// own queue, and a closure that inherits `@MainActor` traps there (the crash in 1.0.1's backup).
enum PhotoAssetExporter {
    struct Parts: @unchecked Sendable {
        let primary: PHAssetResource
        let motion: PHAssetResource?
        let duration: TimeInterval?
    }

    static func candidates(albumIdentifiers: [String], includeVideos: Bool) -> [BackupCandidate] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let types: [PHAssetMediaType] = includeVideos ? [.image, .video] : [.image]
        options.predicate = NSPredicate(format: "mediaType IN %@", types.map(\.rawValue))

        var seen = Set<String>()
        var result: [BackupCandidate] = []
        func collect(_ assets: PHFetchResult<PHAsset>) {
            assets.enumerateObjects { asset, _, _ in
                guard seen.insert(asset.localIdentifier).inserted else { return }
                let created = asset.creationDate ?? asset.modificationDate ?? Date()
                result.append(BackupCandidate(
                    localIdentifier: asset.localIdentifier,
                    createdAt: created,
                    modifiedAt: asset.modificationDate ?? created,
                    isFavorite: asset.isFavorite,
                    isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
                ))
            }
        }

        if albumIdentifiers.isEmpty {
            collect(PHAsset.fetchAssets(with: options))
        } else {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albumIdentifiers, options: nil)
                .enumerateObjects { collection, _, _ in
                    collect(PHAsset.fetchAssets(in: collection, options: options))
                }
        }
        return result
    }

    static func albums() -> [LocalPhotoAlbum] {
        var result: [LocalPhotoAlbum] = []
        func collect(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype, keepEmpty: Bool) {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil)
                .enumerateObjects { collection, _, _ in
                    let count = PHAsset.fetchAssets(in: collection, options: nil).count
                    guard count > 0 || keepEmpty else { return }
                    result.append(LocalPhotoAlbum(
                        id: collection.localIdentifier,
                        title: collection.localizedTitle ?? "Album",
                        assetCount: count,
                        isSmartAlbum: type == .smartAlbum
                    ))
                }
        }
        collect(.smartAlbum, .smartAlbumUserLibrary, keepEmpty: true)
        collect(.smartAlbum, .smartAlbumFavorites, keepEmpty: false)
        collect(.album, .albumRegular, keepEmpty: false)
        return result
    }

    static func parts(of localIdentifier: String) throws -> Parts {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw ImmichError.notFound
        }
        let resources = PHAssetResource.assetResources(for: asset)
        func first(_ types: PHAssetResourceType...) -> PHAssetResource? {
            types.lazy.compactMap { type in resources.first { $0.type == type } }.first
        }
        let isVideo = asset.mediaType == .video
        guard let primary = isVideo ? first(.video, .fullSizeVideo) : first(.photo, .fullSizePhoto) else {
            throw ImmichError.notFound
        }
        return Parts(
            primary: primary,
            motion: asset.mediaSubtypes.contains(.photoLive) ? first(.pairedVideo, .fullSizePairedVideo) : nil,
            duration: isVideo ? asset.duration : nil
        )
    }

    static func metadata(for resource: PHAssetResource, candidate: BackupCandidate) -> UploadMetadata {
        UploadMetadata(
            filename: resource.originalFilename,
            mimeType: UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream",
            createdAt: candidate.createdAt,
            modifiedAt: candidate.modifiedAt,
            isFavorite: candidate.isFavorite
        )
    }

    static func sha1Hex(of resource: PHAssetResource, allowsNetwork: Bool) async throws -> String {
        try await read(resource, allowsNetwork: allowsNetwork) { _ in }
    }

    /// Streams the original into `writer` and returns its SHA-1.
    static func write(_ resource: PHAssetResource, to writer: UploadBodyWriter) async throws -> String {
        // Photos delivers chunks one at a time, and the caller touches the writer again only after this returns.
        nonisolated(unsafe) let writer = writer
        return try await read(resource, allowsNetwork: true) { try writer.append($0) }
    }

    private static func read(
        _ resource: PHAssetResource,
        allowsNetwork: Bool,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> String {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowsNetwork
        let reader = ResourceReader(onChunk: onChunk)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard reader.start(continuation) else { return }
                let id = PHAssetResourceManager.default().requestData(for: resource, options: options) { chunk in
                    reader.receive(chunk)
                } completionHandler: { error in
                    reader.complete(error)
                }
                reader.requestID = id
            }
        } onCancel: {
            reader.cancel()
        }
    }
}

/// Collects one PhotoKit data request. Resumes its continuation exactly once, whichever of completion,
/// write error or cancellation comes first.
private final class ResourceReader: @unchecked Sendable {
    private let lock = NSLock()
    private let onChunk: @Sendable (Data) throws -> Void
    private var hasher = Insecure.SHA1()
    private var continuation: CheckedContinuation<String, any Error>?
    private var isCancelled = false
    private var storedRequestID: PHAssetResourceDataRequestID?

    init(onChunk: @escaping @Sendable (Data) throws -> Void) {
        self.onChunk = onChunk
    }

    var requestID: PHAssetResourceDataRequestID? {
        get { lock.withLock { storedRequestID } }
        set {
            let cancelNow = lock.withLock {
                storedRequestID = newValue
                return isCancelled
            }
            if cancelNow, let newValue {
                PHAssetResourceManager.default().cancelDataRequest(newValue)
            }
        }
    }

    /// Returns false when the task was cancelled before the request began.
    func start(_ continuation: CheckedContinuation<String, any Error>) -> Bool {
        let started = lock.withLock {
            guard !isCancelled else { return false }
            self.continuation = continuation
            return true
        }
        if !started { continuation.resume(throwing: CancellationError()) }
        return started
    }

    func receive(_ chunk: Data) {
        // Written under the lock, so nothing is appended after a cancelled caller has moved on.
        let failure: (any Error)? = lock.withLock {
            guard continuation != nil else { return nil }
            do {
                hasher.update(data: chunk)
                try onChunk(chunk)
                return nil
            } catch {
                return error
            }
        }
        if let failure { finish(.failure(failure), cancelRequest: true) }
    }

    func complete(_ error: (any Error)?) {
        if let error {
            finish(.failure(error))
        } else {
            finish(.success(lock.withLock { hasher.finalize().hexString }))
        }
    }

    func cancel() {
        lock.withLock { isCancelled = true }
        finish(.failure(CancellationError()), cancelRequest: true)
    }

    private func finish(_ result: Result<String, any Error>, cancelRequest: Bool = false) {
        let (pending, id) = lock.withLock {
            defer { continuation = nil }
            return (continuation, storedRequestID)
        }
        if cancelRequest, let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        pending?.resume(with: result)
    }
}
#endif
