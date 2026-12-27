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
    /// Edited, or something Photos treats alike, such as slow motion.
    let hasAdjustments: Bool

    init(_ asset: PHAsset) {
        localIdentifier = asset.localIdentifier
        createdAt = asset.creationDate ?? asset.modificationDate ?? Date()
        modifiedAt = asset.modificationDate ?? createdAt
        isFavorite = asset.isFavorite
        isLivePhoto = asset.mediaSubtypes.contains(.photoLive)
        hasAdjustments = asset.hasAdjustments
    }
}

/// Reads files out of PhotoKit. Deliberately not tied to any actor: Photos calls the data handlers on its
/// own queue, and a closure that inherits `@MainActor` traps there (the crash in 1.0.1's backup).
enum PhotoAssetExporter {
    struct Parts: @unchecked Sendable {
        /// What Photos shows: the edited version if there is one.
        let primary: PHAssetResource
        let isEdited: Bool
        /// The untouched file of an edited item.
        let original: PHAssetResource?
        let motion: PHAssetResource?
        let duration: TimeInterval?
        let filename: String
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
                result.append(BackupCandidate(asset))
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

    /// Nil when the item is gone or Lightwell may not see it.
    static func candidate(for localIdentifier: String) -> BackupCandidate? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject.map(BackupCandidate.init)
    }

    /// Selected ones are listed even when they are empty, so that they can be deselected.
    static func albums(selected: [String]) -> [LocalPhotoAlbum] {
        var result: [LocalPhotoAlbum] = []
        func collect(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype, keepEmpty: Bool) {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil)
                .enumerateObjects { collection, _, _ in
                    let count = PHAsset.fetchAssets(in: collection, options: nil).count
                    guard count > 0 || keepEmpty || selected.contains(collection.localIdentifier) else { return }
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

    /// Deleted albums, and those of another device: their identifiers are not the same everywhere.
    static func missingAlbums(among identifiers: [String]) -> [String] {
        guard !identifiers.isEmpty else { return [] }
        var found = Set<String>()
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: identifiers, options: nil)
            .enumerateObjects { collection, _, _ in found.insert(collection.localIdentifier) }
        return identifiers.filter { !found.contains($0) }
    }

    /// Asynchronous only to stay off the main thread.
    static func parts(of localIdentifier: String) async throws -> Parts {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw ImmichError.notFound
        }
        let resources = PHAssetResource.assetResources(for: asset)
        func first(_ types: PHAssetResourceType...) -> PHAssetResource? {
            types.lazy.compactMap { type in resources.first { $0.type == type } }.first
        }
        let isVideo = asset.mediaType == .video
        let edited = isVideo ? first(.fullSizeVideo) : first(.fullSizePhoto)
        let original = isVideo ? first(.video) : first(.photo)
        guard let primary = edited ?? original else { throw ImmichError.notFound }
        return Parts(
            primary: primary,
            isEdited: edited != nil,
            original: edited == nil ? nil : original,
            motion: asset.mediaSubtypes.contains(.photoLive) ? first(.fullSizePairedVideo, .pairedVideo) : nil,
            duration: isVideo ? asset.duration : nil,
            filename: filename(
                of: primary,
                namedAfter: (original ?? first(.photo, .video) ?? primary).originalFilename
            )
        )
    }

    static func metadata(for resource: PHAssetResource, filename: String, item: BackupCandidate) -> UploadMetadata {
        UploadMetadata(
            filename: filename,
            mimeType: UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream",
            createdAt: item.createdAt,
            modifiedAt: item.modifiedAt,
            isFavorite: item.isFavorite
        )
    }

    /// Edited files are all called "FullSizeRender", so they take the original's name. Some apps save files without
    /// an extension, which the server refuses.
    static func filename(of resource: PHAssetResource, namedAfter name: String) -> String {
        let own = resource.originalFilename
        let isOwnName = own == name
        if isOwnName, knownExtension(of: own) != nil { return own }
        let type = UTType(resource.uniformTypeIdentifier)
        let fallback = type?.isDynamic == false ? type?.preferredFilenameExtension : nil
        guard let ext = knownExtension(of: own) ?? fallback else { return isOwnName ? own : name }
        let base = knownExtension(of: name) == nil ? name : (name as NSString).deletingPathExtension
        return "\(base.isEmpty ? "Item" : base).\(ext)"
    }

    private static func knownExtension(of name: String) -> String? {
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && UTType(filenameExtension: ext)?.isDynamic == false ? ext : nil
    }

    static func sha1Hex(of resource: PHAssetResource, allowsNetwork: Bool) async throws -> String {
        try await read(resource, allowsNetwork: allowsNetwork) { _ in }
    }

    /// Streams the file into `writer` and returns its SHA-1.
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
