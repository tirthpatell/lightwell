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

    @ObservationIgnored private var inFlightBuckets: Set<String> = []
    /// Loaded before the last refresh: still shown, but fetched again when scrolled to.
    @ObservationIgnored private var staleBuckets: Set<String> = []
    /// Keeps an unreachable server from being asked again for every cell.
    @ObservationIgnored private var retryAfter: [String: Date] = [:]
    @ObservationIgnored private var activeAccountID: UUID?
    @ObservationIgnored private var activeClient: ImmichClient?
    @ObservationIgnored private var diskCache: TimelineDiskCache?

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
            staleBuckets = []
            retryAfter = [:]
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
            var cachedPayloads: [String: TimeBucketPayload] = [:]
            for summary in cachedBuckets.prefix(3) {
                cachedPayloads[summary.timeBucket] = await cache.loadBucketPayload(
                    timeBucket: summary.timeBucket,
                    accountID: accountID,
                    filter: filter
                )
            }
            // Every await is a chance for the account to change or another load to finish first.
            guard activeAccountID == accountID else { return }
            if buckets.isEmpty {
                buckets = cachedBuckets
                payloads = cachedPayloads
                layoutIndex = TimelineLayoutIndex(buckets: cachedBuckets)
                revision += 1
            }
        }

        guard forceNetwork else { return }

        if buckets.isEmpty {
            isLoadingInitial = true
        }
        defer { isLoadingInitial = false }

        do {
            let freshBuckets = try await client.fetchTimeBuckets(filter: filter)

            // Fetch first 3 bucket payloads concurrently BEFORE mutating UI state so
            // pull-to-refresh applies all changes in one atomic reload (or zero if unchanged).
            let topBucketKeys = freshBuckets.prefix(3).map(\.timeBucket)
            var fetchedPayloads: [String: TimeBucketPayload] = [:]
            await withTaskGroup(of: (String, TimeBucketPayload?).self) { group in
                for key in topBucketKeys {
                    group.addTask { [filter] in
                        let payload = try? await client.fetchTimeBucket(timeBucket: key, filter: filter)
                        return (key, payload)
                    }
                }
                for await (key, payload) in group {
                    if let payload {
                        fetchedPayloads[key] = payload
                    }
                }
            }

            guard activeAccountID == accountID, !Task.isCancelled else { return }

            // A month whose count changed has photos that are gone or new; its old list would show the wrong ones.
            let counts = Dictionary(freshBuckets.map { ($0.timeBucket, $0.count) }, uniquingKeysWith: { $1 })
            payloads = payloads.filter { counts[$0.key] == $0.value.count }
            staleBuckets = Set(payloads.keys).subtracting(fetchedPayloads.keys)
            retryAfter = [:]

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
            }
            if didChange {
                revision += 1
            }

            await cache.saveBucketList(freshBuckets, accountID: accountID, filter: filter)
            await cache.removeBucketPayloads(notIn: Set(counts.keys), accountID: accountID, filter: filter)
            for (key, payload) in fetchedPayloads {
                await cache.saveBucketPayload(payload, timeBucket: key, accountID: accountID, filter: filter)
            }
        } catch {
            if buckets.isEmpty, activeAccountID == accountID, !(error is CancellationError) {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Loads a month and the one below it.
    func ensureLoaded(_ timeBucket: String, next: String?) {
        for key in [timeBucket, next].compactMap({ $0 }) where needsLoading(key) {
            Task { await loadBucket(key) }
        }
    }

    private func needsLoading(_ key: String) -> Bool {
        guard payloads[key] == nil || staleBuckets.contains(key), !inFlightBuckets.contains(key) else { return false }
        return retryAfter[key].map { $0 < Date() } ?? true
    }

    private func loadBucket(_ timeBucket: String) async {
        guard let accountID = activeAccountID,
              let client = activeClient,
              let cache = diskCache,
              needsLoading(timeBucket)
        else { return }
        inFlightBuckets.insert(timeBucket)
        defer { if activeAccountID == accountID { inFlightBuckets.remove(timeBucket) } }

        func expectedCount() -> Int? { buckets.first { $0.timeBucket == timeBucket }?.count }

        if payloads[timeBucket] == nil,
           let cached = await cache.loadBucketPayload(timeBucket: timeBucket, accountID: accountID, filter: filter),
           activeAccountID == accountID, payloads[timeBucket] == nil, cached.count == expectedCount()
        {
            payloads[timeBucket] = cached
            revision += 1
        }

        do {
            let payload = try await client.fetchTimeBucket(timeBucket: timeBucket, filter: filter)
            guard activeAccountID == accountID, expectedCount() != nil else { return }
            staleBuckets.remove(timeBucket)
            if payloads[timeBucket] != payload {
                payloads[timeBucket] = payload
                revision += 1
            }
            await cache.saveBucketPayload(payload, timeBucket: timeBucket, accountID: accountID, filter: filter)
        } catch {
            // Keep showing what is cached.
            if activeAccountID == accountID { retryAfter[timeBucket] = Date().addingTimeInterval(5) }
        }
    }

    func item(in timeBucket: String, at index: Int) -> TimelineItem? {
        payloads[timeBucket]?.item(at: index)
    }

    /// Flattens currently loaded buckets around the tapped item so horizontal paging in the viewer is instant.
    func viewerContext(startingAt timeBucket: String, item index: Int) -> ViewerPresentation? {
        guard let target = item(in: timeBucket, at: index) else { return nil }
        var flattened: [TimelineItem] = []
        var targetFlatIndex = 0
        for bucket in buckets {
            guard let payload = payloads[bucket.timeBucket] else { continue }
            if bucket.timeBucket == timeBucket { targetFlatIndex = flattened.count + index }
            flattened.append(contentsOf: (0..<payload.count).compactMap(payload.item(at:)))
        }
        guard flattened.indices.contains(targetFlatIndex), flattened[targetFlatIndex].id == target.id else { return nil }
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
        applyFavorite(isFavorite, ids: ids)
        do {
            try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, isFavorite: isFavorite))
        } catch {
            applyFavorite(!isFavorite, ids: ids)
            throw error
        }
        if filter == .favorites, !isFavorite { removeLocally(ids) }
    }

    private func applyFavorite(_ isFavorite: Bool, ids: [String]) {
        let idSet = Set(ids)
        payloads = payloads.mapValues { $0.updatingFavorite(isFavorite, for: idSet) }
        revision += 1
    }

    /// Takes items out of the grid right away; the refresh that follows confirms it.
    private func removeLocally(_ ids: [String]) {
        let idSet = Set(ids)
        var counts: [String: Int] = [:]
        for (key, payload) in payloads {
            let remaining = payload.removing(idSet)
            guard remaining.count != payload.count else { continue }
            payloads[key] = remaining.count > 0 ? remaining : nil
            counts[key] = remaining.count
        }
        guard !counts.isEmpty else { return }
        buckets = buckets.compactMap { bucket in
            guard let count = counts[bucket.timeBucket] else { return bucket }
            return count > 0 ? TimeBucketSummary(timeBucket: bucket.timeBucket, count: count) : nil
        }
        layoutIndex = TimelineLayoutIndex(buckets: buckets)
        revision += 1
    }

    func setVisibility(_ visibility: AssetVisibility, for ids: [String]) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, visibility: visibility))
        if [.timeline, .timelineWithPartners, .archive].contains(filter) { removeLocally(ids) }
        await load()
    }

    func deleteAssets(ids: [String], force: Bool = false) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        try await client.deleteAssets(ids: ids, force: force)
        removeLocally(ids)
        await load()
    }

    func restoreAssets(ids: [String]) async throws {
        guard let client = activeClient, !ids.isEmpty else { return }
        _ = try await client.restoreAssets(ids: ids)
        removeLocally(ids)
        await load(forceNetwork: true)
    }
}
