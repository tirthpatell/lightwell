import Foundation
import LightwellApple
import LightwellCore
import Observation

/// Manages timeline bucket summaries, on-demand columnar bucket loading,
/// SQLite cold-start cache revalidation, and multi-selection state.
@MainActor
@Observable
final class TimelineModel {
    private(set) var filter: TimelineFilter

    private(set) var buckets: [TimeBucketSummary] = []
    private(set) var payloads: [String: TimeBucketPayload] = [:]
    /// The server has answered once, so an empty list really is empty.
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?
    /// The server closed the Locked Folder; only the PIN opens it again.
    private(set) var hasLostElevation = false

    var isSelecting = false
    /// In the order they were tapped. Copies, because a refresh can drop the month they came from.
    private(set) var selectedItems: [TimelineItem] = []

    /// Incremented whenever buckets or loaded payloads change so the UIKit grid updates cleanly.
    private(set) var revision: Int = 0
    /// Incremented when months on screen may have to be fetched (again), although nothing changed yet.
    private(set) var loadCount: Int = 0

    /// Counts local changes: an answer requested before one of them would bring removed photos back.
    @ObservationIgnored private var changeCount = 0
    /// Counts account and filter switches.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var loadID = 0
    @ObservationIgnored private var lastLoadFailed = false
    @ObservationIgnored private var monthLoads: [String: Task<Void, any Error>] = [:]
    /// Loaded before the last refresh: still shown, but fetched again when scrolled to.
    @ObservationIgnored private var staleMonths: Set<String> = []
    /// Keeps an unreachable server from being asked again for every cell.
    @ObservationIgnored private var pausedMonths: Set<String> = []
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: TimeInterval = 5
    /// Months with photos the server has no thumbnail for yet, such as those just uploaded.
    @ObservationIgnored private var unfinishedMonths: Set<String> = []
    @ObservationIgnored private var unfinishedTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var activeAccountID: UUID?
    @ObservationIgnored private var activeClient: ImmichClient?
    @ObservationIgnored private var diskCache: TimelineDiskCache?

    init(filter: TimelineFilter) {
        self.filter = filter
    }

    func bind(accountID: UUID?, client: ImmichClient?, cache: TimelineDiskCache, filter: TimelineFilter) async {
        if activeAccountID != accountID || self.filter != filter { reset() }
        activeAccountID = accountID
        activeClient = client
        diskCache = cache
        self.filter = filter
        unfinishedTasks.values.forEach { $0.cancel() }
        unfinishedTasks = [:]
        await load()
    }

    private func reset() {
        epoch += 1
        loadID += 1
        buckets = []
        payloads = [:]
        hasLoaded = false
        lastLoadFailed = false
        monthLoads = [:]
        staleMonths = []
        unfinishedMonths = []
        resumeMonths()
        clearSelection()
        revision += 1
    }

    // MARK: - Loading

    /// Returns the error for callers whose user asked for the refresh.
    @discardableResult
    func load() async -> (any Error)? {
        guard let accountID = activeAccountID,
              let client = activeClient,
              let cache = diskCache
        else { return nil }
        loadID += 1
        let id = loadID
        let filter = filter

        errorMessage = nil
        hasLostElevation = false

        // Instant cold-start paint from the SQLite mirror.
        if !hasLoaded, buckets.isEmpty,
           let cachedBuckets = await cache.loadBucketList(accountID: accountID, filter: filter)
        {
            var cachedPayloads: [String: TimeBucketPayload] = [:]
            for summary in cachedBuckets.prefix(3) {
                cachedPayloads[summary.timeBucket] = await cache.loadBucketPayload(
                    timeBucket: summary.timeBucket,
                    accountID: accountID,
                    filter: filter
                )
            }
            // Every await is a chance for the account to change or another load to start.
            guard id == loadID else { return nil }
            if buckets.isEmpty {
                buckets = cachedBuckets
                payloads = cachedPayloads
                revision += 1
            }
        }

        do {
            var freshBuckets: [TimeBucketSummary]
            var fetched: [String: TimeBucketPayload]
            var seenChanges: Int
            repeat {
                seenChanges = changeCount
                freshBuckets = try await client.fetchTimeBuckets(filter: filter)
                // The first months arrive before anything is shown, so a refresh is a single reload.
                fetched = await Self.fetchMonths(freshBuckets.prefix(3).map(\.timeBucket), filter: filter, client: client)
            } while seenChanges != changeCount && id == loadID && !Task.isCancelled
            guard id == loadID, !Task.isCancelled else { return nil }

            // A month whose count changed has photos that are gone or new; its old list would show the wrong ones.
            let counts = Dictionary(freshBuckets.map { ($0.timeBucket, $0.count) }, uniquingKeysWith: { $1 })
            payloads = payloads.filter { counts[$0.key] == $0.value.count || fetched[$0.key] != nil }
            staleMonths = Set(payloads.keys).subtracting(fetched.keys)
            if buckets != freshBuckets {
                buckets = freshBuckets
                revision += 1
            }
            for (month, payload) in fetched { store(payload, for: month) }

            hasLoaded = true
            lastLoadFailed = false
            resumeMonths()
            loadCount += 1

            await cache.saveBucketList(freshBuckets, accountID: accountID, filter: filter)
            await cache.removeBucketPayloads(notIn: Set(counts.keys), accountID: accountID, filter: filter)
            for (month, payload) in fetched {
                await cache.saveBucketPayload(payload, timeBucket: month, accountID: accountID, filter: filter)
            }
            return nil
        } catch {
            guard id == loadID, !Task.isCancelled, !(error is CancellationError) else { return nil }
            lastLoadFailed = true
            staleMonths.formUnion(payloads.keys)
            pausedMonths.formUnion(payloads.keys)
            retryLater()
            noteLostElevation(error)
            if buckets.isEmpty { errorMessage = error.localizedDescription }
            return error
        }
    }

    private static func fetchMonths(
        _ months: [String],
        filter: TimelineFilter,
        client: ImmichClient
    ) async -> [String: TimeBucketPayload] {
        await withTaskGroup(of: (String, TimeBucketPayload?).self) { group in
            for month in months {
                group.addTask { (month, try? await client.fetchTimeBucket(timeBucket: month, filter: filter)) }
            }
            var fetched: [String: TimeBucketPayload] = [:]
            for await (month, payload) in group { fetched[month] = payload }
            return fetched
        }
    }

    /// Loads a month on screen and the one below it.
    func ensureLoaded(_ month: String, next: String?) {
        for key in [month, next].compactMap({ $0 }) {
            if needsLoading(key) {
                if !pausedMonths.contains(key) { loadMonth(key) }
            } else if unfinishedMonths.contains(key) {
                awaitThumbnails(of: key)
            }
        }
    }

    private func needsLoading(_ month: String) -> Bool {
        payloads[month] == nil || staleMonths.contains(month)
    }

    @discardableResult
    private func loadMonth(_ month: String) -> Task<Void, any Error> {
        if let running = monthLoads[month] { return running }
        let epoch = epoch
        let task = Task {
            defer { if epoch == self.epoch { monthLoads[month] = nil } }
            try await fetchMonth(month)
        }
        monthLoads[month] = task
        return task
    }

    private func fetchMonth(_ month: String) async throws {
        guard let accountID = activeAccountID,
              let client = activeClient,
              let cache = diskCache
        else { return }
        let (epoch, filter) = (epoch, filter)

        func expectedCount() -> Int? { buckets.first { $0.timeBucket == month }?.count }

        if payloads[month] == nil,
           let cached = await cache.loadBucketPayload(timeBucket: month, accountID: accountID, filter: filter),
           epoch == self.epoch, payloads[month] == nil, cached.count == expectedCount()
        {
            staleMonths.insert(month)
            store(cached, for: month)
        }

        do {
            var payload: TimeBucketPayload
            var seenChanges: Int
            repeat {
                seenChanges = changeCount
                payload = try await client.fetchTimeBucket(timeBucket: month, filter: filter)
            } while seenChanges != changeCount && epoch == self.epoch
            guard epoch == self.epoch, expectedCount() != nil else { return }
            staleMonths.remove(month)
            store(payload, for: month)
            if lastLoadFailed {
                // The connection is back, but the list of months is still the old one.
                lastLoadFailed = false
                Task { await load() }
            } else {
                retryDelay = 5
            }
            await cache.saveBucketPayload(payload, timeBucket: month, accountID: accountID, filter: filter)
        } catch {
            if epoch == self.epoch {
                noteLostElevation(error)
                pausedMonths.insert(month)
                retryLater()
            }
            throw error
        }
    }

    private func store(_ payload: TimeBucketPayload, for month: String) {
        if payload.thumbhash.contains(where: { $0 == nil }) {
            unfinishedMonths.insert(month)
        } else {
            unfinishedMonths.remove(month)
        }
        guard payloads[month] != payload else { return }
        if !selectedItems.isEmpty, let old = payloads[month] {
            let gone = Set(old.id).subtracting(payload.id)
            selectedItems.removeAll { gone.contains($0.id) }
        }
        payloads[month] = payload
        revision += 1
    }

    /// Lets the months on screen try again, at growing intervals while the server stays away.
    private func retryLater() {
        guard retryTask == nil else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        retryTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            retryTask = nil
            pausedMonths = []
            loadCount += 1
        }
    }

    private func resumeMonths() {
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 5
        pausedMonths = []
    }

    /// The server makes thumbnails some time after an upload; until then the photo is a grey square.
    private func awaitThumbnails(of month: String) {
        guard unfinishedTasks[month] == nil else { return }
        unfinishedTasks[month] = Task {
            for delay in [5, 15, 45] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, unfinishedMonths.contains(month) else { return }
                staleMonths.insert(month)
                _ = try? await loadMonth(month).value
            }
        }
    }

    private func noteLostElevation(_ error: any Error) {
        if filter == .locked, Self.isLostElevation(error) { hasLostElevation = true }
    }

    static func isLostElevation(_ error: any Error) -> Bool {
        guard case .rejected(let message) = error as? ImmichError else { return false }
        return message.localizedCaseInsensitiveContains("elevated")
    }

    // MARK: - Items

    func item(in timeBucket: String, at index: Int) -> TimelineItem? {
        payloads[timeBucket]?.item(at: index)
    }

    var loadedIDs: [String] { payloads.values.flatMap(\.id) }

    private func loadedItems(of month: String) -> [TimelineItem] {
        guard let payload = payloads[month] else { return [] }
        return (0..<payload.count).compactMap(payload.item(at:))
    }

    /// Which month each photo in the viewer came from. The grid may have dropped it since.
    @MainActor
    private final class ViewerMonths {
        var months: [String: String] = [:]
    }

    /// The unbroken run of loaded months around the tapped photo; the viewer asks for the next ones when it gets there.
    func viewerContext(
        startingAt timeBucket: String,
        item index: Int,
        isCurrentAccount: @escaping @MainActor () -> Bool
    ) -> ViewerPresentation? {
        guard let target = item(in: timeBucket, at: index),
              var first = buckets.firstIndex(where: { $0.timeBucket == timeBucket })
        else { return nil }
        var last = first
        while first > 0, payloads[buckets[first - 1].timeBucket] != nil { first -= 1 }
        while last + 1 < buckets.count, payloads[buckets[last + 1].timeBucket] != nil { last += 1 }

        var items: [TimelineItem] = []
        let shown = ViewerMonths()
        for bucket in buckets[first...last] {
            for item in loadedItems(of: bucket.timeBucket) {
                items.append(item)
                shown.months[item.id] = bucket.timeBucket
            }
        }
        guard let position = items.firstIndex(where: { $0.id == target.id }) else { return nil }
        return ViewerPresentation(items: items, initialIndex: position) { edge, id in
            guard isCurrentAccount(), let month = shown.months[id] else { return [] }
            let more = try await self.photos(beyond: month, towards: edge, shown: shown)
            return isCurrentAccount() ? more : []
        }
    }

    private func photos(
        beyond month: String,
        towards edge: ViewerPresentation.Edge,
        shown: ViewerMonths
    ) async throws -> [TimelineItem] {
        let epoch = epoch
        var month = month
        while let next = neighbor(of: month, towards: edge) {
            if needsLoading(next) {
                do {
                    try await loadMonth(next).value
                } catch {
                    if payloads[next] == nil { throw error }
                }
            }
            guard epoch == self.epoch else { return [] }
            // A photo whose date changed meanwhile must not appear twice.
            let items = loadedItems(of: next).filter { (shown.months[$0.id] ?? next) == next }
            if !items.isEmpty {
                for item in items { shown.months[item.id] = next }
                return items
            }
            month = next
        }
        return []
    }

    /// By date, not by position: the month itself may be gone from the list.
    private func neighbor(of month: String, towards edge: ViewerPresentation.Edge) -> String? {
        var isOldestFirst = false
        if case .album(_, .asc) = filter { isOldestFirst = true }
        let isAfter: (TimeBucketSummary) -> Bool = { isOldestFirst ? $0.timeBucket > month : $0.timeBucket < month }
        let isBefore: (TimeBucketSummary) -> Bool = { isOldestFirst ? $0.timeBucket < month : $0.timeBucket > month }
        return switch edge {
        case .end: buckets.first(where: isAfter)?.timeBucket
        case .start: buckets.last(where: isBefore)?.timeBucket
        }
    }

    // MARK: - Selection

    var selectedIDs: Set<String> { Set(selectedItems.map(\.id)) }

    func toggleSelection(of item: TimelineItem) {
        if let index = selectedItems.firstIndex(where: { $0.id == item.id }) {
            selectedItems.remove(at: index)
        } else {
            selectedItems.append(item)
        }
    }

    func clearSelection() {
        selectedItems = []
        isSelecting = false
    }

    // MARK: - Changes

    /// Shows the new state at once and takes back only what it changed if the server refuses.
    func setFavorite(_ isFavorite: Bool, for ids: [String], client: ImmichClient) async throws {
        let wanted = Set(ids)
        var previous: [String: Bool] = [:]
        for payload in payloads.values {
            for (id, state) in zip(payload.id, payload.isFavorite) where wanted.contains(id) { previous[id] = state }
        }
        showFavorites(previous.mapValues { _ in isFavorite })
        do {
            try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, isFavorite: isFavorite))
        } catch {
            showFavorites(previous)
            throw error
        }
    }

    /// Shows a change made here or on another screen; the refresh that follows confirms it.
    func apply(_ change: LibraryChange) {
        changeCount += 1
        if !stillBelongs(after: change.kind) {
            remove(change.assetIDs)
        } else if case .favorite(let isFavorite) = change.kind {
            save(showFavorites(Dictionary(change.assetIDs.map { ($0, isFavorite) }, uniquingKeysWith: { $1 })))
        }
    }

    private func stillBelongs(after kind: LibraryChange.Kind) -> Bool {
        switch kind {
        case .favorite(let isFavorite): return isFavorite || filter != .favorites
        case .edited: return true
        case .trashed: return filter == .trash
        case .deleted: return false
        case .restored: return filter != .trash
        case .visibility(let visibility):
            switch filter {
            case .timeline, .timelineWithPartners, .person: return visibility == .timeline
            case .archive: return visibility == .archive
            case .locked: return visibility == .locked
            case .album, .favorites, .tag, .trash: return visibility != .locked
            }
        }
    }

    @discardableResult
    private func showFavorites(_ states: [String: Bool]) -> [String] {
        var changed: [String] = []
        for (month, payload) in payloads where payload.id.contains(where: { states[$0] != nil }) {
            payloads[month] = payload.updatingFavorites(states)
            changed.append(month)
        }
        if !changed.isEmpty { revision += 1 }
        return changed
    }

    func remove(_ ids: Set<String>) {
        changeCount += 1
        selectedItems.removeAll { ids.contains($0.id) }
        var counts: [String: Int] = [:]
        for (month, payload) in payloads {
            let remaining = payload.removing(ids)
            guard remaining.count != payload.count else { continue }
            payloads[month] = remaining.count > 0 ? remaining : nil
            counts[month] = remaining.count
        }
        guard !counts.isEmpty else { return }
        buckets = buckets.compactMap { bucket in
            guard let count = counts[bucket.timeBucket] else { return bucket }
            return count > 0 ? TimeBucketSummary(timeBucket: bucket.timeBucket, count: count) : nil
        }
        revision += 1
        save(Array(counts.keys))
    }

    /// Keeps the disk mirror in step, or the next start without a connection shows the old state.
    private func save(_ months: [String]) {
        guard !months.isEmpty, let accountID = activeAccountID, let cache = diskCache else { return }
        let changed = months.compactMap { month in payloads[month].map { (month, $0) } }
        let (buckets, filter) = (buckets, filter)
        Task {
            await cache.saveBucketList(buckets, accountID: accountID, filter: filter)
            await cache.removeBucketPayloads(notIn: Set(buckets.map(\.timeBucket)), accountID: accountID, filter: filter)
            for (month, payload) in changed {
                await cache.saveBucketPayload(payload, timeBucket: month, accountID: accountID, filter: filter)
            }
        }
    }
}
