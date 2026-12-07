import Foundation
import LightwellApple
import LightwellCore
import Observation

/// Manages timeline bucket summaries, on-demand columnar bucket loading,
/// SQLite cold-start cache revalidation, and multi-selection state.
@MainActor
@Observable
final class TimelineModel {
    let filter: TimelineFilter

    private(set) var buckets: [TimeBucketSummary] = []
    private(set) var payloads: [String: TimeBucketPayload] = [:]
    private(set) var layoutIndex: TimelineLayoutIndex = TimelineLayoutIndex(buckets: [])
    private(set) var isLoadingInitial = false
    private(set) var errorMessage: String?

    var isSelecting = false
    var selectedIDs: Set<String> = []

    /// Incremented whenever buckets or loaded payloads change so the UIKit grid updates cleanly.
    private(set) var revision: Int = 0

    private var inFlightBuckets: Set<String> = []
    private var activeAccountID: UUID?
    private var activeClient: ImmichClient?
    private var diskCache: TimelineDiskCache?

    init(filter: TimelineFilter) {
        self.filter = filter
    }

    var totalAssetCount: Int {
        layoutIndex.totalAssets
    }

    func bind(accountID: UUID?, client: ImmichClient?, cache: TimelineDiskCache) async {
        let switchedAccount = activeAccountID != accountID
        activeAccountID = accountID
        activeClient = client
        diskCache = cache

        if switchedAccount {
            buckets = []
            payloads = [:]
            layoutIndex = TimelineLayoutIndex(buckets: [])
            inFlightBuckets = []
            selectedIDs = []
            isSelecting = false
            revision += 1
        }
        await load(forceNetwork: true)
    }

    func load(forceNetwork: Bool = true) async {
        guard let accountID = activeAccountID,
              let client = activeClient,
              let cache = diskCache
        else { return }

        errorMessage = nil

        // 1. Instant cold-start paint from SQLite mirror
        if buckets.isEmpty, let cachedBuckets = await cache.loadBucketList(accountID: accountID, filter: filter) {
            buckets = cachedBuckets
            layoutIndex = TimelineLayoutIndex(buckets: cachedBuckets)
            for summary in cachedBuckets.prefix(3) {
                if let cachedPayload = await cache.loadBucketPayload(
                    timeBucket: summary.timeBucket,
                    accountID: accountID,
                    filter: filter
                ) {
                    payloads[summary.timeBucket] = cachedPayload
                }
            }
            revision += 1
        }

        guard forceNetwork else { return }

        if buckets.isEmpty {
            isLoadingInitial = true
        }
        defer { isLoadingInitial = false }

        do {
            let freshBuckets = try await client.fetchTimeBuckets(filter: filter)
            await cache.saveBucketList(freshBuckets, accountID: accountID, filter: filter)

            // Fetch first 3 bucket payloads concurrently BEFORE mutating UI state so
            // pull-to-refresh applies all changes in one atomic reload (or zero if unchanged).
            let topBucketKeys = freshBuckets.prefix(3).map(\.timeBucket)
            var fetchedPayloads: [String: TimeBucketPayload] = [:]
            await withTaskGroup(of: (String, TimeBucketPayload?).self) { group in
                for key in topBucketKeys {
                    group.addTask {
                        let payload = try? await client.fetchTimeBucket(timeBucket: key, filter: self.filter)
                        return (key, payload)
                    }
                }
                for await (key, payload) in group {
                    if let payload {
                        fetchedPayloads[key] = payload
                    }
                }
            }

            var didChange = (buckets != freshBuckets)
            if didChange {
                buckets = freshBuckets
                layoutIndex = TimelineLayoutIndex(buckets: freshBuckets)
            }
            for (key, payload) in fetchedPayloads {
                if payloads[key] != payload {
                    payloads[key] = payload
                    didChange = true
                }
                await cache.saveBucketPayload(payload, timeBucket: key, accountID: accountID, filter: filter)
            }
            if didChange {
                revision += 1
            }
        } catch {
            if buckets.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
    }

    func ensureBucketLoaded(at section: Int) {
        guard section >= 0 && section < buckets.count else { return }
        let bucketKey = buckets[section].timeBucket
        if payloads[bucketKey] == nil {
            Task { await loadBucket(bucketKey, forceRefresh: false) }
        }
        // Prefetch immediate neighbor section
        if section + 1 < buckets.count {
            let nextKey = buckets[section + 1].timeBucket
            if payloads[nextKey] == nil {
                Task { await loadBucket(nextKey, forceRefresh: false) }
            }
        }
    }

    func loadBucket(_ timeBucket: String, forceRefresh: Bool = false) async {
        guard let accountID = activeAccountID,
              let client = activeClient,
              let cache = diskCache
        else { return }

        if !forceRefresh, payloads[timeBucket] != nil { return }
        if inFlightBuckets.contains(timeBucket) { return }
        inFlightBuckets.insert(timeBucket)
        defer { inFlightBuckets.remove(timeBucket) }

        if !forceRefresh,
           let cached = await cache.loadBucketPayload(timeBucket: timeBucket, accountID: accountID, filter: filter),
           payloads[timeBucket] != cached
        {
            payloads[timeBucket] = cached
            revision += 1
        }

        do {
            let payload = try await client.fetchTimeBucket(timeBucket: timeBucket, filter: filter)
            if payloads[timeBucket] != payload {
                payloads[timeBucket] = payload
                revision += 1
            }
            await cache.saveBucketPayload(payload, timeBucket: timeBucket, accountID: accountID, filter: filter)
        } catch {
            // Retain cached payload if network revalidation fails
        }
    }

    func item(at section: Int, item: Int) -> TimelineItem? {
        guard section >= 0 && section < buckets.count else { return nil }
        let key = buckets[section].timeBucket
        return payloads[key]?.item(at: item)
    }

    /// Flattens currently loaded buckets around the tapped item so horizontal paging in the viewer is instant.
    func viewerContext(startingAt section: Int, item index: Int) -> ViewerPresentation? {
        guard let target = item(at: section, item: index) else { return nil }
        var flattened: [TimelineItem] = []
        var targetFlatIndex = 0
        for s in 0..<buckets.count {
            let key = buckets[s].timeBucket
            guard let payload = payloads[key] else { continue }
            for i in 0..<payload.count {
                if let entry = payload.item(at: i) {
                    if entry.id == target.id {
                        targetFlatIndex = flattened.count
                    }
                    flattened.append(entry)
                }
            }
        }
        guard !flattened.isEmpty else { return nil }
        return ViewerPresentation(items: flattened, initialIndex: targetFlatIndex)
    }

    func toggleSelection(for assetID: String) {
        if selectedIDs.contains(assetID) {
            selectedIDs.remove(assetID)
        } else {
            selectedIDs.insert(assetID)
        }
    }

    func clearSelection() {
        selectedIDs.removeAll()
        isSelecting = false
    }

    func setFavorite(_ isFavorite: Bool, for ids: [String]) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        let idSet = Set(ids)
        for (key, payload) in payloads {
            payloads[key] = payload.updatingFavorite(isFavorite, for: idSet)
        }
        revision += 1
        try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, isFavorite: isFavorite))
    }

    func setVisibility(_ visibility: AssetVisibility, for ids: [String]) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, visibility: visibility))
        await load(forceNetwork: true)
    }

    func deleteAssets(ids: [String], force: Bool = false) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        try await client.deleteAssets(ids: ids, force: force)
        await load(forceNetwork: true)
    }

    func restoreAssets(ids: [String]) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        _ = try await client.restoreAssets(ids: ids)
        await load(forceNetwork: true)
    }
}
