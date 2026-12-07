#if canImport(UIKit)
import CoreGraphics
import Foundation
import ImageIO
import LightwellCore
import UIKit

/// Unified image loading pipeline for Lightwell:
/// 1. Decoded in-memory `NSCache` (costed by decoded pixel bytes)
/// 2. Account-namespaced disk cache (`Library/Caches/Lightwell/Images/<accountID>/`)
/// 3. Authenticated network download via `ImmichClient` with in-flight request coalescing
/// 4. Off-main-thread ImageIO downsampling (native WebP, HEIC, JPEG, PNG support)
public actor ImagePipeline {
    public struct RequestKey: Hashable, Sendable {
        public let accountID: UUID
        public let resourceID: String
        public let variant: Variant
        public let maxPixelSize: Int

        public enum Variant: String, Hashable, Sendable {
            case thumbnail
            case preview
            case fullsize
            case original
            case personThumbnail
            case userAvatar
        }

        public init(accountID: UUID, resourceID: String, variant: Variant, maxPixelSize: Int) {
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
    private let diskRootURL: URL
    private var inFlight: [RequestKey: Task<UIImage, any Error>] = [:]
    private var prefetchTasks: [RequestKey: Task<Void, Never>] = [:]

    public init(memoryLimitBytes: Int = 180 * 1024 * 1024) {
        self.memoryCache = SendableCache(totalCostLimit: memoryLimitBytes)
        self.thumbHashCache = SendableCache(totalCostLimit: 24 * 1024 * 1024)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.diskRootURL = caches
            .appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "Images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: diskRootURL, withIntermediateDirectories: true)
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

        if let existing = inFlight[key] {
            return try await existing.value
        }

        let task = Task<UIImage, any Error> { [diskRootURL] in
            let fileURL = Self.diskURL(root: diskRootURL, key: key)

            if let diskData = try? Data(contentsOf: fileURL),
               let decoded = Self.downsample(data: diskData, maxPixelSize: key.maxPixelSize)
            {
                return decoded
            }

            let remoteURL = Self.endpointURL(for: key, client: client)
            let data = try await client.fetchData(url: remoteURL)

            // Write original bytes to account-namespaced disk cache
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)

            guard let decoded = Self.downsample(data: data, maxPixelSize: key.maxPixelSize) else {
                throw ImmichError.decodingFailed("Unable to decode image bytes")
            }
            return decoded
        }

        inFlight[key] = task
        do {
            let image = try await task.value
            inFlight[key] = nil
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            memoryCache.cache.setObject(image, forKey: key.memoryKey, cost: max(cost, 1))
            return image
        } catch {
            inFlight[key] = nil
            throw error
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

    public func clearAllCaches() {
        memoryCache.cache.removeAllObjects()
        thumbHashCache.cache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskRootURL)
        try? FileManager.default.createDirectory(at: diskRootURL, withIntermediateDirectories: true)
    }

    public func clearAccountCache(_ accountID: UUID) {
        memoryCache.cache.removeAllObjects()
        let accountDir = diskRootURL.appending(path: accountID.uuidString, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: accountDir)
    }

    public func invalidateAsset(_ assetID: String, accountID: UUID) {
        memoryCache.cache.removeAllObjects()
        let variants: [RequestKey.Variant] = [.thumbnail, .preview, .fullsize, .original]
        for variant in variants {
            let key = RequestKey(accountID: accountID, resourceID: assetID, variant: variant, maxPixelSize: 0)
            let url = Self.diskURL(root: diskRootURL, key: key)
            try? FileManager.default.removeItem(at: url)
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
            return client.originalURL(assetID: key.resourceID)
        case .personThumbnail:
            return client.personThumbnailURL(personID: key.resourceID)
        case .userAvatar:
            return client.userProfileImageURL(userID: key.resourceID)
        }
    }

    private static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        if maxPixelSize <= 0 {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return UIImage(data: data)
            }
            return UIImage(cgImage: cgImage)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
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
