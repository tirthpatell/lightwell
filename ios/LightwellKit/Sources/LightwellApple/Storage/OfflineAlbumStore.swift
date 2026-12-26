#if canImport(UIKit)
import Foundation
import LightwellCore
import Observation

public enum OfflineAlbumError: Error, LocalizedError {
    case incomplete(missing: Int)

    public var errorDescription: String? {
        switch self {
        case .incomplete(let missing):
            "\(missing) item\(missing == 1 ? "" : "s") couldn’t be downloaded. Try again to finish."
        }
    }
}

/// Albums kept for offline viewing: their photo list and previews are stored permanently, outside the
/// cache that iOS or "Clear Image Cache" may empty.
@MainActor
@Observable
public final class OfflineAlbumStore {
    /// The photos stored for each pinned album.
    private var pinnedAssets: [String: Set<String>] = [:]
    public private(set) var downloadingProgress: [String: Double] = [:]

    @ObservationIgnored private var activeAccountID: UUID?

    public init() {}

    public func bind(accountID: UUID?) {
        guard activeAccountID != accountID else { return }
        activeAccountID = accountID
        pinnedAssets = accountID.map(savedPins) ?? [:]
    }

    private func savedPins(of accountID: UUID) -> [String: Set<String>] {
        UserDefaults.standard.data(forKey: storageKey(for: accountID))
            .flatMap { try? JSONDecoder().decode([String: Set<String>].self, from: $0) } ?? [:]
    }

    public func forgetAccount(_ accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: storageKey(for: accountID))
        if activeAccountID == accountID { pinnedAssets = [:] }
    }

    public func isPinned(_ albumID: String) -> Bool {
        pinnedAssets[albumID] != nil
    }

    public func isDownloading(_ albumID: String) -> Bool {
        downloadingProgress[albumID] != nil
    }

    /// Whether the album has grown or shrunk since it was stored.
    public func needsUpdate(_ album: Album) -> Bool {
        pinnedAssets[album.id].map { $0.count != album.assetCount } ?? false
    }

    /// Downloads what is missing, so running it again completes or updates an album.
    public func pinAlbum(
        albumID: String,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        timelineCache: TimelineDiskCache
    ) async throws -> Int {
        guard downloadingProgress[albumID] == nil else { return 0 }
        downloadingProgress[albumID] = 0.02
        defer { downloadingProgress[albumID] = nil }

        let filter = TimelineFilter.album(id: albumID)
        let buckets = try await client.fetchTimeBuckets(filter: filter)
        await timelineCache.saveBucketList(buckets, accountID: accountID, filter: filter)

        var assetIDs: [String] = []
        for bucket in buckets {
            let payload = try await client.fetchTimeBucket(timeBucket: bucket.timeBucket, filter: filter)
            await timelineCache.saveBucketPayload(payload, timeBucket: bucket.timeBucket, accountID: accountID, filter: filter)
            assetIDs.append(contentsOf: payload.id)
        }

        var stored = Set<String>()
        for (index, assetID) in assetIDs.enumerated() {
            guard activeAccountID == accountID else {
                await abandon(assetIDs.prefix(index), accountID: accountID, imagePipeline: imagePipeline)
                throw CancellationError()
            }
            do {
                for variant in [ImagePipeline.RequestKey.Variant.thumbnail, .preview] {
                    try await imagePipeline.storeOffline(assetID, variant: variant, accountID: accountID, client: client)
                }
                stored.insert(assetID)
            } catch ImmichError.networkError(let detail) {
                throw ImmichError.networkError(detail)
            } catch {
                // One unreadable item must not stop the album; it is reported below.
            }
            downloadingProgress[albumID] = Double(index + 1) / Double(assetIDs.count)
        }

        guard activeAccountID == accountID else {
            await abandon(assetIDs[...], accountID: accountID, imagePipeline: imagePipeline)
            throw CancellationError()
        }
        let previous = pinnedAssets[albumID] ?? []
        pinnedAssets[albumID] = stored
        persist()
        await removeUnused(previous.subtracting(stored), accountID: accountID, imagePipeline: imagePipeline)
        if stored.count < Set(assetIDs).count {
            throw OfflineAlbumError.incomplete(missing: Set(assetIDs).count - stored.count)
        }
        return stored.count
    }

    public func unpinAlbum(_ albumID: String, imagePipeline: ImagePipeline) async {
        guard let accountID = activeAccountID, let assets = pinnedAssets.removeValue(forKey: albumID) else { return }
        persist()
        await removeUnused(assets, accountID: accountID, imagePipeline: imagePipeline)
    }

    /// Signed out or switched during a download: leaves nothing behind that no pinned album refers to.
    private func abandon(_ assets: ArraySlice<String>, accountID: UUID, imagePipeline: ImagePipeline) async {
        let used = savedPins(of: accountID).values.reduce(into: Set<String>()) { $0.formUnion($1) }
        await imagePipeline.removeOffline(Set(assets).subtracting(used), accountID: accountID)
    }

    /// A photo can be in several pinned albums.
    private func removeUnused(_ assets: Set<String>, accountID: UUID, imagePipeline: ImagePipeline) async {
        let stillUsed = pinnedAssets.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        await imagePipeline.removeOffline(assets.subtracting(stillUsed), accountID: accountID)
    }

    private func persist() {
        guard let activeAccountID, let data = try? JSONEncoder().encode(pinnedAssets) else { return }
        UserDefaults.standard.set(data, forKey: storageKey(for: activeAccountID))
    }

    private func storageKey(for accountID: UUID) -> String {
        "lightwell.offlineAlbums.v2.\(accountID.uuidString)"
    }
}
#endif
