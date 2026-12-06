import LightwellApple
import LightwellCore
import SwiftUI

struct AlbumsView: View {
    @Environment(AppState.self) private var appState

    @State private var showCreateAlbum = false
    @State private var albumToRename: Album?
    @State private var renameText = ""
    @State private var albumToDelete: Album?

    private let columns = [
        GridItem(.adaptive(minimum: 158, maximum: 220), spacing: 16)
    ]

    var body: some View {
        Group {
            if appState.albums.isEmpty {
                ContentUnavailableView {
                    Label("No Albums", systemImage: "rectangle.stack")
                } description: {
                    Text("Create an album to group your photos and videos.")
                } actions: {
                    Button("New Album") { showCreateAlbum = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(appState.albums) { album in
                            NavigationLink {
                                AlbumDetailScreen(album: album)
                            } label: {
                                AlbumCardView(album: album, width: nil)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    renameText = album.albumName
                                    albumToRename = album
                                } label: {
                                    Label("Rename Album", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    albumToDelete = album
                                } label: {
                                    Label("Delete Album", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("Albums")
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
        .alert("Rename Album", isPresented: Binding(
            get: { albumToRename != nil },
            set: { if !$0 { albumToRename = nil } }
        )) {
            TextField("Album name", text: $renameText)
            Button("Save") {
                if let album = albumToRename {
                    Task { await rename(album: album, to: renameText) }
                }
            }
            Button("Cancel", role: .cancel) { albumToRename = nil }
        }
        .confirmationDialog(
            "Delete \"\(albumToDelete?.albumName ?? "")\"?",
            isPresented: Binding(
                get: { albumToDelete != nil },
                set: { if !$0 { albumToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Album", role: .destructive) {
                if let album = albumToDelete {
                    Task { await delete(album: album) }
                }
            }
        } message: {
            Text("The photos inside will remain in your library.")
        }
    }

    private func rename(album: Album, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client = appState.activeClient else { return }
        do {
            _ = try await client.updateAlbum(id: album.id, payload: UpdateAlbumRequest(albumName: trimmed))
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Album renamed")
        } catch {
            appState.showToast(error.localizedDescription)
        }
        albumToRename = nil
    }

    private func delete(album: Album) async {
        guard let client = appState.activeClient else { return }
        do {
            try await client.deleteAlbum(id: album.id)
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Album deleted")
        } catch {
            appState.showToast(error.localizedDescription)
        }
        albumToDelete = nil
    }
}

struct AlbumCardView: View {
    let album: Album
    let width: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                if let thumbID = album.albumThumbnailAssetId {
                    AsyncAssetImage(
                        resourceID: thumbID,
                        variant: .thumbnail,
                        thumbhash: nil,
                        maxPixelSize: 420
                    )
                } else {
                    Color(.secondarySystemFill)
                    Image(systemName: "photo.stack")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fill)
            .frame(width: width, height: width)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(album.albumName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text("\(album.assetCount)")
                    if let range = album.dateRangeFormatted {
                        Text("•")
                        Text(range)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

struct AlbumDetailScreen: View {
    @Environment(AppState.self) private var appState

    let album: Album

    @State private var showActivitySheet = false
    @State private var isCreatingLink = false

    var body: some View {
        TimelineScreen(
            title: album.albumName,
            filter: .album(id: album.id),
            emptyIcon: "photo.stack",
            emptyTitle: "Empty Album",
            emptyMessage: "Select photos in your timeline to add them to this album."
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    showActivitySheet = true
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
                .accessibilityLabel("Album Activity")

                Button {
                    Task { await shareAlbumLink() }
                } label: {
                    if isCreatingLink {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "link")
                    }
                }
                .disabled(isCreatingLink)
                .accessibilityLabel("Copy Share Link")
            }
        }
        .sheet(isPresented: $showActivitySheet) {
            AlbumActivitySheet(album: album)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func shareAlbumLink() async {
        guard let client = appState.activeClient else { return }
        isCreatingLink = true
        defer { isCreatingLink = false }
        do {
            let link = try await client.createSharedLink(
                CreateSharedLinkRequest(
                    type: "ALBUM",
                    albumId: album.id,
                    description: album.albumName
                )
            )
            let url = client.publicShareURL(for: link)
            UIPasteboard.general.string = url.absoluteString
            Haptics.success()
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Album share link copied", icon: "link")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}

struct CreateAlbumSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var description = ""
    @State private var isCreating = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Album Name", text: $name)
                    TextField("Description (optional)", text: $description, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle("New Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCreating ? "Creating…" : "Create") {
                        Task { await create() }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreating)
                }
            }
        }
    }

    private func create() async {
        guard let client = appState.activeClient else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await client.createAlbum(
                CreateAlbumRequest(albumName: trimmed, description: desc.isEmpty ? nil : desc)
            )
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Created \"\(trimmed)\"")
            dismiss()
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }
}
