import LightwellApple
import LightwellCore
import SwiftUI

enum CompactTab: Hashable {
    case photos
    case collections
    case search
}

enum SidebarTab: Hashable {
    case photos
    case search
    case collectionsOverview
    case albums
    case people
    case map
    case favorites
    case videos
    case tags
    case sharedLinks
    case duplicates
    case largeFiles
    case archive
    case locked
    case trash
    case album(String)
}

/// Root shell by device, not by width: turning a large iPhone or resizing a window must not swap the shell,
/// which would throw away the open screen.
/// - iPhone: 3-tab Liquid Glass bar (Photos, Collections, Search)
/// - iPad: `.sidebarAdaptable` TabView with TabSections + live Albums in sidebar
struct RootNavigationView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var compactSelection: CompactTab = .photos
    @State private var sidebarSelection: SidebarTab? = .photos
    @State private var overlays = OverlayWindows()

    var body: some View {
        @Bindable var state = appState

        ZStack(alignment: .bottom) {
            if appState.activeAccount == nil {
                SignInView(isModal: false)
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                iPadShell
                    .id(appState.activeAccount?.id)
            } else {
                iPhoneShell
                    .id(appState.activeAccount?.id)
            }

            // Covers the first frames after launch; the lock itself is a window above everything.
            if appState.activeAccount != nil && appState.biometricLock.isLocked {
                Color(.systemBackground)
                    .ignoresSafeArea()
            }
        }
        .background(WindowSceneReader { scene in
            overlays.attach(to: scene)
            updateLock(phase: scenePhase)
        })
        .task(id: appState.activeAccount?.id) {
            await appState.refreshActiveAccountMetadata()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                appState.biometricLock.lockIfEnabled()
                appState.enteredBackground()
            case .active:
                Task { await appState.biometricLock.unlockOnActivation() }
                appState.becameActive()
            default:
                break
            }
            updateLock(phase: phase)
        }
        .onChange(of: appState.biometricLock.isLocked) { updateLock(phase: scenePhase) }
        .onChange(of: appState.activeAccount?.id) { updateLock(phase: scenePhase) }
        .onChange(of: appState.albums) { _, albums in
            // Deleted, left, or of the previous account.
            if case .album(let id) = sidebarSelection, !albums.contains(where: { $0.id == id }) {
                sidebarSelection = .albums
            }
        }
        .onChange(of: appState.toast) { overlays.toastChanged(appState: appState) }
        .alert("Signed Out", isPresented: $state.isSessionExpired) {
            Button("Sign In") {
                appState.needsNewSession = true
                appState.isAddServerSheetPresented = true
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("\(appState.activeAccount?.hostDisplayName ?? "Your server") no longer accepts this sign-in. Your settings are kept.")
        }
        .onOpenURL { url in
            appState.handleDeepLink(url)
        }
        .fullScreenCover(item: $state.activeViewer) { presentation in
            AssetViewerView(presentation: presentation)
                .presentationBackground(.clear)
        }
        .sheet(isPresented: $state.isAccountSheetPresented, onDismiss: { appState.accountSheetClosed() }) {
            AccountSettingsSheet()
        }
        .sheet(isPresented: $state.isAddServerSheetPresented, onDismiss: { appState.needsNewSession = false }) {
            SignInView(isModal: true, needsNewSession: appState.needsNewSession)
        }
        .sheet(isPresented: $state.isUploadSheetPresented) {
            UploadSheet()
        }
        .sheet(isPresented: $state.isBackupSheetPresented) {
            BackupSettingsView(isModal: true)
        }
    }

    /// Also covers the app while it is inactive, so the app switcher never shows photos.
    private func updateLock(phase: ScenePhase) {
        let lock = appState.biometricLock
        let isCovered = lock.isLocked || (lock.isEnabled && phase != .active)
        overlays.setLockVisible(appState.activeAccount != nil && isCovered, appState: appState)
    }

    // MARK: - iPhone 3-Tab Shell

    private var iPhoneShell: some View {
        TabView(selection: $compactSelection) {
            Tab("Photos", systemImage: "photo.on.rectangle.angled", value: .photos) {
                NavigationStack {
                    TimelineScreen(
                        title: "Photos",
                        filter: appState.mainTimelineFilter,
                        showsAccountButton: true
                    )
                    .id(appState.mainTimelineFilter)
                }
            }

            Tab("Collections", systemImage: "rectangle.stack", value: .collections) {
                NavigationStack {
                    CollectionsView()
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: .search, role: .search) {
                NavigationStack {
                    SearchScreen()
                }
            }
        }
        .tabViewSearchActivation(.searchTabSelection)
    }

    // MARK: - iPad Sidebar-Adaptable Shell

    /// In a narrow window the tab bar would list every tab of the sections. There, "Collections" leads to them all;
    /// only the one that is open stays, so its place is kept.
    private func isHidden(_ tab: SidebarTab) -> Bool {
        horizontalSizeClass == .compact && sidebarSelection != tab
    }

    private var iPadShell: some View {
        TabView(selection: $sidebarSelection) {
            Tab("Photos", systemImage: "photo.on.rectangle.angled", value: SidebarTab.photos) {
                NavigationStack {
                    TimelineScreen(
                        title: "Photos",
                        filter: appState.mainTimelineFilter,
                        showsAccountButton: true
                    )
                    .id(appState.mainTimelineFilter)
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: SidebarTab.search) {
                NavigationStack {
                    SearchScreen()
                }
            }

            TabSection("Collections") {
                Tab(
                    horizontalSizeClass == .compact ? "Collections" : "Overview",
                    systemImage: "square.grid.2x2",
                    value: SidebarTab.collectionsOverview
                ) {
                    NavigationStack { CollectionsView() }
                }
                Tab("Albums", systemImage: "rectangle.stack", value: SidebarTab.albums) {
                    NavigationStack { AlbumsView() }
                }
                .hidden(isHidden(.albums))
                Tab("People", systemImage: "person.2", value: SidebarTab.people) {
                    NavigationStack { PeopleGridView() }
                }
                .hidden(isHidden(.people))
                Tab("Map", systemImage: "map", value: SidebarTab.map) {
                    NavigationStack { MapExploreView() }
                }
                .hidden(isHidden(.map))
            }

            TabSection("Utilities") {
                Tab("Favorites", systemImage: "heart", value: SidebarTab.favorites) {
                    NavigationStack {
                        TimelineScreen(
                            title: "Favorites",
                            filter: .favorites,
                            emptyIcon: "heart",
                            emptyTitle: "No Favorites",
                            emptyMessage: "Tap the heart on any photo or video to keep it here."
                        )
                    }
                }
                .hidden(isHidden(.favorites))
                Tab("Videos", systemImage: "video", value: SidebarTab.videos) {
                    NavigationStack { VideosScreen() }
                }
                .hidden(isHidden(.videos))
                Tab("Tags", systemImage: "tag", value: SidebarTab.tags) {
                    NavigationStack { TagsView() }
                }
                .hidden(isHidden(.tags))
                Tab("Shared Links", systemImage: "link", value: SidebarTab.sharedLinks) {
                    NavigationStack { SharedLinksView() }
                }
                .hidden(isHidden(.sharedLinks))
                Tab("Duplicates", systemImage: "sparkles.rectangle.stack", value: SidebarTab.duplicates) {
                    NavigationStack { DuplicatesView() }
                }
                .hidden(isHidden(.duplicates))
                Tab("Large Files", systemImage: "externaldrive", value: SidebarTab.largeFiles) {
                    NavigationStack { LargeFilesScreen() }
                }
                .hidden(isHidden(.largeFiles))
                Tab("Archive", systemImage: "archivebox", value: SidebarTab.archive) {
                    NavigationStack {
                        TimelineScreen(
                            title: "Archive",
                            filter: .archive,
                            emptyIcon: "archivebox",
                            emptyTitle: "No Archived Items",
                            emptyMessage: "Archived items are hidden from your main timeline."
                        )
                    }
                }
                .hidden(isHidden(.archive))
                Tab("Locked Folder", systemImage: "lock", value: SidebarTab.locked) {
                    NavigationStack { LockedFolderScreen() }
                }
                .hidden(isHidden(.locked))
                if appState.isTrashEnabled || appState.trashCount > 0 {
                    Tab("Trash", systemImage: "trash", value: SidebarTab.trash) {
                        NavigationStack {
                            TimelineScreen(
                                title: "Trash",
                                filter: .trash,
                                emptyIcon: "trash",
                                emptyTitle: "Trash is Empty",
                                emptyMessage: "Deleted photos stay in Trash before permanent removal."
                            )
                        }
                    }
                    .hidden(isHidden(.trash))
                }
            }

            if !appState.albums.isEmpty {
                TabSection("Albums") {
                    ForEach(appState.albums) { album in
                        Tab(album.albumName, systemImage: "photo.stack", value: SidebarTab.album(album.id)) {
                            NavigationStack {
                                AlbumDetailScreen(album: album)
                            }
                        }
                        .hidden(isHidden(.album(album.id)))
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
