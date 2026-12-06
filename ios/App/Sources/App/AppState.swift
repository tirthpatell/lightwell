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

/// Root observable application state shared across iPhone and iPad scenes.
@MainActor
@Observable
final class AppState {
    let accountStore: AccountStore
    let imagePipeline: ImagePipeline
    let timelineCache: TimelineDiskCache
    let uploadService: PhotoUploadService

    // Server & library metadata for the active account
    var serverAbout: ServerAbout?
    var serverFeatures: ServerFeatures = ServerFeatures()
    var serverStorage: ServerStorage?
    var statistics: AssetStatistics = AssetStatistics()
    var albums: [Album] = []
    var memories: [Memory] = []
    var people: [Person] = []
    var mapMarkers: [MapMarker] = []

    // Global presentation & feedback
    var activeViewer: ViewerPresentation?
    var isAccountSheetPresented = false
    var isAddServerSheetPresented = false
    var isUploadSheetPresented = false
    var toastMessage: String?
    var timelineReloadToken = UUID()

    private var toastTask: Task<Void, Never>?

    init(
        accountStore: AccountStore = AccountStore(),
        imagePipeline: ImagePipeline = ImagePipeline(),
        timelineCache: TimelineDiskCache = TimelineDiskCache(),
        uploadService: PhotoUploadService = PhotoUploadService()
    ) {
        self.accountStore = accountStore
        self.imagePipeline = imagePipeline
        self.timelineCache = timelineCache
        self.uploadService = uploadService
    }

    var activeAccount: ServerAccount? {
        accountStore.activeAccount
    }

    var activeClient: ImmichClient? {
        accountStore.activeClient()
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.snappy) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) {
                if toastMessage == message {
                    toastMessage = nil
                }
            }
        }
    }

    func refreshActiveAccountMetadata() async {
        guard let client = activeClient else {
            resetTransientMetadata()
            return
        }

        async let aboutTask = try? client.fetchServerAbout()
        async let featuresTask = try? client.fetchServerFeatures()
        async let storageTask = try? client.fetchServerStorage()
        async let statsTask = try? client.fetchAssetStatistics()
        async let albumsTask = try? client.fetchAlbums()
        async let memoriesTask = try? client.fetchMemories()
        async let peopleTask = try? client.fetchPeople(page: 1, size: 60)
        async let markersTask = try? client.fetchMapMarkers()

        let (about, features, storage, stats, fetchedAlbums, fetchedMemories, fetchedPeople, fetchedMarkers) =
            await (aboutTask, featuresTask, storageTask, statsTask, albumsTask, memoriesTask, peopleTask, markersTask)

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
        if let fetchedAlbums {
            albums = fetchedAlbums.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
        }
        if let fetchedMemories { memories = fetchedMemories }
        if let fetchedPeople { people = fetchedPeople.people }
        if let fetchedMarkers { mapMarkers = fetchedMarkers }
    }

    func switchAccount(to accountID: UUID) {
        accountStore.setActiveAccount(accountID)
        resetTransientMetadata()
        timelineReloadToken = UUID()
        Task {
            await refreshActiveAccountMetadata()
        }
    }

    func signOut(accountID: UUID) {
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
        albums = []
        memories = []
        people = []
        mapMarkers = []
    }
}
