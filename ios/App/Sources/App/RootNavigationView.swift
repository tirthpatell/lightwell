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
    case archive
    case trash
    case album(String)
}

/// Adaptive root shell:
/// - iPhone (compact width): 3-tab Liquid Glass bar (Photos, Collections, Search)
/// - iPad (regular width): `.sidebarAdaptable` TabView with TabSections + live Albums in sidebar
struct RootNavigationView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                    .padding(.bottom, 76)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: appState.activeAccount?.id) {
            await appState.refreshActiveAccountMetadata()
        }
        .fullScreenCover(item: $state.activeViewer) { presentation in
            AssetViewerView(presentation: presentation)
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
    }

    // MARK: - iPhone 3-Tab Shell

    private var iPhoneShell: some View {
        TabView(selection: $compactSelection) {
            Tab("Photos", systemImage: "photo.on.rectangle.angled", value: .photos) {
                NavigationStack {
                    TimelineScreen(
                        title: "Photos",
                        filter: .timeline,
                        showsAccountButton: true
                    )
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
                        filter: .timeline,
                        showsAccountButton: true
                    )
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
