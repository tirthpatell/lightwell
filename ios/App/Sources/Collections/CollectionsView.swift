import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

/// Collections hub for iPhone (and Overview on iPad): Memories, Albums, People, Places/Map, and Utilities.
struct CollectionsView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedMemory: Memory?
    @State private var showCreateAlbum = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !appState.memories.isEmpty {
                    memoriesSection
                }

                albumsSection

                if !appState.people.isEmpty {
                    peopleSection
                }

                placesAndMapSection

                utilitiesSection
            }
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Collections")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreateAlbum = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Album")
            }
        }
        .refreshable {
            await appState.refreshActiveAccountMetadata()
        }
        .sheet(isPresented: $showCreateAlbum) {
            CreateAlbumSheet()
        }
        .fullScreenCover(item: $selectedMemory) { memory in
            MemoryStoryView(memory: memory)
        }
    }

    private var memoriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Memories")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(appState.memories) { memory in
                        Button {
                            selectedMemory = memory
                        } label: {
                            MemoryCardView(memory: memory)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Albums")
                    .font(.title3.bold())
                Spacer()
                NavigationLink("See All") {
                    AlbumsView()
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)

            if appState.albums.isEmpty {
                ListPlaceholder(list: .albums) { noAlbums }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(appState.albums.prefix(10)) { album in
                            NavigationLink {
                                AlbumDetailScreen(album: album)
                            } label: {
                                AlbumCardView(album: album, width: 164)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private var noAlbums: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("No Albums Yet")
                    .font(.subheadline.weight(.semibold))
                Text("Create an album to organize your favorite moments.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Create") { showCreateAlbum = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var peopleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("People")
                    .font(.title3.bold())
                Spacer()
                NavigationLink("See All") {
                    PeopleGridView()
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(appState.people.prefix(12)) { person in
                        NavigationLink {
                            PersonDetailScreen(person: person)
                        } label: {
                            VStack(spacing: 6) {
                                AsyncAssetImage(
                                    resourceID: person.id,
                                    variant: .personThumbnail,
                                    thumbhash: nil,
                                    maxPixelSize: 200,
                                    version: person.updatedAt
                                )
                                .frame(width: 72, height: 72)
                                .clipShape(Circle())

                                Text(person.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .frame(width: 76)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var placesAndMapSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Places")

            NavigationLink {
                MapExploreView()
            } label: {
                VStack(spacing: 0) {
                    MapPreviewBanner(markers: appState.mapMarkers)
                        .frame(height: 144)
                        .allowsHitTesting(false)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Photo Map")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(
                                appState.mapMarkers.isEmpty
                                    ? "Explore photos by location"
                                    : counted(appState.mapMarkers.count, "geotagged photo")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemGroupedBackground))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
        }
    }

    private var utilitiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Utilities")

            VStack(spacing: 0) {
                utilityRow(
                    title: "Favorites",
                    icon: "heart.fill",
                    iconColor: .pink,
                    badge: appState.favoritesCount > 0 ? "\(appState.favoritesCount)" : nil
                ) {
                    TimelineScreen(
                        title: "Favorites",
                        filter: .favorites,
                        emptyIcon: "heart",
                        emptyTitle: "No Favorites",
                        emptyMessage: "Tap the heart on any photo or video to keep it here."
                    )
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Videos",
                    icon: "video.fill",
                    iconColor: .indigo,
                    badge: appState.videosCount > 0 ? "\(appState.videosCount)" : nil
                ) {
                    VideosScreen()
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Tags",
                    icon: "tag.fill",
                    iconColor: .blue,
                    badge: appState.tags.isEmpty ? nil : "\(appState.tags.count)"
                ) {
                    TagsView()
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Shared Links",
                    icon: "link",
                    iconColor: .mint,
                    badge: appState.sharedLinks.isEmpty ? nil : "\(appState.sharedLinks.count)"
                ) {
                    SharedLinksView()
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Duplicates",
                    icon: "sparkles.rectangle.stack",
                    iconColor: .orange,
                    badge: appState.duplicates.isEmpty ? nil : "\(appState.duplicates.count)"
                ) {
                    DuplicatesView()
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Large Files",
                    icon: "externaldrive.fill",
                    iconColor: .purple,
                    badge: nil
                ) {
                    LargeFilesScreen()
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Archive",
                    icon: "archivebox.fill",
                    iconColor: .teal,
                    badge: appState.archiveCount > 0 ? "\(appState.archiveCount)" : nil
                ) {
                    TimelineScreen(
                        title: "Archive",
                        filter: .archive,
                        emptyIcon: "archivebox",
                        emptyTitle: "No Archived Items",
                        emptyMessage: "Archived photos and videos are hidden from your main timeline."
                    )
                }

                Divider().padding(.leading, 54)

                utilityRow(
                    title: "Locked Folder",
                    icon: "lock.fill",
                    iconColor: .gray,
                    badge: nil
                ) {
                    LockedFolderScreen()
                }

                if appState.isTrashEnabled || appState.trashCount > 0 {
                    Divider().padding(.leading, 54)

                    utilityRow(
                        title: "Trash",
                        icon: "trash.fill",
                        iconColor: .red,
                        badge: appState.trashCount > 0 ? "\(appState.trashCount)" : nil
                    ) {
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
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .padding(.horizontal, 16)
    }

    private func utilityRow<Destination: View>(
        title: String,
        icon: String,
        iconColor: Color,
        badge: String?,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(iconColor.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)

                Spacer()

                if let badge {
                    Text(badge)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MapPreviewBanner: View {
    let markers: [LightwellCore.MapMarker]

    private var sampledMarkers: [LightwellCore.MapMarker] {
        guard markers.count > 12 else { return markers }
        let step = max(markers.count / 12, 1)
        return stride(from: 0, to: markers.count, by: step).prefix(12).map { markers[$0] }
    }

    var body: some View {
        Map(initialPosition: .automatic, interactionModes: []) {
            ForEach(sampledMarkers) { marker in
                Marker("", coordinate: CLLocationCoordinate2D(latitude: marker.lat, longitude: marker.lon))
                    .tint(Color.accentColor)
            }
        }
    }
}
