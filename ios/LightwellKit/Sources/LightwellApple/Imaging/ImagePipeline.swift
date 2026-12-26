#if canImport(UIKit)
import CoreGraphics
import Foundation
import ImageIO
import LightwellCore
import UIKit

/// Unified image loading pipeline for Lightwell:
/// 1. Decoded in-memory `NSCache` (costed by decoded pixel bytes)
/// 2. Account-namespaced disk cache (`Library/Caches/Lightwell/Images/<accountID>/`)
///    and the permanent copies of offline albums (`Application Support/Lightwell/Offline/<accountID>/`)
/// 3. Authenticated network download via `ImmichClient`, shared between requests and cancelled when nobody waits
/// 4. Off-main-thread ImageIO downsampling (native WebP, HEIC, JPEG, PNG support)
public actor ImagePipeline {
    public struct RequestKey: Hashable, Sendable {
        public let accountID: UUID
        public let resourceID: String
        public let variant: Variant
        public let maxPixelSize: Int
        /// Kept in memory only. For the Locked Folder, whose photos must not end up on disk.
        public let isPrivate: Bool

        public enum Variant: String, Hashable, Sendable {
            case thumbnail
            case preview
            case fullsize
            case original
            case personThumbnail
            case userAvatar
        }

        public init(
            accountID: UUID,
            resourceID: String,
            variant: Variant,
            maxPixelSize: Int,
            isPrivate: Bool = false
        ) {
            self.isPrivate = isPrivate
            self.accountID = accountID
            self.resourceID = resourceID
            self.variant = variant
            self.maxPixelSize = maxPixelSize
        }

        fileprivate var memoryKey: NSString {
            "\(accountID.uuidString)|\(variant.rawValue)|\(resourceID)|\(maxPixelSize)" as NSString
        }

        fileprivate var diskFileName: String {
            let safe = resourceID.replacingOccurrences(of: "/", with: "_")
            return "\(variant.rawValue)-\(safe).img"
        }
    }

    private final class SendableCache: @unchecked Sendable {
        let cache = NSCache<NSString, UIImage>()
        init(totalCostLimit: Int) {
            cache.totalCostLimit = totalCostLimit
            cache.countLimit = 800
        }
    }

    private let memoryCache: SendableCache
    private let thumbHashCache: SendableCache
    private struct Flight {
        let id = UUID()
        let task: Task<UIImage, any Error>
        var waiters = 0
    }

    private let diskRootURL: URL
    private let offlineRootURL: URL
    private var inFlight: [RequestKey: Flight] = [:]
    private var prefetchTasks: [RequestKey: Task<Void, Never>] = [:]
    /// Signed out since launch. Account ids are never used twice.
    private var removedAccounts: Set<UUID> = []

    public init(memoryLimitBytes: Int = 180 * 1024 * 1024) {
        self.memoryCache = SendableCache(totalCostLimit: memoryLimitBytes)
        self.thumbHashCache = SendableCache(totalCostLimit: 24 * 1024 * 1024)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.diskRootURL = caches
            .appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "Images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: diskRootURL, withIntermediateDirectories: true)
        self.offlineRootURL = URL.applicationSupportDirectory
            .appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "Offline", directoryHint: .isDirectory)
    }

    // MARK: - Synchronous Fast Paths (Main-thread safe)

    nonisolated public func cachedImage(for key: RequestKey) -> UIImage? {
        memoryCache.cache.object(forKey: key.memoryKey)
    }

    nonisolated public func thumbHashImage(for base64: String?) -> UIImage? {
        guard let base64, !base64.isEmpty else { return nil }
        let key = base64 as NSString
        if let existing = thumbHashCache.cache.object(forKey: key) {
            return existing
        }
        guard let decoded = ThumbHashDecoder.decode(base64: base64),
              let image = Self.makeUIImage(from: decoded)
        else {
            return nil
        }
        let cost = decoded.width * decoded.height * 4
        thumbHashCache.cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    // MARK: - Asynchronous Loading

    public func image(
        for key: RequestKey,
        client: ImmichClient
    ) async throws -> UIImage {
        if let hit = memoryCache.cache.object(forKey: key.memoryKey) {
            return hit
        }

        // No suspension between joining and awaiting, so a flight always knows its waiters.
        var flight = inFlight[key] ?? Flight(task: startLoading(key, client: client))
        flight.waiters += 1
        inFlight[key] = flight
        let (id, task) = (flight.id, flight.task)

        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            Task { await self.leave(key, flight: id) }
        }
        if inFlight[key]?.id == id { inFlight[key] = nil }
        let image = try result.get()
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memoryCache.cache.setObject(image, forKey: key.memoryKey, cost: max(cost, 1))
        return image
    }

    private func startLoading(_ key: RequestKey, client: ImmichClient) -> Task<UIImage, any Error> {
        Task.detached(priority: .userInitiated) { [diskRootURL, offlineRootURL] in
            let fileURL = Self.diskURL(root: diskRootURL, key: key)
            for url in [Self.diskURL(root: offlineRootURL, key: key), fileURL] {
                if let data = try? Data(contentsOf: url),
                   let decoded = Self.downsample(data: data, maxPixelSize: key.maxPixelSize)
                {
                    return decoded
                }
            }

            let data = try await client.fetchData(url: Self.endpointURL(for: key, client: client))
            guard let decoded = Self.downsample(data: data, maxPixelSize: key.maxPixelSize) else {
                throw ImmichError.decodingFailed("Unable to decode image bytes")
            }
            if !key.isPrivate { await self.saveToDisk(data, at: fileURL) }
            return decoded
        }
    }

    /// On the actor, so it cannot run in the middle of `clearAccountCache` or `invalidateAsset`. Both cancel the
    /// download first: files they delete must not come back.
    private func saveToDisk(_ data: Data, at fileURL: URL) {
        guard !Task.isCancelled else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    private func cancelLoads(where matches: (RequestKey) -> Bool) {
        cancelPrefetch(keys: prefetchTasks.keys.filter(matches))
        for (key, flight) in inFlight where matches(key) {
            flight.task.cancel()
            inFlight[key] = nil
        }
    }

    public func prefetch(keys: [RequestKey], client: ImmichClient) {
        for key in keys {
            if memoryCache.cache.object(forKey: key.memoryKey) != nil { continue }
            if prefetchTasks[key] != nil || inFlight[key] != nil { continue }
            prefetchTasks[key] = Task {
                _ = try? await self.image(for: key, client: client)
                self.removePrefetchHandle(for: key)
            }
        }
    }

    public func cancelPrefetch(keys: [RequestKey]) {
        for key in keys {
            prefetchTasks[key]?.cancel()
            prefetchTasks[key] = nil
        }
    }

    /// Leaves a download; the last one out cancels it, so fast scrolling does not queue up hundreds.
    private func leave(_ key: RequestKey, flight id: UUID) {
        guard var flight = inFlight[key], flight.id == id else { return }
        flight.waiters -= 1
        if flight.waiters <= 0 {
            flight.task.cancel()
            inFlight[key] = nil
        } else {
            inFlight[key] = flight
        }
    }

    // MARK: - Offline Albums

    /// Keeps a permanent copy of the bytes, reusing the cached ones.
    public func storeOffline(
        _ assetID: String,
        variant: RequestKey.Variant,
        accountID: UUID,
        client: ImmichClient
    ) async throws {
        let key = RequestKey(accountID: accountID, resourceID: assetID, variant: variant, maxPixelSize: 0)
        let destination = Self.diskURL(root: offlineRootURL, key: key)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        let cached = Self.diskURL(root: diskRootURL, key: key)
        let data: Data
        if let existing = try? Data(contentsOf: cached) {
            data = existing
        } else {
            data = try await client.fetchData(url: Self.endpointURL(for: key, client: client))
        }
        guard !removedAccounts.contains(accountID) else { throw CancellationError() }
        try createOfflineDirectory(destination.deletingLastPathComponent())
        try data.write(to: destination, options: .atomic)
    }

    public func removeOffline(_ assetIDs: some Sequence<String> & Sendable, accountID: UUID) {
        for assetID in assetIDs {
            for variant in [RequestKey.Variant.thumbnail, .preview] {
                let key = RequestKey(accountID: accountID, resourceID: assetID, variant: variant, maxPixelSize: 0)
                try? FileManager.default.removeItem(at: Self.diskURL(root: offlineRootURL, key: key))
            }
        }
    }

    private func createOfflineDirectory(_ directory: URL) throws {
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var root = offlineRootURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    private func removePrefetchHandle(for key: RequestKey) {
        prefetchTasks[key] = nil
    }

    // MARK: - Cache Management

    public func diskCacheByteCount() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: diskRootURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }

    /// Deletes the oldest files once the cache outgrows `limit`.
    public func trimDiskCache(limit: Int64 = 1_500_000_000) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: diskRootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }
        var files: [(url: URL, size: Int64, used: Date)] = []
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize else { continue }
            files.append((url, Int64(size), values.contentAccessDate ?? .distantPast))
            total += Int64(size)
        }
        guard total > limit else { return }
        for file in files.sorted(by: { $0.used < $1.used }) {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            if total <= limit * 4 / 5 { break }
        }
    }

    /// Leaves the copies of offline albums alone.
    public func clearAllCaches() {
        memoryCache.cache.removeAllObjects()
        thumbHashCache.cache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskRootURL)
        try? FileManager.default.createDirectory(at: diskRootURL, withIntermediateDirectories: true)
    }

    public func clearMemory() {
        memoryCache.cache.removeAllObjects()
    }

    public func clearAccountCache(_ accountID: UUID) {
        removedAccounts.insert(accountID)
        cancelLoads { $0.accountID == accountID }
        memoryCache.cache.removeAllObjects()
        for root in [diskRootURL, offlineRootURL] {
            try? FileManager.default.removeItem(
                at: root.appending(path: accountID.uuidString, directoryHint: .isDirectory)
            )
        }
    }

    public func invalidateAsset(_ assetID: String, accountID: UUID) {
        cancelLoads { $0.accountID == accountID && $0.resourceID == assetID }
        memoryCache.cache.removeAllObjects()
        let variants: [RequestKey.Variant] = [.thumbnail, .preview, .fullsize, .original]
        for variant in variants {
            let key = RequestKey(accountID: accountID, resourceID: assetID, variant: variant, maxPixelSize: 0)
            for root in [diskRootURL, offlineRootURL] {
                try? FileManager.default.removeItem(at: Self.diskURL(root: root, key: key))
            }
        }
    }

    /// After an edit: like `invalidateAsset`, but an offline album keeps a copy, now of the new version.
    public func refreshAsset(_ assetID: String, accountID: UUID, client: ImmichClient) async {
        let pinned = [RequestKey.Variant.thumbnail, .preview].filter { variant in
            let key = RequestKey(accountID: accountID, resourceID: assetID, variant: variant, maxPixelSize: 0)
            return FileManager.default.fileExists(atPath: Self.diskURL(root: offlineRootURL, key: key).path)
        }
        invalidateAsset(assetID, accountID: accountID)
        for variant in pinned {
            try? await storeOffline(assetID, variant: variant, accountID: accountID, client: client)
        }
    }

    // MARK: - Helpers

    private static func diskURL(root: URL, key: RequestKey) -> URL {
        root.appending(path: key.accountID.uuidString, directoryHint: .isDirectory)
            .appending(path: key.diskFileName)
    }

    private static func endpointURL(for key: RequestKey, client: ImmichClient) -> URL {
        switch key.variant {
        case .thumbnail:
            return client.thumbnailURL(assetID: key.resourceID, size: .thumbnail)
        case .preview:
            return client.thumbnailURL(assetID: key.resourceID, size: .preview)
        case .fullsize:
            return client.thumbnailURL(assetID: key.resourceID, size: .fullsize)
        case .original:
            return client.originalURL(assetID: key.resourceID, edited: true)
        case .personThumbnail:
            return client.personThumbnailURL(personID: key.resourceID)
        case .userAvatar:
            return client.userProfileImageURL(userID: key.resourceID)
        }
    }

    private static let largestPixelSize = 6000
    private static let largestHDRPixelSize = 4096

    private static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        // iPhone HDR: a normal image plus a gain map, which ImageIO applies only on request. The result takes
        // 8 bytes per pixel, hence the lower limit.
        let hasGainMap = [kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeHDRGainMap].contains {
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil
        }
        let limit = hasGainMap ? largestHDRPixelSize : largestPixelSize
        var thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Even "full size" goes through here: it applies the EXIF rotation, and the limit keeps a
            // 48-megapixel photo from taking 190 MB.
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize > 0 ? min(maxPixelSize, limit) : limit,
        ]
        if hasGainMap { thumbOptions[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR }
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }

    private static func makeUIImage(from thumb: ThumbHashImage) -> UIImage? {
        let data = Data(thumb.rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let cgImage = CGImage(
            width: thumb.width,
            height: thumb.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: thumb.width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
#endif
