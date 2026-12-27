import LightwellApple
import LightwellCore
import SwiftUI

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
    @State private var albumToRemove: Album?

    private let columns = [
        GridItem(.adaptive(minimum: 158, maximum: 220), spacing: 16)
    ]

    private var filteredAlbums: [Album] {
        switch selectedTab {
        case .all:
            return appState.albums
        case .owned:
            return appState.albums.filter { appState.role(in: $0) == .owner }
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

            if appState.albums.isEmpty {
                ListPlaceholder(list: .albums) { noAlbums }
            } else if filteredAlbums.isEmpty {
                noAlbums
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
                            .contextMenu { actions(for: album) }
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
            albumToRemove.map { "\(appState.role(in: $0) == .owner ? "Delete" : "Leave") “\($0.albumName)”?" } ?? "",
            isPresented: Binding(
                get: { albumToRemove != nil },
                set: { if !$0 { albumToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: albumToRemove
        ) { album in
            Button(appState.role(in: album) == .owner ? "Delete Album" : "Leave Album", role: .destructive) {
                Task { await remove(album) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { album in
            Text(removalMessage(for: album))
        }
    }

    private var noAlbums: some View {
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
    }

    @ViewBuilder
    private func actions(for album: Album) -> some View {
        let role = appState.role(in: album)
        if role != .viewer {
            Button {
                renameText = album.albumName
                albumToRename = album
            } label: {
                Label("Rename Album", systemImage: "pencil")
            }
        }
        Button(role: .destructive) {
            albumToRemove = album
        } label: {
            if role == .owner {
                Label("Delete Album", systemImage: "trash")
            } else {
                Label("Leave Album", systemImage: "rectangle.portrait.and.arrow.right")
            }
        }
    }

    private func removalMessage(for album: Album) -> String {
        guard appState.role(in: album) == .owner else { return AppState.leaveAlbumMessage }
        let others = (album.albumUsers?.count ?? 1) - 1
        let photos = "The photos inside will remain in your library."
        return others > 0
            ? "\(photos) \(counted(others, "other person", "other people")) will no longer see this album."
            : photos
    }

    private func rename(album: Album, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client = appState.activeClient else { return }
        do {
            _ = try await client.updateAlbum(id: album.id, payload: UpdateAlbumRequest(albumName: trimmed))
            Haptics.success()
            appState.showToast("Album renamed")
            await appState.refreshCounts()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
        albumToRename = nil
    }

    private func remove(_ album: Album) async {
        let isOwner = appState.role(in: album) == .owner
        Haptics.warning()
        do {
            try await appState.removeAlbum(album)
            appState.showToast(
                isOwner ? "Album deleted" : "You left “\(album.albumName)”",
                icon: isOwner ? "trash.fill" : "checkmark.circle.fill"
            )
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}

extension AppState {
    static let leaveAlbumMessage =
        "The album disappears from your list. Only its owner or an editor can add you again."

    /// Deletes an own album, leaves somebody else's.
    func removeAlbum(_ album: Album) async throws {
        guard let client = activeClient, let account = activeAccount else { throw ImmichError.unauthorized }
        if role(in: album) == .owner {
            try await client.deleteAlbum(id: album.id)
        } else {
            try await client.removeUserFromAlbum(albumID: album.id, userID: account.userID)
        }
        guard activeAccount?.id == account.id else { return }
        albums.removeAll { $0.id == album.id }
        sharedLinks.removeAll { $0.album?.id == album.id }
        await offlineAlbums.unpinAlbum(album.id, imagePipeline: imagePipeline)
        Task { await refreshCounts() }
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
    @Environment(\.dismiss) private var dismiss

    private let openedAlbum: Album

    @State private var showActivitySheet = false
    @State private var showCollaboratorsSheet = false
    @State private var showLinkSheet = false
    @State private var isDescriptionExpanded = false
    @State private var hasLeftAlbum = false
    @State private var photoToOpen: TimelineItem?

    init(album: Album) {
        openedAlbum = album
    }

    /// The current name, count and members, also after a change made while this screen is open.
    private var album: Album {
        appState.albums.first { $0.id == openedAlbum.id } ?? openedAlbum
    }

    /// An offline copy keeps the order it was stored in until it has been downloaded in the new one.
    private var filter: TimelineFilter {
        .album(id: album.id, order: appState.offlineAlbums.storedOrder(of: album.id) ?? album.order ?? .desc)
    }

    private var canEdit: Bool { appState.role(in: album) != .viewer }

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

            if let description = album.description?.trimmingCharacters(in: .whitespacesAndNewlines),
               !description.isEmpty
            {
                Button {
                    withAnimation(.snappy) { isDescriptionExpanded.toggle() }
                } label: {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isDescriptionExpanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            TimelineScreen(
                title: album.albumName,
                filter: filter,
                emptyIcon: "photo.stack",
                emptyTitle: "Empty Album",
                emptyMessage: canEdit
                    ? "Select photos in your timeline to add them to this album."
                    : "Photos that others add to this album will appear here."
            )
            .id(filter)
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
                    shareAndOfflineActions
                } label: {
                    Image(systemName: "person.crop.circle.badge.plus")
                }
                .accessibilityLabel("Share and Offline Options")
            }
        }
        .task(id: album) {
            guard appState.offlineAlbums.needsUpdate(album) else { return }
            // A change during an update restarts this task; the cancelled download has to end first.
            while appState.offlineAlbums.isDownloading(album.id), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            if appState.offlineAlbums.needsUpdate(album) { await pinAlbumOffline(isUpdate: true) }
        }
        // The viewer is presented by the root view, which cannot do that while a sheet is open.
        .sheet(isPresented: $showActivitySheet, onDismiss: { openPhoto() }) {
            AlbumActivitySheet(album: album) { photoToOpen = $0 }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCollaboratorsSheet, onDismiss: { if hasLeftAlbum { dismiss() } }) {
            AlbumCollaboratorsSheet(album: album) { hasLeftAlbum = true }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showLinkSheet) {
            AlbumLinkSheet(album: album)
        }
    }

    @ViewBuilder
    private var shareAndOfflineActions: some View {
        Button {
            Haptics.selection()
            showCollaboratorsSheet = true
        } label: {
            Label("Collaborators", systemImage: "person.2")
        }

        if canEdit {
            Button {
                showLinkSheet = true
            } label: {
                Label("Share Link…", systemImage: "link")
            }
        }

        Divider()

        if appState.offlineAlbums.isPinned(album.id) {
            if appState.offlineAlbums.isIncomplete(album) {
                Button {
                    Task { await pinAlbumOffline() }
                } label: {
                    Label("Finish Download", systemImage: "arrow.down.circle")
                }
                .disabled(appState.offlineAlbums.isDownloading(album.id))
            }
            Button {
                Haptics.selection()
                Task { await appState.offlineAlbums.unpinAlbum(album.id, imagePipeline: appState.imagePipeline) }
                appState.showToast("Offline copy removed", icon: "arrow.down.circle")
            } label: {
                Label("Remove Offline Copy", systemImage: "xmark.circle")
            }
        } else {
            Button {
                Task { await pinAlbumOffline() }
            } label: {
                Label("Keep Available Offline", systemImage: "arrow.down.circle")
            }
            .disabled(appState.offlineAlbums.isDownloading(album.id))
        }
    }

    private func openPhoto() {
        guard let item = photoToOpen else { return }
        photoToOpen = nil
        appState.activeViewer = ViewerPresentation(items: [item], initialIndex: 0)
    }

    private func pinAlbumOffline(isUpdate: Bool = false) async {
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }
        if !isUpdate { Haptics.lightImpact() }
        do {
            let stored = try await appState.offlineAlbums.pinAlbum(
                album,
                accountID: account.id,
                client: client,
                imagePipeline: appState.imagePipeline,
                timelineCache: appState.timelineCache
            )
            guard !isUpdate else { return }
            Haptics.success()
            var message = "\(counted(stored.photos, "photo")) available offline"
            if stored.videos > 0 {
                message += ". \(counted(stored.videos, "video")) still \(stored.videos == 1 ? "needs" : "need") a connection."
            }
            appState.showToast(message, icon: "arrow.down.circle.fill")
        } catch {
            guard !isUpdate, !(error is CancellationError) else { return }
            Haptics.error()
            appState.showError(error)
        }
    }
}

struct AlbumCollaboratorsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let album: Album
    let onLeave: () -> Void

    @State private var currentAlbum: Album
    @State private var serverUsers: [UserProfile] = []
    @State private var selectedRole: AlbumUserRole = .editor
    @State private var isLoading = true
    @State private var usersFailed = false
    @State private var memberToRemove: UserProfile?
    @State private var showLeaveConfirm = false

    init(album: Album, onLeave: @escaping () -> Void) {
        self.album = album
        self.onLeave = onLeave
        _currentAlbum = State(initialValue: album)
    }

    private var role: AlbumUserRole { appState.role(in: currentAlbum) }

    private var invitableUsers: [UserProfile] {
        let memberIDs = Set((currentAlbum.albumUsers ?? []).map(\.user.id))
        return serverUsers.filter { !memberIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Members") {
                    ForEach(currentAlbum.albumUsers ?? [], id: \.user.id) { member in
                        memberRow(member)
                    }
                }

                if role != .viewer { inviteSection }

                if role != .owner {
                    Section {
                        Button("Leave Album", role: .destructive) { showLeaveConfirm = true }
                    }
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
            .confirmationDialog(
                "Remove \(memberToRemove?.displayName ?? "")?",
                isPresented: Binding(
                    get: { memberToRemove != nil },
                    set: { if !$0 { memberToRemove = nil } }
                ),
                titleVisibility: .visible,
                presenting: memberToRemove
            ) { user in
                Button("Remove from Album", role: .destructive) { Task { await removeMember(user) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("They will no longer be able to open this album.")
            }
            .confirmationDialog(
                "Leave “\(currentAlbum.albumName)”?",
                isPresented: $showLeaveConfirm,
                titleVisibility: .visible
            ) {
                Button("Leave Album", role: .destructive) { Task { await leave() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(AppState.leaveAlbumMessage)
            }
        }
    }

    private func memberRow(_ member: AlbumUser) -> some View {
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
            let isMe = member.user.id == appState.activeAccount?.userID
            if role == .viewer || isMe || member.role == AlbumUserRole.owner.rawValue {
                Text(member.role.capitalized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Menu(member.role.capitalized) {
                    Button("Editor") { Task { await changeRole(of: member.user, to: .editor) } }
                    Button("Viewer") { Task { await changeRole(of: member.user, to: .viewer) } }
                    Divider()
                    Button("Remove…", role: .destructive) { memberToRemove = member.user }
                }
                .font(.caption.weight(.semibold))
            }
        }
    }

    private var inviteSection: some View {
        Section("Add People from Server") {
            if isLoading {
                ProgressView()
            } else if usersFailed {
                HStack {
                    Text("The list of people couldn’t be loaded.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Try Again") { Task { await load() } }
                }
            } else if invitableUsers.isEmpty {
                Text("Your server lists nobody else to add. Some servers show the list of accounts only to administrators.")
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
        }
    }

    private func load() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        async let albumTask = try? client.fetchAlbum(id: album.id)
        async let usersTask = try? client.fetchUsers()
        if let fresh = await albumTask { currentAlbum = fresh }
        let users = await usersTask
        usersFailed = users == nil
        if let users { serverUsers = users }
    }

    private func reloadMembers(_ client: ImmichClient) async {
        if let fresh = try? await client.fetchAlbum(id: album.id) { currentAlbum = fresh }
        await appState.refreshCounts()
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
            appState.showToast("Added \(user.displayName)", icon: "person.badge.plus")
            await appState.refreshCounts()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func changeRole(of user: UserProfile, to role: AlbumUserRole) async {
        guard let client = appState.activeClient else { return }
        do {
            try await client.updateAlbumUserRole(albumID: album.id, userID: user.id, role: role)
            Haptics.selection()
            appState.showToast("\(user.displayName) is now \(role == .editor ? "an editor" : "a viewer")")
            await reloadMembers(client)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func removeMember(_ user: UserProfile) async {
        guard let client = appState.activeClient else { return }
        Haptics.warning()
        do {
            try await client.removeUserFromAlbum(albumID: album.id, userID: user.id)
            appState.showToast("Removed \(user.displayName)")
            await reloadMembers(client)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func leave() async {
        Haptics.warning()
        do {
            try await appState.removeAlbum(currentAlbum)
            appState.showToast("You left “\(currentAlbum.albumName)”")
            onLeave()
            dismiss()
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
