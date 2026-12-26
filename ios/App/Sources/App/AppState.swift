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
    var serverStorage: ServerStorage?
    var statistics: AssetStatistics = AssetStatistics()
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
    var partners: [Partner] = []

    var showPartnerPhotos: Bool {
        didSet {
            UserDefaults.standard.set(showPartnerPhotos, forKey: "lightwell.showPartnerPhotos.v1")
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
        self.showPartnerPhotos = UserDefaults.standard.bool(forKey: "lightwell.showPartnerPhotos.v1")
        self.backupService.bind(accountID: accountStore.activeAccount?.id)
        self.offlineAlbums.bind(accountID: accountStore.activeAccount?.id)

        UploadBodyWriter.removeLeftovers()
        MediaPlaybackFactory.removeExports()
        try? FileManager.default.removeItem(at: PickedFile.folder)
        Task.detached(priority: .background) { await imagePipeline.trimDiskCache() }
    }

    var activeAccount: ServerAccount? {
        accountStore.activeAccount
    }

    var activeClient: ImmichClient? {
        accountStore.activeClient()
    }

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
            try? await Task.sleep(for: .seconds(2.4))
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

        await refreshCounts(accountID: accountID, client: client)
        guard full, activeAccount?.id == accountID else { return }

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

        let generation = await widgetStore.generation
        async let featuresTask = try? client.fetchServerFeatures()
        async let configTask = try? client.fetchServerConfig()
        async let memoriesTask = try? client.fetchMemories()
        async let peopleTask = try? client.fetchPeople(page: 1, size: 500)
        async let markersTask = try? client.fetchMapMarkers()
        async let tagsTask = try? client.fetchTags()
        async let duplicatesTask = try? client.fetchDuplicates()
        async let linksTask = try? client.fetchSharedLinks()
        async let partnersTask = try? client.fetchPartners(direction: .sharedBy)

        let (features, config, fetchedMemories, fetchedPeople) = await (featuresTask, configTask, memoriesTask, peopleTask)
        let (markers, fetchedTags, fetchedDuplicates) = await (markersTask, tagsTask, duplicatesTask)
        let (links, fetchedPartners) = await (linksTask, partnersTask)

        // The answers of the previous account must not land in the one switched to meanwhile.
        guard activeAccount?.id == accountID else { return }
        if let features { serverFeatures = features }
        if let config { publicBaseURL = try? ServerURLNormalizer.normalize(config.externalDomain) }
        if let fetchedMemories { memories = fetchedMemories.filter { !$0.assets.isEmpty } }
        if let fetchedPeople { people = fetchedPeople.people }
        if let markers { mapMarkers = markers }
        if let fetchedTags { tags = fetchedTags.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
        if let fetchedDuplicates { duplicates = fetchedDuplicates }
        if let links { sharedLinks = links }
        if let fetchedPartners { partners = fetchedPartners }

        Task.detached(priority: .utility) { [widgetStore] in
            guard await widgetStore.needsUpdate(),
                  let assets = try? await client.fetchRandomAssets(size: 6), !assets.isEmpty
            else { return }
            await widgetStore.updateSnapshots(from: assets, client: client, generation: generation)
        }
    }

    private func refreshCounts(accountID: UUID, client: ImmichClient) async {
        async let storageTask = try? client.fetchServerStorage()
        async let statsTask = try? client.fetchAssetStatistics()
        async let favoritesTask = try? client.fetchAssetStatistics(isFavorite: true)
        async let archiveTask = try? client.fetchAssetStatistics(visibility: .archive)
        async let trashTask = try? client.fetchAssetStatistics(isTrashed: true)
        async let albumsTask = try? client.fetchAlbums()

        let (storage, stats, favorites) = await (storageTask, statsTask, favoritesTask)
        let (archive, trash, fetchedAlbums) = await (archiveTask, trashTask, albumsTask)

        guard activeAccount?.id == accountID else { return }
        if let storage { serverStorage = storage }
        if let stats { statistics = stats }
        if let favorites { favoritesCount = favorites.total }
        if let archive { archiveCount = archive.total }
        if let trash { trashCount = trash.total }
        if let fetchedAlbums { albums = fetchedAlbums.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") } }
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "lightwell" else { return }
        if url.host()?.lowercased() == "asset" {
            let assetID = url.pathComponents.dropFirst().first ?? ""
            guard !assetID.isEmpty, let client = activeClient else { return }
            Task {
                if let asset = try? await client.fetchAsset(id: assetID) {
                    activeViewer = ViewerPresentation(items: [TimelineItem(asset: asset)], initialIndex: 0)
                }
            }
        }
    }

    func switchAccount(to accountID: UUID) {
        Haptics.selection()
        accountStore.setActiveAccount(accountID)
        accountChanged()
    }

    /// After signing in, switching, or signing out of the active account.
    func accountChanged() {
        // The new account must not wait for the old one's requests.
        runningRefresh?.cancel()
        resetTransientMetadata()
        let accountID = activeAccount?.id
        activeViewer = nil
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
        let wasActive = activeAccount?.id == accountID
        accountStore.removeAccount(accountID)
        if wasActive { accountChanged() }
    }

    func notifyLibraryChanged() {
        timelineReloadToken = UUID()
        // Several quick changes (favoriting while swiping) need only one refresh.
        libraryChangeTask?.cancel()
        libraryChangeTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await refreshCounts()
        }
    }

    // MARK: - Backup triggers

    func becameActive() {
        endBackgroundTime()
        Task {
            await accountStore.resolveActiveEndpoint()
            guard let client = activeClient else { return }
            if await backupService.startAutomaticBackup(using: client) > 0 {
                notifyLibraryChanged()
            }
        }
    }

    func enteredBackground() {
        scheduleBackgroundBackup()
        guard backupService.isBackingUp, backgroundTimeID == .invalid else { return }
        // iOS grants some seconds: enough to finish the current photo, then stop cleanly.
        backgroundTimeID = UIApplication.shared.beginBackgroundTask(withName: "Photo Backup") { [weak self] in
            self?.backupService.interruptBackup()
            self?.endBackgroundTime()
        }
        Task {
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
        await backupService.startAutomaticBackup(using: client)
    }

    private func resetTransientMetadata() {
        serverAbout = nil
        serverFeatures = ServerFeatures()
        serverStorage = nil
        statistics = AssetStatistics()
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
