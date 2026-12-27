#if canImport(UIKit)
import Foundation
import LightwellCore
import Observation

public enum OfflineAlbumError: Error, LocalizedError {
    case incomplete(missing: Int)

    public var errorDescription: String? {
        switch self {
        case .incomplete(let missing):
            "\(counted(missing, "item")) couldn’t be downloaded. Choose Finish Download to try again."
        }
    }
}

/// Albums kept for offline viewing: their photo list and previews are stored permanently, outside the
/// cache that iOS or "Clear Image Cache" may empty.
@MainActor
@Observable
public final class OfflineAlbumStore {
    /// Videos are stored as still pictures only.
    public struct Stored: Sendable, Equatable {
        public let photos: Int
        public let videos: Int
    }

    private struct Pin: Codable {
        var assets: Set<String>
        /// The order the photo list was stored in; the timeline mirror keeps each order separately.
        var order: AssetOrder
        /// The album's `updatedAt` at that time. Nil after an interrupted download.
        var albumUpdatedAt: String?
    }

    private var pins: [String: Pin] = [:]
    public private(set) var downloadingProgress: [String: Double] = [:]

    @ObservationIgnored private var activeAccountID: UUID?

    public init() {}

    public func bind(accountID: UUID?) {
        guard activeAccountID != accountID else { return }
        activeAccountID = accountID
        pins = accountID.map(savedPins) ?? [:]
    }

    private func savedPins(of accountID: UUID) -> [String: Pin] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: storageKey(for: accountID)) {
            return (try? JSONDecoder().decode([String: Pin].self, from: data)) ?? [:]
        }
        // Up to 1.1 every album was stored newest first.
        let old = defaults.data(forKey: oldStorageKey(for: accountID))
            .flatMap { try? JSONDecoder().decode([String: Set<String>].self, from: $0) } ?? [:]
        return old.mapValues { Pin(assets: $0, order: .desc) }
    }

    public func forgetAccount(_ accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: storageKey(for: accountID))
        UserDefaults.standard.removeObject(forKey: oldStorageKey(for: accountID))
        if activeAccountID == accountID { pins = [:] }
    }

    public func isPinned(_ albumID: String) -> Bool {
        pins[albumID] != nil
    }

    public func isDownloading(_ albumID: String) -> Bool {
        downloadingProgress[albumID] != nil
    }

    /// The order in which a pinned album can be opened without a connection.
    public func storedOrder(of albumID: String) -> AssetOrder? {
        pins[albumID]?.order
    }

    public func isIncomplete(_ album: Album) -> Bool {
        pins[album.id].map { $0.assets.count < album.assetCount } ?? false
    }

    /// Whether the album has changed since it was stored. Adding photos moves `updatedAt`, removing them does not.
    public func needsUpdate(_ album: Album) -> Bool {
        guard let pin = pins[album.id] else { return false }
        return pin.assets.count != album.assetCount || pin.albumUpdatedAt != album.updatedAt
            || pin.order != album.order ?? .desc
    }

    /// Downloads what is missing, so running it again completes or updates an album.
    public func pinAlbum(
        _ album: Album,
        accountID: UUID,
        client: ImmichClient,
        imagePipeline: ImagePipeline,
        timelineCache: TimelineDiskCache
    ) async throws -> Stored {
        let albumID = album.id
        guard activeAccountID == accountID, downloadingProgress[albumID] == nil else { throw CancellationError() }
        downloadingProgress[albumID] = 0.02
        defer { downloadingProgress[albumID] = nil }

        let previous = pins[albumID]
        let order = album.order ?? .desc
        let filter = TimelineFilter.album(id: albumID, order: order)
        let buckets = try await client.fetchTimeBuckets(filter: filter)
        var payloads: [(timeBucket: String, payload: TimeBucketPayload)] = []
        for bucket in buckets {
            payloads.append((
                bucket.timeBucket,
                try await client.fetchTimeBucket(timeBucket: bucket.timeBucket, filter: filter)
            ))
        }
        await timelineCache.saveBucketList(buckets, accountID: accountID, filter: filter)
        for (timeBucket, payload) in payloads {
            await timelineCache.saveBucketPayload(payload, timeBucket: timeBucket, accountID: accountID, filter: filter)
        }

        let items = payloads.flatMap { entry in (0..<entry.payload.count).compactMap(entry.payload.item(at:)) }
        let ids = Set(items.map(\.id))
        // False after a switch, a sign-out, or when the offline copy was removed during its update.
        func isWanted() -> Bool { activeAccountID == accountID && (previous == nil || pins[albumID] != nil) }

        var stored = Set<String>()
        var interruption: (any Error)?
        for (index, item) in items.enumerated() {
            guard isWanted() else { break }
            do {
                for variant in [ImagePipeline.RequestKey.Variant.thumbnail, .preview] {
                    try await imagePipeline.storeOffline(
                        item.id, variant: variant, accountID: accountID, client: client, version: item.thumbhash
                    )
                }
                stored.insert(item.id)
            } catch {
                // One unreadable item must not stop the album; it is reported below.
                if Self.isInterruption(error) {
                    interruption = error
                    break
                }
            }
            downloadingProgress[albumID] = Double(index + 1) / Double(items.count)
        }

        guard isWanted() else {
            await abandon(ids, accountID: accountID, imagePipeline: imagePipeline)
            throw CancellationError()
        }
        if interruption != nil, let previous { stored.formUnion(previous.assets.intersection(ids)) }
        pins[albumID] = Pin(
            assets: stored,
            order: order,
            albumUpdatedAt: interruption == nil ? album.updatedAt : nil
        )
        persist()
        let unused = ids.union(previous?.assets ?? []).subtracting(stored)
        await removeUnused(unused, accountID: accountID, imagePipeline: imagePipeline)
        if let interruption { throw interruption }
        if stored.count < ids.count { throw OfflineAlbumError.incomplete(missing: ids.count - stored.count) }
        let videos = items.count { $0.isVideo }
        return Stored(photos: items.count - videos, videos: videos)
    }

    private static func isInterruption(_ error: any Error) -> Bool {
        if case ImmichError.networkError(_) = error { return true }
        return error is CancellationError
    }

    public func unpinAlbum(_ albumID: String, imagePipeline: ImagePipeline) async {
        guard let accountID = activeAccountID, let pin = pins.removeValue(forKey: albumID) else { return }
        persist()
        await removeUnused(pin.assets, accountID: accountID, imagePipeline: imagePipeline)
    }

    /// Albums that were deleted or are no longer shared take their stored files with them.
    /// `albumIDs` must be the server's complete list.
    public func removePins(notIn albumIDs: Set<String>, accountID: UUID, imagePipeline: ImagePipeline) async {
        // Checked for every album: the account can change during the await.
        for albumID in pins.keys where !albumIDs.contains(albumID) {
            guard activeAccountID == accountID else { return }
            await unpinAlbum(albumID, imagePipeline: imagePipeline)
        }
    }

    /// Leaves nothing behind that no pinned album refers to. Reads the saved pins: the account may have changed.
    private func abandon(_ assets: Set<String>, accountID: UUID, imagePipeline: ImagePipeline) async {
        let used = savedPins(of: accountID).values.reduce(into: Set<String>()) { $0.formUnion($1.assets) }
        await imagePipeline.removeOffline(assets.subtracting(used), accountID: accountID)
    }

    /// A photo can be in several pinned albums.
    private func removeUnused(_ assets: Set<String>, accountID: UUID, imagePipeline: ImagePipeline) async {
        let stillUsed = pins.values.reduce(into: Set<String>()) { $0.formUnion($1.assets) }
        await imagePipeline.removeOffline(assets.subtracting(stillUsed), accountID: accountID)
    }

    private func persist() {
        guard let activeAccountID, let data = try? JSONEncoder().encode(pins) else { return }
        UserDefaults.standard.set(data, forKey: storageKey(for: activeAccountID))
        UserDefaults.standard.removeObject(forKey: oldStorageKey(for: activeAccountID))
    }

    private func storageKey(for accountID: UUID) -> String {
        "lightwell.offlineAlbums.v3.\(accountID.uuidString)"
    }

    private func oldStorageKey(for accountID: UUID) -> String {
        "lightwell.offlineAlbums.v2.\(accountID.uuidString)"
    }
}
#endif
