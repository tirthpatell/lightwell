import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

enum AlbumFilterTab: String, CaseIterable, Identifiable {
    case all = "All"
    case owned = "My Albums"
    case shared = "Shared"

    var id: String { rawValue }
}

struct AlbumsView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedTab: AlbumFilterTab = .all
    @State private var showCreateAlbum = false
    @State private var albumToRename: Album?
    @State private var renameText = ""
    @State private var albumToDelete: Album?

    private let columns = [
        GridItem(.adaptive(minimum: 158, maximum: 220), spacing: 16)
    ]

    private var filteredAlbums: [Album] {
        let userID = appState.activeAccount?.userID
        switch selectedTab {
        case .all:
            return appState.albums
        case .owned:
            return appState.albums.filter { album in
                guard let userID, let users = album.albumUsers, !users.isEmpty else { return true }
                return users.contains(where: { $0.user.id == userID && $0.role == "owner" })
            }
        case .shared:
            return appState.albums.filter { ($0.shared ?? false) || (($0.albumUsers?.count ?? 0) > 1) || ($0.hasSharedLink ?? false) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !appState.albums.isEmpty {
                Picker("Album Filter", selection: $selectedTab) {
                    ForEach(AlbumFilterTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .onChange(of: selectedTab) { _, _ in
                    Haptics.selection()
                }
            }

            if filteredAlbums.isEmpty {
                ContentUnavailableView {
                    Label(selectedTab == .shared ? "No Shared Albums" : "No Albums", systemImage: "rectangle.stack")
                } description: {
                    Text(
                        selectedTab == .shared
                            ? "Albums you share with others or that are shared with you will appear here."
                            : "Create an album to group your photos and videos."
                    )
                } actions: {
                    if selectedTab != .shared {
                        Button("New Album") { showCreateAlbum = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(filteredAlbums) { album in
                            NavigationLink {
                                AlbumDetailScreen(album: album)
                            } label: {
                                AlbumCardView(
                                    album: album,
                                    width: nil,
                                    isPinnedOffline: appState.offlineAlbums.isPinned(album.id)
                                )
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
        .background(Color(.systemGroupedBackground))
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
            Button("Cancel", role: .cancel) {
                albumToDelete = nil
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
            Haptics.success()
            await appState.refreshCounts()
            appState.showToast("Album renamed")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
        albumToRename = nil
    }

    private func delete(album: Album) async {
        guard let client = appState.activeClient else { return }
        Haptics.warning()
        do {
            try await client.deleteAlbum(id: album.id)
            await appState.refreshCounts()
            appState.showToast("Album deleted", icon: "trash.fill")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
        albumToDelete = nil
    }
}

struct AlbumCardView: View {
    let album: Album
    let width: CGFloat?
    var isPinnedOffline: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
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

                if isPinnedOffline {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(7)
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
    @State private var showCollaboratorsSheet = false
    @State private var isCreatingLink = false

    var body: some View {
        VStack(spacing: 0) {
            if let progress = appState.offlineAlbums.downloadingProgress[album.id] {
                HStack(spacing: 10) {
                    ProgressView(value: progress)
                    Text("Caching Offline \(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
            }

            TimelineScreen(
                title: album.albumName,
                filter: .album(id: album.id),
                emptyIcon: "photo.stack",
                emptyTitle: "Empty Album",
                emptyMessage: "Select photos in your timeline to add them to this album."
            )
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    showActivitySheet = true
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right")
                }
                .accessibilityLabel("Album Activity")

                Menu {
                    Button {
                        Haptics.selection()
                        showCollaboratorsSheet = true
                    } label: {
                        Label("Collaborators", systemImage: "person.2")
                    }

                    Button {
                        Task { await shareAlbumLink() }
                    } label: {
                        Label("Copy Public Share Link", systemImage: "link")
                    }
                    .disabled(isCreatingLink)

                    Divider()

                    if appState.offlineAlbums.isPinned(album.id) {
                        Button {
                            Haptics.selection()
                            Task { await appState.offlineAlbums.unpinAlbum(album.id, imagePipeline: appState.imagePipeline) }
                            appState.showToast("Removed offline pin", icon: "arrow.down.circle")
                        } label: {
                            Label("Remove Offline Pin", systemImage: "xmark.circle")
                        }
                    } else {
                        Button {
                            Task { await pinAlbumOffline() }
                        } label: {
                            Label("Keep Available Offline", systemImage: "arrow.down.circle")
                        }
                        .disabled(appState.offlineAlbums.isDownloading(album.id))
                    }
                } label: {
                    Image(systemName: "person.crop.circle.badge.plus")
                }
                .accessibilityLabel("Share and Offline Options")
            }
        }
        .task(id: album.assetCount) {
            if appState.offlineAlbums.needsUpdate(album) { await pinAlbumOffline(isUpdate: true) }
        }
        .sheet(isPresented: $showActivitySheet) {
            AlbumActivitySheet(album: album)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCollaboratorsSheet) {
            AlbumCollaboratorsSheet(album: album)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func shareAlbumLink() async {
        guard let client = appState.activeClient else { return }
        isCreatingLink = true
        defer { isCreatingLink = false }
        do {
            // One link per album is enough; every new one would have to be revoked separately.
            let existing = try await client.fetchSharedLinks().first {
                $0.album?.id == album.id && $0.expiresAt == nil && !$0.allowUpload
            }
            let link: SharedLink
            if let existing {
                link = existing
            } else {
                link = try await client.createSharedLink(
                    CreateSharedLinkRequest(type: "ALBUM", albumId: album.id, description: album.albumName)
                )
                Task { await appState.refreshActiveAccountMetadata() }
            }
            UIPasteboard.general.string = appState.publicShareURL(for: link)?.absoluteString
            Haptics.success()
            appState.showToast("Album share link copied", icon: "link")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func pinAlbumOffline(isUpdate: Bool = false) async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        if !isUpdate { Haptics.lightImpact() }
        do {
            let count = try await appState.offlineAlbums.pinAlbum(
                albumID: album.id,
                accountID: account.id,
                client: client,
                imagePipeline: appState.imagePipeline,
                timelineCache: appState.timelineCache
            )
            guard !isUpdate else { return }
            Haptics.success()
            appState.showToast("\(count) items available offline", icon: "arrow.down.circle.fill")
        } catch {
            guard !isUpdate else { return }
            Haptics.error()
            appState.showError(error)
        }
    }
}

struct AlbumCollaboratorsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let album: Album

    @State private var currentAlbum: Album
    @State private var serverUsers: [UserProfile] = []
    @State private var selectedRole: AlbumUserRole = .editor
    @State private var isLoading = true

    init(album: Album) {
        self.album = album
        _currentAlbum = State(initialValue: album)
    }

    private var memberIDs: Set<String> {
        Set((currentAlbum.albumUsers ?? []).map(\.user.id))
    }

    private var invitableUsers: [UserProfile] {
        serverUsers.filter { !memberIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Members") {
                    ForEach(currentAlbum.albumUsers ?? [], id: \.user.id) { member in
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color.accentColor.opacity(0.18))
                                    .frame(width: 34, height: 34)
                                Text(String(member.user.displayName.prefix(1)).uppercased())
                                    .font(.subheadline.bold())
                                    .foregroundStyle(Color.accentColor)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(member.user.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text(member.user.email)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if member.role == "owner" {
                                Text("Owner")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            } else {
                                Menu(member.role.capitalized) {
                                    Button("Editor") { Task { await changeRole(userID: member.user.id, role: .editor) } }
                                    Button("Viewer") { Task { await changeRole(userID: member.user.id, role: .viewer) } }
                                    Divider()
                                    Button("Remove", role: .destructive) { Task { await removeMember(userID: member.user.id) } }
                                }
                                .font(.caption.weight(.semibold))
                            }
                        }
                    }
                }

                Section {
                    if isLoading {
                        ProgressView()
                    } else if invitableUsers.isEmpty {
                        Text("All server users are already in this album.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Invite as", selection: $selectedRole) {
                            Text("Editor").tag(AlbumUserRole.editor)
                            Text("Viewer").tag(AlbumUserRole.viewer)
                        }
                        .pickerStyle(.segmented)

                        ForEach(invitableUsers) { user in
                            Button {
                                Task { await invite(user: user) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(user.displayName)
                                            .foregroundStyle(.primary)
                                        Text(user.email)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Add People from Server")
                }
            }
            .navigationTitle("Collaborators")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await load()
            }
        }
    }

    private func load() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        async let albTask = try? client.fetchAlbum(id: album.id)
        async let usersTask = try? client.fetchUsers()
        if let fresh = await albTask { currentAlbum = fresh }
        if let users = await usersTask { serverUsers = users }
    }

    private func invite(user: UserProfile) async {
        guard let client = appState.activeClient else { return }
        do {
            let updated = try await client.addUsersToAlbum(
                albumID: album.id,
                users: [AddAlbumUserItem(userId: user.id, role: selectedRole)]
            )
            currentAlbum = updated
            Haptics.success()
            await appState.refreshCounts()
            appState.showToast("Added \(user.displayName)", icon: "person.badge.plus")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func changeRole(userID: String, role: AlbumUserRole) async {
        guard let client = appState.activeClient else { return }
        do {
            try await client.updateAlbumUserRole(albumID: album.id, userID: userID, role: role)
            if let fresh = try? await client.fetchAlbum(id: album.id) { currentAlbum = fresh }
            Haptics.selection()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func removeMember(userID: String) async {
        guard let client = appState.activeClient else { return }
        Haptics.warning()
        do {
            try await client.removeUserFromAlbum(albumID: album.id, userID: userID)
            if let fresh = try? await client.fetchAlbum(id: album.id) { currentAlbum = fresh }
            await appState.refreshActiveAccountMetadata()
        } catch {
            Haptics.error()
            appState.showError(error)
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
            Haptics.success()
            await appState.refreshCounts()
            appState.showToast("Created \"\(trimmed)\"")
            dismiss()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}
