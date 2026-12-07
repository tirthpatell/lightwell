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

/// Adaptive root shell:
/// - iPhone (compact width): 3-tab Liquid Glass bar (Photos, Collections, Search)
/// - iPad (regular width): `.sidebarAdaptable` TabView with TabSections + live Albums in sidebar
struct RootNavigationView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var compactSelection: CompactTab = .photos
    @State private var sidebarSelection: SidebarTab? = .photos

    var body: some View {
        @Bindable var state = appState

        ZStack(alignment: .bottom) {
            if appState.activeAccount == nil {
                SignInView(isModal: false)
            } else if horizontalSizeClass == .regular {
                iPadShell
            } else {
                iPhoneShell
            }

            if let toast = appState.toast {
                HStack(spacing: 8) {
                    if let icon = toast.systemImage {
                        Image(systemName: icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                .padding(.bottom, 76)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if appState.activeAccount != nil && appState.biometricLock.isLocked {
                BiometricLockOverlay()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .task(id: appState.activeAccount?.id) {
            await appState.refreshActiveAccountMetadata()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                appState.biometricLock.lockIfEnabled()
            } else if phase == .active, appState.biometricLock.isLocked {
                Task { await appState.biometricLock.unlock() }
            }
        }
        .onOpenURL { url in
            appState.handleDeepLink(url)
        }
        .fullScreenCover(item: $state.activeViewer) { presentation in
            AssetViewerView(presentation: presentation)
                .presentationBackground(.clear)
        }
        .sheet(isPresented: $state.isAccountSheetPresented) {
            AccountSettingsSheet()
        }
        .sheet(isPresented: $state.isAddServerSheetPresented) {
            SignInView(isModal: true)
        }
        .sheet(isPresented: $state.isUploadSheetPresented) {
            UploadSheet()
        }
        .sheet(isPresented: $state.isBackupSheetPresented) {
            BackupSettingsView(isModal: true)
        }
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
                Tab("Overview", systemImage: "square.grid.2x2", value: SidebarTab.collectionsOverview) {
                    NavigationStack { CollectionsView() }
                }
                Tab("Albums", systemImage: "rectangle.stack", value: SidebarTab.albums) {
                    NavigationStack { AlbumsView() }
                }
                Tab("People", systemImage: "person.2", value: SidebarTab.people) {
                    NavigationStack { PeopleGridView() }
                }
                Tab("Map", systemImage: "map", value: SidebarTab.map) {
                    NavigationStack { MapExploreView() }
                }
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
                Tab("Videos", systemImage: "video", value: SidebarTab.videos) {
                    NavigationStack { VideosScreen() }
                }
                Tab("Tags", systemImage: "tag", value: SidebarTab.tags) {
                    NavigationStack { TagsView() }
                }
                Tab("Shared Links", systemImage: "link", value: SidebarTab.sharedLinks) {
                    NavigationStack { SharedLinksView() }
                }
                Tab("Duplicates", systemImage: "sparkles.rectangle.stack", value: SidebarTab.duplicates) {
                    NavigationStack { DuplicatesView() }
                }
                Tab("Large Files", systemImage: "externaldrive", value: SidebarTab.largeFiles) {
                    NavigationStack { LargeFilesScreen() }
                }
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
                Tab("Locked Folder", systemImage: "lock", value: SidebarTab.locked) {
                    NavigationStack { LockedFolderScreen() }
                }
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
            }

            if !appState.albums.isEmpty {
                TabSection("My Albums") {
                    ForEach(appState.albums) { album in
                        Tab(album.albumName, systemImage: "photo.stack", value: SidebarTab.album(album.id)) {
                            NavigationStack {
                                AlbumDetailScreen(album: album)
                            }
                        }
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

private struct BiometricLockOverlay: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                LightwellEmblem(size: 72)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)

                VStack(spacing: 6) {
                    Text("Lightwell Locked")
                        .font(.title2.bold())
                    Text("Authenticate to view your photo library.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await appState.biometricLock.unlock() }
                } label: {
                    Label(
                        "Unlock with \(appState.biometricLock.biometryDisplayName)",
                        systemImage: appState.biometricLock.biometrySystemImage
                    )
                    .fontWeight(.semibold)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(32)
        }
    }
}
