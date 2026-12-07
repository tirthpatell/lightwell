#if canImport(UIKit)
import Foundation
import LightwellCore
import Observation

/// Manages user-pinned albums cached offline inside `ImagePipeline`'s account-namespaced disk cache.
@MainActor
@Observable
public final class OfflineAlbumStore {
    public private(set) var pinnedAlbumIDs: Set<String> = []
    public private(set) var downloadingProgress: [String: Double] = [:]

    private var activeAccountID: UUID?

    public init() {}

    public func bind(accountID: UUID?) {
        activeAccountID = accountID
        guard let accountID else {
            pinnedAlbumIDs = []
            return
        }
        let stored = UserDefaults.standard.stringArray(forKey: storageKey(for: accountID)) ?? []
        pinnedAlbumIDs = Set(stored)
    }

    public func isPinned(_ albumID: String) -> Bool {
        pinnedAlbumIDs.contains(albumID)
    }

    public func isDownloading(_ albumID: String) -> Bool {
        downloadingProgress[albumID] != nil
    }

    public func pinAlbum(
        albumID: String,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        timelineCache: TimelineDiskCache
    ) async throws -> Int {
        downloadingProgress[albumID] = 0.05
        defer { downloadingProgress[albumID] = nil }

        let filter = TimelineFilter.album(id: albumID)
        let buckets = try await client.fetchTimeBuckets(filter: filter)
        await timelineCache.saveBucketList(buckets, accountID: accountID, filter: filter)

        var allAssetIDs: [String] = []
        for bucket in buckets {
            let payload = try await client.fetchTimeBucket(timeBucket: bucket.timeBucket, filter: filter)
            await timelineCache.saveBucketPayload(payload, timeBucket: bucket.timeBucket, accountID: accountID, filter: filter)
            allAssetIDs.append(contentsOf: payload.id)
        }

        let total = max(allAssetIDs.count, 1)
        for (idx, assetID) in allAssetIDs.enumerated() {
            let thumbKey = ImagePipeline.RequestKey(accountID: accountID, resourceID: assetID, variant: .thumbnail, maxPixelSize: 400)
            let previewKey = ImagePipeline.RequestKey(accountID: accountID, resourceID: assetID, variant: .preview, maxPixelSize: 2000)
            _ = try? await imagePipeline.image(for: thumbKey, client: client)
            _ = try? await imagePipeline.image(for: previewKey, client: client)
            downloadingProgress[albumID] = Double(idx + 1) / Double(total)
        }

        pinnedAlbumIDs.insert(albumID)
        persist()
        return allAssetIDs.count
    }

    public func unpinAlbum(_ albumID: String) {
        pinnedAlbumIDs.remove(albumID)
        persist()
    }

    private func persist() {
        guard let activeAccountID else { return }
        UserDefaults.standard.set(Array(pinnedAlbumIDs), forKey: storageKey(for: activeAccountID))
    }

    private func storageKey(for accountID: UUID) -> String {
        "lightwell.pinnedAlbums.\(accountID.uuidString)"
    }
}
#endif
