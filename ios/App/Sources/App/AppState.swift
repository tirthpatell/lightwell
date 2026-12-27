import BackgroundTasks
import Foundation
import LightwellApple
import LightwellCore
import Observation
import SwiftUI
import UIKit

/// Active full-screen viewer presentation context.
struct ViewerPresentation: Identifiable, Hashable {
    let id = UUID()
    let items: [TimelineItem]
    let initialIndex: Int
    /// Fetches the photos next to the given first or last one; empty at the end of the library. Nil for short lists.
    var loadMore: (@MainActor (Edge, _ next: String) async throws -> [TimelineItem])?

    enum Edge { case start, end }

    static func == (lhs: ViewerPresentation, rhs: ViewerPresentation) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum SheetAfterAccount {
    case backup, upload, addServer
}

/// What happened to some photos, for every screen that keeps its own list of them.
struct LibraryChange: Equatable {
    enum Kind: Equatable {
        case trashed, deleted, restored, edited
        case visibility(AssetVisibility)
        case favorite(Bool)
    }

    let id = UUID()
    let kind: Kind
    let assetIDs: Set<String>

    /// The photos no longer belong in search results, memories, the map and the like.
    var removesFromLibrary: Bool {
        switch kind {
        case .trashed, .deleted, .visibility(.archive), .visibility(.locked): true
        default: false
        }
    }
}

/// Lists fetched by the full refresh. "Empty" may only be claimed for a loaded one.
enum LibraryList: Hashable {
    case albums, memories, people, map, tags, duplicates, sharedLinks, partners
}

enum LoadState {
    case loading, loaded, failed
}

struct ToastBanner: Equatable {
    let message: String
    let systemImage: String?
}

/// Root observable application state shared across iPhone and iPad scenes.
@MainActor
@Observable
final class AppState {
    let accountStore: AccountStore
    let imagePipeline: ImagePipeline
    let timelineCache: TimelineDiskCache
    let uploadService: PhotoUploadService
    let backupService: PhotoLibraryBackupService
    let biometricLock: BiometricLockService
    let widgetStore: WidgetSnapshotStore
    let offlineAlbums: OfflineAlbumStore

    // Server & library metadata for the active account
    var serverAbout: ServerAbout?
    var serverFeatures: ServerFeatures = ServerFeatures()
    private(set) var hasLoadedFeatures = false
    var serverStorage: ServerStorage?
    /// The signed-in user, with their quota.
    private(set) var profile: UserProfile?
    var statistics: AssetStatistics?
    /// Without archived ones, like the Videos screen.
    var videosCount: Int = 0
    var favoritesCount: Int = 0
    var archiveCount: Int = 0
    var trashCount: Int = 0
    var albums: [Album] = []
    var memories: [Memory] = []
    var people: [Person] = []
    var mapMarkers: [LightwellCore.MapMarker] = []
    var tags: [Tag] = []
    var duplicates: [DuplicateGroup] = []
    var sharedLinks: [SharedLink] = []
    /// People whose photos the user can see.
    var partners: [Partner] = []
    private var loadStates: [LibraryList: LoadState] = [:]
    private(set) var lastChange: LibraryChange?
    /// The server session is elevated: it would hand out locked photos.
    private(set) var isLockedFolderUnlocked = false

    var showPartnerPhotos: Bool {
        didSet {
            guard showPartnerPhotos != oldValue else { return }
            if let accountID = activeAccount?.id {
                UserDefaults.standard.set(showPartnerPhotos, forKey: Self.partnerKey(for: accountID))
            }
            timelineReloadToken = UUID()
        }
    }

    // Global presentation & feedback
    var activeViewer: ViewerPresentation?
    var isAccountSheetPresented = false
    /// Opened once the account sheet has closed: a sheet presented while another one closes is dropped.
    @ObservationIgnored var sheetAfterAccount: SheetAfterAccount?
    var isAddServerSheetPresented = false
    var isUploadSheetPresented = false
    var isBackupSheetPresented = false
    var toast: ToastBanner?
    var timelineReloadToken = UUID()
    /// The server no longer accepts the saved sign-in.
    var isSessionExpired = false
    /// The sign-in sheet renews the active account instead of adding a server.
    var needsNewSession = false

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var publicBaseURL: URL?
    @ObservationIgnored private var runningRefresh: Task<Void, Never>?
    @ObservationIgnored private var queuedRefresh: Task<Void, Never>?
    @ObservationIgnored private var queuedRefreshIsFull = false
    @ObservationIgnored private var libraryChangeTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTimeID = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private var lockCount = 0
    @ObservationIgnored private var isUnlocking = false
    @ObservationIgnored private var lockTimeID = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var lastFullRefresh: Date?
    @ObservationIgnored private var enteredBackgroundAt: Date?
    @ObservationIgnored private var isMapStale = false
    /// Photos arrived while the app was in the background.
    @ObservationIgnored private var hasUnseenUploads = false

    /// Set by the share extension after an upload.
    static let sharedUploadFlag = "lightwell.sharedUpload.v1"

    init(
        accountStore: AccountStore = AccountStore(),
        imagePipeline: ImagePipeline = ImagePipeline(),
        timelineCache: TimelineDiskCache = TimelineDiskCache(),
        uploadService: PhotoUploadService = PhotoUploadService(),
        backupService: PhotoLibraryBackupService = PhotoLibraryBackupService(),
        biometricLock: BiometricLockService = BiometricLockService(),
        widgetStore: WidgetSnapshotStore = WidgetSnapshotStore(),
        offlineAlbums: OfflineAlbumStore = OfflineAlbumStore()
    ) {
        self.accountStore = accountStore
        self.imagePipeline = imagePipeline
        self.timelineCache = timelineCache
        self.uploadService = uploadService
        self.backupService = backupService
        self.biometricLock = biometricLock
        self.widgetStore = widgetStore
        self.offlineAlbums = offlineAlbums
        self.showPartnerPhotos = Self.savedPartnerSetting(for: accountStore.activeAccount?.id)
        self.backupService.bind(accountID: accountStore.activeAccount?.id)
        self.offlineAlbums.bind(accountID: accountStore.activeAccount?.id)
        self.albums = accountStore.activeAccount.map { AlbumListStore.load(for: $0.id) } ?? []

        UploadBodyWriter.removeLeftovers()
        MediaPlaybackFactory.removeExports()
        // Up to 1.1, all accounts shared one search history.
        UserDefaults.standard.removeObject(forKey: "lightwell.recentSearches.v1")
        try? FileManager.default.removeItem(at: PickedFile.folder)
        Task.detached(priority: .background) { await imagePipeline.trimDiskCache() }
    }

    var activeAccount: ServerAccount? {
        accountStore.activeAccount
    }

    var activeClient: ImmichClient? {
        accountStore.activeClient()
    }

    private static func partnerKey(for accountID: UUID) -> String {
        "lightwell.showPartnerPhotos.v2.\(accountID.uuidString)"
    }

    /// Up to 1.1 all accounts shared one setting.
    private static func savedPartnerSetting(for accountID: UUID?) -> Bool {
        guard let accountID else { return false }
        return UserDefaults.standard.object(forKey: partnerKey(for: accountID)) as? Bool
            ?? UserDefaults.standard.bool(forKey: "lightwell.showPartnerPhotos.v1")
    }

    /// Unknown owners count as the user: the lists without one hold only own photos.
    func isOwn(_ ownerID: String?) -> Bool {
        ownerID == nil || ownerID == activeAccount?.userID
    }

    /// Searches also return photos of partners; they follow the "Show Partner Photos" setting.
    func isShown(_ asset: Asset) -> Bool {
        isOwn(asset.ownerId) || showPartnerPhotos
    }

    func role(in album: Album) -> AlbumUserRole {
        album.role(of: activeAccount?.userID) ?? .viewer
    }

    /// With the server's trash turned off, everything "moved to trash" is erased within a day.
    var isTrashEnabled: Bool { serverFeatures.trash }

    /// Assumed to work until the server has said otherwise.
    var supportsSmartSearch: Bool { !hasLoadedFeatures || serverFeatures.smartSearch }

    func loadState(of list: LibraryList) -> LoadState { loadStates[list] ?? .loading }

    var mainTimelineFilter: TimelineFilter {
        showPartnerPhotos ? .timelineWithPartners : .timeline
    }

    var activeBackupProgress: Double? {
        if backupService.isBackingUp {
            return max(0.08, backupService.progress)
        }
        if uploadService.isUploading {
            return max(0.12, uploadService.progress)
        }
        return nil
    }

    func accountSheetClosed() {
        switch sheetAfterAccount {
        case .backup: isBackupSheetPresented = true
        case .upload: isUploadSheetPresented = true
        case .addServer: isAddServerSheetPresented = true
        case nil: break
        }
        sheetAfterAccount = nil
    }

    func showToast(_ message: String, icon: String? = "checkmark.circle.fill") {
        toastTask?.cancel()
        toast = ToastBanner(message: message, systemImage: icon)
        toastTask = Task {
            try? await Task.sleep(for: .seconds(max(2.4, Double(message.count) * 0.06)))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    func showError(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
    }

    /// A link other people can open: the server's public address, never the local one in use at home.
    func publicShareURL(for link: SharedLink) -> URL? {
        guard let base = publicBaseURL ?? activeAccount?.serverURL else { return nil }
        return ImmichClient.publicShareURL(for: link, publicBaseURL: base)
    }

    /// Everything the Collections, Search and Account screens show.
    func refreshActiveAccountMetadata() async {
        await enqueueRefresh(full: true)
    }

    /// Albums, counts and storage only. The full refresh also fetches every map marker and duplicate group.
    func refreshCounts() async {
        await enqueueRefresh(full: false)
    }

    /// At most one refresh runs and one waits; later callers share the waiting one, which still sees their changes.
    private func enqueueRefresh(full: Bool) async {
        queuedRefreshIsFull = queuedRefreshIsFull || full
        if let queuedRefresh {
            await queuedRefresh.value
            return
        }
        let current = runningRefresh
        let task = Task {
            await current?.value
            runningRefresh = queuedRefresh
            queuedRefresh = nil
            let isFull = queuedRefreshIsFull
            queuedRefreshIsFull = false
            await performRefresh(full: isFull)
        }
        queuedRefresh = task
        await task.value
    }

    private func performRefresh(full: Bool) async {
        backupService.bind(accountID: activeAccount?.id)
        offlineAlbums.bind(accountID: activeAccount?.id)
        await accountStore.resolveActiveEndpoint()
        guard let accountID = activeAccount?.id, let client = activeClient else {
            resetTransientMetadata()
            return
        }

        sendPendingLock()
        await refreshCounts(accountID: accountID, client: client)
        guard full, activeAccount?.id == accountID else { return }
        lastFullRefresh = Date()
        isMapStale = false

        do {
            let about = try await client.fetchServerAbout()
            guard activeAccount?.id == accountID else { return }
            serverAbout = about
            isSessionExpired = false
            if var account = activeAccount, account.serverVersion != about.version {
                account.serverVersion = about.version
                accountStore.updateAccount(account)
            }
        } catch {
            guard activeAccount?.id == accountID else { return }
            if error as? ImmichError == .unauthorized { isSessionExpired = true }
        }

        async let features: Void = load(accountID, nil, client.fetchServerFeatures) {
            self.serverFeatures = $0
            self.hasLoadedFeatures = true
        }
        async let config: Void = load(accountID, nil, client.fetchServerConfig) {
            self.publicBaseURL = try? ServerURLNormalizer.normalize($0.externalDomain)
        }
        async let user: Void = load(accountID, nil, client.fetchCurrentUser) { self.updateProfile($0) }
        async let memories: Void = load(accountID, .memories, { try await client.fetchMemories() }) {
            self.memories = $0.filter { !$0.assets.isEmpty }
        }
        async let people: Void = load(accountID, .people, client.fetchAllPeople) { self.people = $0 }
        async let markers: Void = load(accountID, .map, { try await client.fetchMapMarkers() }) { self.mapMarkers = $0 }
        async let tags: Void = load(accountID, .tags, client.fetchTags) {
            self.tags = $0.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        }
        async let duplicates: Void = load(accountID, .duplicates, client.fetchDuplicates) { self.duplicates = $0 }
        async let links: Void = load(accountID, .sharedLinks, client.fetchSharedLinks) { self.sharedLinks = $0 }
        async let partners: Void = load(accountID, .partners, { try await client.fetchPartners(direction: .sharedWith) }) {
            self.partners = $0
        }
        _ = await (features, config, user, memories, people, markers, tags, duplicates, links, partners)

        guard activeAccount?.id == accountID else { return }
        refillWidget()
    }

    /// Stores the answer unless the account was switched meanwhile, and records whether the list can be trusted.
    private func load<T: Sendable>(
        _ accountID: UUID,
        _ list: LibraryList?,
        _ fetch: @Sendable () async throws -> T,
        store: @MainActor (T) -> Void
    ) async {
        do {
            let value = try await fetch()
            guard activeAccount?.id == accountID else { return }
            store(value)
            if let list { loadStates[list] = .loaded }
        } catch {
            guard activeAccount?.id == accountID, let list, loadStates[list] != .loaded else { return }
            loadStates[list] = .failed
        }
    }

    private func updateProfile(_ user: UserProfile) {
        profile = user
        guard var account = activeAccount, account.displayName != user.name || account.email != user.email else { return }
        if !user.name.isEmpty { account.displayName = user.name }
        account.email = user.email
        accountStore.updateAccount(account)
    }

    /// The map keeps thousands of markers, so they are fetched again only when it is opened.
    func refreshMapMarkersIfNeeded() async {
        guard isMapStale || loadState(of: .map) != .loaded, let accountID = activeAccount?.id, let client = activeClient
        else { return }
        isMapStale = false
        var isAnswered = false
        await load(accountID, .map, { try await client.fetchMapMarkers() }) {
            self.mapMarkers = $0
            isAnswered = true
        }
        if !isAnswered { isMapStale = true }
    }

    private func refillWidget() {
        guard let client = activeClient, let userID = activeAccount?.userID else { return }
        Task.detached(priority: .utility) { [widgetStore] in
            let generation = await widgetStore.generation
            guard await widgetStore.needsUpdate(),
                  let assets = try? await client.fetchRandomAssets(size: 12)
            else { return }
            let own = assets.filter { $0.ownerId == userID }
            await widgetStore.updateSnapshots(from: own, client: client, generation: generation)
        }
    }

    private func refreshCounts(accountID: UUID, client: ImmichClient) async {
        async let storageTask = try? client.fetchServerStorage()
        async let statsTask = try? client.fetchAssetStatistics()
        async let videosTask = try? client.fetchAssetStatistics(visibility: .timeline)
        async let favoritesTask = try? client.fetchAssetStatistics(isFavorite: true)
        async let archiveTask = try? client.fetchAssetStatistics(visibility: .archive)
        async let trashTask = try? client.fetchAssetStatistics(isTrashed: true)
        async let albumsTask: Void = load(accountID, .albums, { try await client.fetchAlbums() }) {
            self.albums = $0.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
            AlbumListStore.save(self.albums, for: accountID)
            // Albums deleted or unshared elsewhere must not keep their offline files.
            let albumIDs = Set(self.albums.map(\.id))
            Task { await self.offlineAlbums.removePins(notIn: albumIDs, accountID: accountID, imagePipeline: self.imagePipeline) }
        }

        let (storage, stats, videos, favorites) = await (storageTask, statsTask, videosTask, favoritesTask)
        let (archive, trash, _) = await (archiveTask, trashTask, albumsTask)

        guard activeAccount?.id == accountID else { return }
        if let storage { serverStorage = storage }
        if let stats { statistics = stats }
        if let videos { videosCount = videos.videos }
        if let favorites { favoritesCount = favorites.total }
        if let archive { archiveCount = archive.total }
        if let trash { trashCount = trash.total }
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "lightwell" else { return }
        if url.host()?.lowercased() == "asset" {
            let assetID = url.pathComponents.dropFirst().first ?? ""
            guard !assetID.isEmpty, let client = activeClient else { return }
            Task {
                do {
                    let asset = try await client.fetchAsset(id: assetID)
                    activeViewer = ViewerPresentation(items: [TimelineItem(asset: asset)], initialIndex: 0)
                } catch {
                    showError(error)
                }
            }
        }
    }

    func switchAccount(to accountID: UUID) {
        Haptics.selection()
        lockLockedFolder()
        accountStore.setActiveAccount(accountID)
        accountChanged()
    }

    /// After signing in, switching, or signing out of the active account.
    func accountChanged() {
        // The new account must not wait for the old one's requests.
        runningRefresh?.cancel()
        resetTransientMetadata()
        let accountID = activeAccount?.id
        albums = accountID.map(AlbumListStore.load) ?? []
        uploadService.reset()
        MediaPlaybackFactory.removeExports()
        showPartnerPhotos = Self.savedPartnerSetting(for: accountID)
        activeViewer = nil
        isLockedFolderUnlocked = false
        isSessionExpired = false
        publicBaseURL = nil
        backupService.bind(accountID: accountID)
        offlineAlbums.bind(accountID: accountID)
        timelineReloadToken = UUID()
        Task {
            await widgetStore.clear()
            await refreshActiveAccountMetadata()
        }
    }

    func signOut(accountID: UUID) {
        Haptics.warning()
        if let account = accountStore.accounts.first(where: { $0.id == accountID }),
           let client = accountStore.client(for: account),
           account.authMethod == .sessionToken
        {
            Task { try? await client.logout() }
        }
        Task {
            await timelineCache.purgeAccount(accountID)
            await imagePipeline.clearAccountCache(accountID)
            await backupService.forgetAccount(accountID)
        }
        MediaPlaybackFactory.removeExports()
        offlineAlbums.forgetAccount(accountID)
        AlbumListStore.remove(for: accountID)
        UserDefaults.standard.removeObject(forKey: Self.recentSearchesKey(for: accountID))
        UserDefaults.standard.removeObject(forKey: Self.partnerKey(for: accountID))
        UserDefaults.standard.removeObject(forKey: Self.lockKey(for: accountID))
        let wasActive = activeAccount?.id == accountID
        accountStore.removeAccount(accountID)
        if wasActive { accountChanged() }
    }

    static func recentSearchesKey(for accountID: UUID) -> String {
        "lightwell.recentSearches.v2.\(accountID.uuidString)"
    }

    /// Call after changing photos: takes them out of (or updates them in) every list, then refreshes.
    func libraryChanged(_ kind: LibraryChange.Kind, assetIDs: some Sequence<String>) {
        let change = LibraryChange(kind: kind, assetIDs: Set(assetIDs))
        guard !change.assetIDs.isEmpty else { return }
        lastChange = change
        if change.removesFromLibrary {
            mapMarkers.removeAll { change.assetIDs.contains($0.id) }
            memories = memories.compactMap { memory in
                var memory = memory
                memory.assets.removeAll { change.assetIDs.contains($0.id) }
                return memory.assets.isEmpty ? nil : memory
            }
            if kind != .visibility(.archive) {
                duplicates = duplicates.compactMap { group in
                    var group = group
                    group.assets.removeAll { change.assetIDs.contains($0.id) }
                    return group.assets.count > 1 ? group : nil
                }
            }
            let accountID = activeAccount?.id
            Task {
                if kind == .visibility(.locked) || kind == .deleted, let accountID {
                    for assetID in change.assetIDs { await imagePipeline.invalidateAsset(assetID, accountID: accountID) }
                    await timelineCache.removeAssets(change.assetIDs, accountID: accountID)
                }
                if await widgetStore.remove(change.assetIDs) { refillWidget() }
            }
            if kind == .visibility(.locked) { MediaPlaybackFactory.removeExports() }
        }
        switch kind {
        case .edited:
            Task { if await widgetStore.remove(change.assetIDs) { refillWidget() } }
        case .visibility(let visibility) where visibility != .locked:
            // Merging duplicates archives the kept photo when one of the copies is archived.
            for group in duplicates.indices {
                for asset in duplicates[group].assets.indices where change.assetIDs.contains(duplicates[group].assets[asset].id) {
                    duplicates[group].assets[asset].visibility = visibility
                }
            }
        default:
            break
        }
        notifyLibraryChanged()
    }

    func notifyLibraryChanged() {
        isMapStale = true
        timelineReloadToken = UUID()
        // Several quick changes (favoriting while swiping) need only one refresh.
        libraryChangeTask?.cancel()
        libraryChangeTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await refreshCounts()
        }
    }

    // MARK: - Locked Folder

    /// Returns a mark for `finishUnlocking` to notice that the folder was left in the meantime.
    func beginUnlocking(accountID: UUID) async -> Int {
        let mark = lockCount
        // A lock request still under way would close the folder right after it is unlocked.
        await lockTask?.value
        isUnlocking = true
        UserDefaults.standard.set(true, forKey: Self.lockKey(for: accountID))
        return mark
    }

    /// Returns whether the folder is open. A failed request may have reached the server all the same.
    func finishUnlocking(succeeded: Bool, mark: Int, accountID: UUID, client: ImmichClient) -> Bool {
        isUnlocking = false
        guard activeAccount?.id == accountID else {
            Task { try? await client.lockSession() }
            return false
        }
        guard succeeded else {
            sendPendingLock()
            return false
        }
        lockedFolderUnlocked()
        if mark != lockCount { lockLockedFolder() }
        return isLockedFolderUnlocked
    }

    func lockedFolderUnlocked() {
        isLockedFolderUnlocked = true
        if let accountID = activeAccount?.id { UserDefaults.standard.set(true, forKey: Self.lockKey(for: accountID)) }
    }

    /// Ends the elevated session: until then, the server includes locked photos in searches.
    func lockLockedFolder() {
        lockCount += 1
        guard isLockedFolderUnlocked else { return }
        isLockedFolderUnlocked = false
        if activeViewer?.items.contains(where: { $0.visibility == .locked }) == true { activeViewer = nil }
        MediaPlaybackFactory.removeExports()
        Task { await imagePipeline.clearMemory() }
        sendPendingLock()
    }

    private static func lockKey(for accountID: UUID) -> String {
        "lightwell.pendingLock.v1.\(accountID.uuidString)"
    }

    /// Repeated until the server has confirmed it, also after the app was closed with the folder open.
    private func sendPendingLock() {
        guard !isLockedFolderUnlocked, !isUnlocking, let accountID = activeAccount?.id, let client = activeClient,
              UserDefaults.standard.bool(forKey: Self.lockKey(for: accountID))
        else { return }
        guard lockTask == nil else { return }
        lockTimeID = UIApplication.shared.beginBackgroundTask(withName: "Lock Folder") { [weak self] in
            self?.endLockTime()
        }
        lockTask = Task {
            if (try? await client.lockSession()) != nil, !isLockedFolderUnlocked || activeAccount?.id != accountID {
                UserDefaults.standard.removeObject(forKey: Self.lockKey(for: accountID))
            }
            lockTask = nil
            endLockTime()
        }
    }

    private func endLockTime() {
        guard lockTimeID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lockTimeID)
        lockTimeID = .invalid
    }

    // MARK: - Foreground, background and backup triggers

    /// iOS keeps the app in memory for days; what it shows must not be that old.
    private func refreshAfterBackground() {
        let shared = UserDefaults(suiteName: WidgetSnapshotStore.appGroupIdentifier)
        let hasSharedUpload = shared?.bool(forKey: Self.sharedUploadFlag) == true
        if hasSharedUpload { shared?.removeObject(forKey: Self.sharedUploadFlag) }
        let wasAway = enteredBackgroundAt.map { Date().timeIntervalSince($0) > 60 } ?? false
        enteredBackgroundAt = nil
        guard wasAway || hasSharedUpload || hasUnseenUploads else { return }
        hasUnseenUploads = false
        timelineReloadToken = UUID()
        let isRecent = lastFullRefresh.map {
            Date().timeIntervalSince($0) < 300 && Calendar.current.isDateInToday($0)
        } ?? false
        Task { await enqueueRefresh(full: !isRecent) }
    }

    func becameActive() {
        endBackgroundTime()
        sendPendingLock()
        refreshAfterBackground()
        backupService.onWiFiReturned = { [weak self] in self?.continueUploads() }
        continueUploads()
    }

    /// The automatic backup, and uploads that the background or a missing Wi-Fi cut off.
    func continueUploads() {
        Task {
            await accountStore.resolveActiveEndpoint()
            if let accountID = activeAccount?.id, let client = activeClient {
                uploadsFinished(await uploadService.uploadWaiting(account: accountID, using: client))
            }
            // The account may have been switched during the uploads.
            guard let client = activeClient else { return }
            if await backupService.startAutomaticBackup(using: client) > 0 {
                notifyLibraryChanged()
            }
        }
    }

    /// Reports hand-picked uploads and shows them in the timeline.
    func uploadsFinished(_ outcomes: [UploadOutcome]) {
        let uploaded = outcomes.count { $0 == .uploaded }
        let restored = outcomes.compactMap { outcome -> String? in
            if case .restored(let assetID) = outcome { assetID } else { nil }
        }
        if !restored.isEmpty {
            libraryChanged(.restored, assetIDs: restored)
        } else if uploaded > 0 {
            notifyLibraryChanged()
        }
        var parts: [String] = []
        if uploaded > 0 { parts.append("\(counted(uploaded, "item")) uploaded") }
        if !restored.isEmpty { parts.append("\(counted(restored.count, "item")) restored from the trash") }
        if !parts.isEmpty { showToast(parts.joined(separator: ", ")) }
    }

    func enteredBackground() {
        enteredBackgroundAt = Date()
        lockLockedFolder()
        scheduleBackgroundBackup()
        guard backupService.isBackingUp || uploadService.isUploading, backgroundTimeID == .invalid else { return }
        // iOS grants some seconds: enough to finish the current photo, then stop cleanly.
        backgroundTimeID = UIApplication.shared.beginBackgroundTask(withName: "Photo Upload") { [weak self] in
            self?.backupService.interruptBackup()
            self?.uploadService.interrupt()
            self?.endBackgroundTime()
        }
        Task {
            await uploadService.waitUntilIdle()
            await backupService.waitUntilIdle()
            endBackgroundTime()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTimeID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTimeID)
        backgroundTimeID = .invalid
    }

    private func scheduleBackgroundBackup() {
        let config = backupService.configuration
        guard config.isEnabled, config.backgroundSyncEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PhotoLibraryBackupService.backgroundTaskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: PhotoLibraryBackupService.backgroundTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func performBackgroundBackup() async {
        scheduleBackgroundBackup()
        guard backupService.configuration.backgroundSyncEnabled else { return }
        await accountStore.resolveActiveEndpoint()
        guard let client = activeClient else { return }
        if await backupService.startAutomaticBackup(using: client) > 0 { hasUnseenUploads = true }
    }

    private func resetTransientMetadata() {
        serverAbout = nil
        serverFeatures = ServerFeatures()
        hasLoadedFeatures = false
        serverStorage = nil
        profile = nil
        statistics = nil
        videosCount = 0
        loadStates = [:]
        lastChange = nil
        lastFullRefresh = nil
        favoritesCount = 0
        archiveCount = 0
        trashCount = 0
        albums = []
        memories = []
        people = []
        mapMarkers = []
        tags = []
        duplicates = []
        sharedLinks = []
        partners = []
    }
}
