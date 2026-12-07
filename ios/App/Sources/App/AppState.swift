import Foundation
import LightwellApple
import LightwellCore
import Observation
import SwiftUI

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
    var isAddServerSheetPresented = false
    var isUploadSheetPresented = false
    var isBackupSheetPresented = false
    var toast: ToastBanner?
    var timelineReloadToken = UUID()

    private var toastTask: Task<Void, Never>?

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

    func showToast(_ message: String, icon: String? = "checkmark.circle.fill") {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.32, bounce: 0.2)) {
            toast = ToastBanner(message: message, systemImage: icon)
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if toast?.message == message {
                    toast = nil
                }
            }
        }
    }

    func refreshActiveAccountMetadata() async {
        backupService.bind(accountID: activeAccount?.id)
        offlineAlbums.bind(accountID: activeAccount?.id)
        _ = await accountStore.resolveActiveEndpoint()
        guard let client = activeClient else {
            resetTransientMetadata()
            return
        }

        async let aboutTask = try? client.fetchServerAbout()
        async let featuresTask = try? client.fetchServerFeatures()
        async let storageTask = try? client.fetchServerStorage()
        async let statsTask = try? client.fetchAssetStatistics()
        async let favStatsTask = try? client.fetchAssetStatistics(isFavorite: true)
        async let archStatsTask = try? client.fetchAssetStatistics(visibility: .archive)
        async let trashStatsTask = try? client.fetchAssetStatistics(isTrashed: true)
        async let albumsTask = try? client.fetchAlbums()
        async let memoriesTask = try? client.fetchMemories()
        async let peopleTask = try? client.fetchPeople(page: 1, size: 60)
        async let markersTask = try? client.fetchMapMarkers()
        async let tagsTask = try? client.fetchTags()
        async let duplicatesTask = try? client.fetchDuplicates()
        async let sharedLinksTask = try? client.fetchSharedLinks()
        async let partnersTask = try? client.fetchPartners(direction: .sharedBy)

        let (about, features, storage, stats, fetchedAlbums, fetchedMemories, fetchedPeople, fetchedMarkers) =
            await (aboutTask, featuresTask, storageTask, statsTask, albumsTask, memoriesTask, peopleTask, markersTask)
        let (fetchedTags, fetchedDups, fetchedLinks, fetchedPartners) =
            await (tagsTask, duplicatesTask, sharedLinksTask, partnersTask)
        let (favStats, archStats, trashStats) = await (favStatsTask, archStatsTask, trashStatsTask)

        if let about {
            serverAbout = about
            if var acct = activeAccount, acct.serverVersion != about.version {
                acct.serverVersion = about.version
                accountStore.updateAccount(acct)
            }
        }
        if let features { serverFeatures = features }
        if let storage { serverStorage = storage }
        if let stats { statistics = stats }
        if let favStats { favoritesCount = favStats.total }
        if let archStats { archiveCount = archStats.total }
        if let trashStats { trashCount = trashStats.total }
        if let fetchedAlbums {
            albums = fetchedAlbums.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
        }
        if let fetchedMemories { memories = fetchedMemories }
        if let fetchedPeople { people = fetchedPeople.people }
        if let fetchedMarkers { mapMarkers = fetchedMarkers }
        if let fetchedTags { tags = fetchedTags.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending } }
        if let fetchedDups { duplicates = fetchedDups }
        if let fetchedLinks { sharedLinks = fetchedLinks }
        if let fetchedPartners { partners = fetchedPartners }

        // Keep Home Screen Widget snapshots fresh in background
        Task.detached(priority: .utility) { [widgetStore] in
            if let randomAssets = try? await client.fetchRandomAssets(size: 6), !randomAssets.isEmpty {
                await widgetStore.updateSnapshots(from: randomAssets, client: client)
            }
        }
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
        resetTransientMetadata()
        backupService.bind(accountID: accountID)
        timelineReloadToken = UUID()
        Task {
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
        }
        accountStore.removeAccount(accountID)
        resetTransientMetadata()
        backupService.bind(accountID: accountStore.activeAccount?.id)
        timelineReloadToken = UUID()
        Task {
            await refreshActiveAccountMetadata()
        }
    }

    func notifyLibraryChanged() {
        timelineReloadToken = UUID()
        Task {
            await refreshActiveAccountMetadata()
        }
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
