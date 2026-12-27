import LightwellApple
import LightwellCore
import SwiftUI

/// Reusable timeline screen powering Main Photos, Albums, Favorites, People, Archive, and Trash.
struct TimelineScreen: View {
    @Environment(AppState.self) private var appState

    let title: String
    let filter: TimelineFilter
    var showsAccountButton: Bool = false
    var emptyIcon: String = "photo.on.rectangle.angled"
    var emptyTitle: String = "No Photos"
    var emptyMessage: String = "Photos and videos from your Immich server will appear here."

    @State private var model: TimelineModel
    @State private var albumPick: AlbumPick?
    @State private var question: Question?
    @State private var isAsking = false
    @State private var isWorking = false

    init(
        title: String,
        filter: TimelineFilter,
        showsAccountButton: Bool = false,
        emptyIcon: String = "photo.on.rectangle.angled",
        emptyTitle: String = "No Photos",
        emptyMessage: String = "Photos and videos from your Immich server will appear here."
    ) {
        self.title = title
        self.filter = filter
        self.showsAccountButton = showsAccountButton
        self.emptyIcon = emptyIcon
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        _model = State(initialValue: TimelineModel(filter: filter))
    }

    /// Includes the address: `activeClient` changes when the phone leaves or joins the home network.
    private var reloadID: [String?] {
        [
            appState.activeAccount?.id.uuidString,
            appState.accountStore.resolvedActiveURL?.absoluteString,
            appState.timelineReloadToken.uuidString,
            filter.cacheKey,
        ]
    }

    private var selectionCountTitle: String {
        model.selectedItems.isEmpty ? "Select Items" : "\(model.selectedItems.count) Selected"
    }

    var body: some View {
        contentView
        .navigationTitle(model.isSelecting ? selectionCountTitle : title)
        .navigationBarTitleDisplayMode(model.isSelecting ? .inline : .large)
        .toolbar(model.isSelecting ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if model.isSelecting {
                selectionToolbar
            } else {
                browsingToolbar
            }
        }
        .task(id: reloadID) {
            await model.bind(
                accountID: appState.activeAccount?.id,
                client: appState.activeClient,
                cache: appState.timelineCache,
                filter: filter
            )
        }
        .onChange(of: appState.lastChange) { _, change in
            if let change { model.apply(change) }
        }
        .onChange(of: model.hasLostElevation) { _, isLost in
            if isLost { appState.lockLockedFolder() }
        }
        .sheet(item: $albumPick) { pick in
            AddToAlbumPickerSheet(assetIDs: pick.assetIDs) { model.clearSelection() }
        }
        .confirmationDialog(
            question?.title ?? "",
            isPresented: $isAsking,
            titleVisibility: .visible,
            presenting: question
        ) { question in
            ForEach(question.choices) { choice in
                Button(choice.title, role: choice.role, action: choice.action)
            }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(question.message)
        }
    }

    // MARK: - Toolbars

    @ToolbarContentBuilder
    private var browsingToolbar: some ToolbarContent {
        if showsAccountButton {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Select") {
                    withAnimation(.snappy) { model.isSelecting = true }
                }
                .disabled(model.buckets.isEmpty)

                accountAvatarButton
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !model.buckets.isEmpty {
                        Button {
                            withAnimation(.snappy) { model.isSelecting = true }
                        } label: {
                            Label("Select", systemImage: "checkmark.circle")
                        }
                        if filter == .trash {
                            Button(role: .destructive) {
                                askToEmptyTrash()
                            } label: {
                                Label("Empty Trash", systemImage: "trash.slash")
                            }
                        }
                    }
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Cancel") {
                withAnimation(.snappy) { model.clearSelection() }
            }
        }

        ToolbarItemGroup(placement: .bottomBar) {
            let selected = model.selectedItems
            let own = selected.filter { appState.isOwn($0.ownerID) }

            switch filter {
            case .trash:
                Button("Restore", systemImage: "arrow.uturn.backward") {
                    request(.restored, on: selected)
                }
                .labelStyle(.titleAndIcon)
                .disabled(isWorking || selected.isEmpty)
            case .locked:
                Button("Remove from Locked Folder", systemImage: "lock.open") {
                    request(.visibility(.timeline), on: selected)
                }
                .labelStyle(.titleAndIcon)
                .disabled(isWorking || selected.isEmpty)
            default:
                libraryButtons(selected: selected, own: own)
            }

            Spacer()

            Button(canRemoveFromAlbum ? "Remove or Delete" : "Delete", systemImage: "trash", role: .destructive) {
                if canRemoveFromAlbum {
                    askToRemoveFromAlbum(selected, deletable: own)
                } else {
                    request(deletion, on: own, leftOut: selected.count - own.count)
                }
            }
            .disabled(isWorking || (canRemoveFromAlbum ? selected.isEmpty : own.isEmpty))
        }
    }

    @ViewBuilder
    private func libraryButtons(selected: [TimelineItem], own: [TimelineItem]) -> some View {
        let leftOut = selected.count - own.count
        let unfavorites = own.isEmpty ? filter == .favorites : own.allSatisfy(\.isFavorite)
        let unarchives = own.isEmpty ? filter == .archive : own.allSatisfy { $0.visibility == .archive }

        Button(
            unfavorites ? "Remove from Favorites" : "Favorite",
            systemImage: unfavorites ? "heart.slash" : "heart"
        ) {
            request(.favorite(!unfavorites), on: own, leftOut: leftOut)
        }
        .disabled(isWorking || own.isEmpty)

        Spacer()

        Button("Add to Album", systemImage: "rectangle.stack.badge.plus") {
            albumPick = AlbumPick(assetIDs: selected.map(\.id))
        }
        .disabled(isWorking || selected.isEmpty)

        Spacer()

        Button("Stack Selected", systemImage: "square.stack.3d.up") {
            stack(own, leftOut: leftOut)
        }
        .disabled(isWorking || own.count < 2)

        Spacer()

        Button(
            unarchives ? "Unarchive" : "Archive",
            systemImage: unarchives ? "tray.and.arrow.up" : "archivebox"
        ) {
            request(.visibility(unarchives ? .timeline : .archive), on: own, leftOut: leftOut)
        }
        .disabled(isWorking || own.isEmpty)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentView: some View {
        if let account = appState.activeAccount, let client = appState.activeClient {
            if !model.buckets.isEmpty {
                TimelineCollectionView(
                    model: model,
                    accountID: account.id,
                    client: client,
                    imagePipeline: appState.imagePipeline,
                    revision: model.revision,
                    loadCount: model.loadCount,
                    isSelecting: model.isSelecting,
                    selectedIDs: model.selectedIDs,
                    onSelectItem: { timeBucket, item in
                        if let viewer = model.viewerContext(
                            startingAt: timeBucket,
                            item: item,
                            isCurrentAccount: { appState.activeAccount?.id == account.id }
                        ) {
                            appState.activeViewer = viewer
                        }
                    },
                    onToggleSelection: { model.toggleSelection(of: $0) },
                    menuActions: { menuActions(for: $0) },
                    onRefresh: {
                        await refresh()
                        Task { await appState.refreshActiveAccountMetadata() }
                    }
                )
                .ignoresSafeArea(edges: .bottom)
            } else if let error = model.errorMessage {
                ContentUnavailableView {
                    Label("Unable to Load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") {
                        Task { await model.load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if model.hasLoaded {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: emptyIcon)
                } description: {
                    Text(emptyMessage)
                } actions: {
                    if showsAccountButton {
                        Button("Upload Photos") {
                            appState.isUploadSheetPresented = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ProgressView("Loading Library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let account = appState.activeAccount {
            ContentUnavailableView {
                Label("Sign In Required", systemImage: "key.slash")
            } description: {
                Text("Your saved credentials for \(account.hostDisplayName) are no longer available. Sign in again to reconnect.")
            } actions: {
                Button("Sign In Again") {
                    appState.isAddServerSheetPresented = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var accountAvatarButton: some View {
        Button {
            appState.isAccountSheetPresented = true
        } label: {
            ZStack {
                Circle()
                    .fill(Color.accentColor.gradient)
                    .frame(width: 32, height: 32)
                Text(appState.activeAccount?.initials ?? "?")
                    .font(.caption.bold())
                    .foregroundStyle(.white)

                if let progress = appState.activeBackupProgress {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 36, height: 36)
                        .animation(.smooth, value: progress)
                }
            }
        }
        .accessibilityLabel("Account and Settings")
    }

    /// A refresh the user asked for says when it failed. Without photos the screen itself shows the error.
    private func refresh() async {
        if let error = await model.load(), !model.buckets.isEmpty { report(error) }
    }

    // MARK: - What the user may do

    /// Trash cannot hold locked photos: the server would hide them there and still erase them later.
    private var deletion: LibraryChange.Kind {
        filter == .trash || filter == .locked || !appState.isTrashEnabled ? .deleted : .trashed
    }

    private var canRemoveFromAlbum: Bool {
        guard case .album(let id, _) = filter, let album = appState.albums.first(where: { $0.id == id })
        else { return false }
        return appState.role(in: album) != .viewer
    }

    private func menuActions(for item: TimelineItem) -> [TimelineMenuAction] {
        let delete = TimelineMenuAction(
            title: deletion == .deleted ? "Delete Permanently…" : "Move to Trash",
            systemImage: deletion == .deleted ? "trash.slash" : "trash",
            isDestructive: true
        ) { request(deletion, on: [item]) }

        switch filter {
        case .trash:
            return [
                TimelineMenuAction(title: "Restore", systemImage: "arrow.uturn.backward") {
                    request(.restored, on: [item])
                },
                delete,
            ]
        case .locked:
            return [
                TimelineMenuAction(title: "Remove from Locked Folder", systemImage: "lock.open") {
                    request(.visibility(.timeline), on: [item])
                },
                delete,
            ]
        default:
            let isOwn = appState.isOwn(item.ownerID)
            var actions: [TimelineMenuAction] = []
            if isOwn {
                actions.append(TimelineMenuAction(
                    title: item.isFavorite ? "Remove from Favorites" : "Favorite",
                    systemImage: item.isFavorite ? "heart.slash" : "heart"
                ) { request(.favorite(!item.isFavorite), on: [item]) })
            }
            actions.append(TimelineMenuAction(title: "Add to Album", systemImage: "rectangle.stack.badge.plus") {
                albumPick = AlbumPick(assetIDs: [item.id])
            })
            if isOwn {
                let isArchived = item.visibility == .archive
                actions.append(TimelineMenuAction(
                    title: isArchived ? "Unarchive" : "Archive",
                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
                ) { request(.visibility(isArchived ? .timeline : .archive), on: [item]) })
            }
            if canRemoveFromAlbum {
                actions.append(TimelineMenuAction(
                    title: "Remove from Album",
                    systemImage: "rectangle.stack.badge.minus"
                ) { askToRemoveFromAlbum([item], deletable: []) })
            }
            if isOwn { actions.append(delete) }
            return actions
        }
    }

    // MARK: - Questions

    /// The server marks stacks in the main timeline only. In the Trash and the Locked Folder nothing else gets hidden.
    private var knowsStacks: Bool {
        [.timeline, .timelineWithPartners, .trash, .locked].contains(filter)
    }

    /// Asks first where something gets lost, and which photos are meant when a stack is involved.
    private func request(
        _ kind: LibraryChange.Kind,
        on items: [TimelineItem],
        leftOut: Int = 0,
        hasCheckedStacks: Bool = false
    ) {
        guard !items.isEmpty else { return }
        let count = items.count
        let these = count == 1 ? "" : " \(counted(count, "Item"))"
        var title = ""
        var button = ""
        var message: [String] = []

        switch kind {
        case .trashed:
            title = "Move\(these) to Trash?"
            button = "Move to Trash"
            message.append("You can restore from Trash until your server empties it.")
        case .deleted:
            title = "Delete\(these) Permanently?"
            button = "Delete Permanently"
            message.append("This deletes from your Immich server and can’t be undone.")
            if filter != .trash, !appState.isTrashEnabled { message.append("Trash is turned off on your server.") }
        case .visibility(.timeline) where filter == .locked:
            title = "Remove\(these) from Locked Folder?"
            button = "Remove from Locked Folder"
            message.append("Visible in your timeline again, without a PIN.")
        case .visibility(.archive):
            title = "Archive\(these)?"
            button = "Archive"
        default:
            break
        }

        if hidesPhotos(kind), !knowsStacks, !hasCheckedStacks {
            run { client in
                let checked = try await StackActions.addingStacks(to: items, client: client)
                return { request(kind, on: checked, leftOut: leftOut, hasCheckedStacks: true) }
            }
            return
        }
        let stacks = hidesPhotos(kind) ? items.filter { $0.stackCount > 1 && $0.stackID != nil } : []
        guard !message.isEmpty || !stacks.isEmpty else {
            perform(kind, on: items, leftOut: leftOut)
            return
        }

        if leftOut > 0 {
            message.append("\(counted(leftOut, "item")) of other people \(leftOut == 1 ? "is" : "are") left out.")
        }
        let role: ButtonRole? = hidesPhotos(kind) && kind != .visibility(.archive) ? .destructive : nil
        if stacks.isEmpty {
            ask(title, message, [Choice(title: button, role: role) { perform(kind, on: items, leftOut: leftOut) }])
        } else {
            let total = stacks.reduce(count) { $0 + $1.stackCount - 1 }
            message.append(
                count == 1
                    ? "This is the cover of a stack. Its other photos can stay in your timeline."
                    : "The selection includes stacks. Their other photos can stay in your timeline."
            )
            ask(title, message, [
                Choice(title: count == 1 ? "Only This Photo" : "Only the \(count) Selected", role: role) {
                    perform(kind, on: items, leftOut: leftOut)
                },
                Choice(title: count == 1 ? "All \(total) Photos" : "All \(total), Including Stacks", role: role) {
                    perform(kind, on: items, wholeStacks: true, leftOut: leftOut)
                },
            ])
        }
    }

    /// Offers deleting as well when the trash button brought us here: `deletable` are the user's own ones.
    private func askToRemoveFromAlbum(_ items: [TimelineItem], deletable: [TimelineItem]) {
        guard !items.isEmpty else { return }
        var choices = [Choice(title: "Remove from Album", role: nil) { removeFromAlbum(items) }]
        var message = ["Photos removed from this album stay in the library."]
        if !deletable.isEmpty {
            let leftOut = items.count - deletable.count
            let kind = deletion
            choices.append(Choice(title: kind == .deleted ? "Delete Permanently" : "Move to Trash", role: .destructive) {
                perform(kind, on: deletable, leftOut: leftOut)
            })
            message.append(
                kind == .deleted
                    ? "Deleting takes them out of the library. It can’t be undone: Trash is turned off on your server."
                    : "Moving them to Trash takes them out of the library and all albums."
            )
            if leftOut > 0 { message.append("Only your own photos (\(deletable.count)) can be deleted.") }
        }
        let these = items.count == 1 ? "" : " \(counted(items.count, "Item"))"
        ask(deletable.isEmpty ? "Remove\(these) from Album?" : "Remove or Delete\(these)?", message, choices)
    }

    private func askToEmptyTrash() {
        ask("Empty Trash?", ["Everything in Trash will be deleted from your Immich server. This can’t be undone."], [
            Choice(title: "Empty Trash", role: .destructive) { emptyTrash() },
        ])
    }

    private func ask(_ title: String, _ message: [String], _ choices: [Choice]) {
        question = Question(title: title, message: message.joined(separator: " "), choices: choices)
        isAsking = true
    }

    // MARK: - Changes

    private func hidesPhotos(_ kind: LibraryChange.Kind) -> Bool {
        LibraryChange(kind: kind, assetIDs: []).removesFromLibrary
    }

    private func perform(
        _ kind: LibraryChange.Kind,
        on items: [TimelineItem],
        wholeStacks: Bool = false,
        leftOut: Int
    ) {
        if case .favorite(let isAdded) = kind { Haptics.favorite(added: isAdded) } else { Haptics.lightImpact() }
        run { client in
            var ids = items.map(\.id)
            if hidesPhotos(kind) {
                for item in items where item.stackCount > 1 {
                    guard let stackID = item.stackID else { continue }
                    if wholeStacks {
                        ids += try await StackActions.memberIDs(of: stackID, client: client).filter { $0 != item.id }
                    } else {
                        try await StackActions.handOverCover(of: stackID, from: item.id, client: client)
                    }
                }
            }
            switch kind {
            case .trashed: try await client.deleteAssets(ids: ids)
            case .deleted: try await client.deleteAssets(ids: ids, force: true)
            case .restored: _ = try await client.restoreAssets(ids: ids)
            case .visibility(let visibility):
                try await client.updateAssets(BulkUpdateAssetsRequest(ids: ids, visibility: visibility))
            case .favorite(let isFavorite): try await model.setFavorite(isFavorite, for: ids, client: client)
            case .edited: break
            }
            let changed = ids
            return {
                model.clearSelection()
                appState.libraryChanged(kind, assetIDs: changed)
                let (message, icon) = success(kind, count: changed.count)
                appState.showToast(message + Self.note(leftOut: leftOut), icon: icon)
            }
        }
    }

    private func success(_ kind: LibraryChange.Kind, count: Int) -> (message: String, icon: String) {
        let these = count == 1 ? "" : " \(counted(count, "item"))"
        return switch kind {
        case .trashed: ("Moved\(these) to Trash", "trash.fill")
        case .deleted: ("Deleted\(these) permanently", "trash.fill")
        case .restored: ("Restored\(these)", "arrow.uturn.backward")
        case .favorite(true): ("Added\(these) to Favorites", "heart.fill")
        case .favorite(false): ("Removed\(these) from Favorites", "heart.slash")
        case .visibility(.archive): ("Archived\(these)", "archivebox.fill")
        case .visibility: filter == .locked
            ? ("Removed\(these) from Locked Folder", "lock.open.fill")
            : ("Unarchived\(these)", "tray.and.arrow.up.fill")
        case .edited: ("Saved", "checkmark.circle.fill")
        }
    }

    private static func note(leftOut: Int) -> String {
        guard leftOut > 0 else { return "" }
        return ". \(counted(leftOut, "item")) of other people \(leftOut == 1 ? "was" : "were") left out"
    }

    private func stack(_ items: [TimelineItem], leftOut: Int) {
        run { client in
            // The server makes the first one the cover.
            _ = try await client.createStack(assetIDs: items.map(\.id))
            return {
                Haptics.success()
                model.clearSelection()
                appState.notifyLibraryChanged()
                appState.showToast(
                    "Stacked \(counted(items.count, "photo")), the first one selected on top" + Self.note(leftOut: leftOut),
                    icon: "square.stack.fill"
                )
            }
        }
    }

    private func removeFromAlbum(_ items: [TimelineItem]) {
        guard case .album(let albumID, _) = filter else { return }
        run { client in
            let results = try await client.removeAssetsFromAlbum(albumID: albumID, assetIDs: items.map(\.id))
            // "not_found": somebody else has already taken it out.
            let removed = results.filter { $0.success || $0.error == "not_found" }.map(\.id)
            let refused = results.count - removed.count
            return {
                if !removed.isEmpty {
                    model.remove(Set(removed))
                    model.clearSelection()
                    appState.notifyLibraryChanged()
                }
                guard refused > 0 else {
                    let these = removed.count == 1 ? "" : " \(counted(removed.count, "item"))"
                    appState.showToast("Removed\(these) from the album, still in the library")
                    return
                }
                Haptics.error()
                let start = removed.isEmpty ? "" : "Removed \(counted(removed.count, "item")). "
                appState.showToast(
                    start + "Only the album’s owner can remove \(counted(refused, "item")) of other people",
                    icon: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private func emptyTrash() {
        run { client in
            let ids = model.loadedIDs
            let count = try await client.emptyTrash().count
            return {
                if ids.isEmpty {
                    appState.notifyLibraryChanged()
                } else {
                    appState.libraryChanged(.deleted, assetIDs: ids)
                }
                appState.showToast(count > 0 ? "Deleted \(counted(count, "item")) permanently" : "Trash emptied", icon: "trash.fill")
            }
        }
    }

    /// Runs a request; what it returns updates the screens, unless the account was switched meanwhile.
    private func run(_ request: @escaping @MainActor (ImmichClient) async throws -> (@MainActor () -> Void)) {
        guard let client = appState.activeClient else { return }
        let accountID = appState.activeAccount?.id
        isWorking = true
        Task {
            do {
                let finish = try await request(client)
                // Before `finish`: it may start the next request.
                isWorking = false
                if appState.activeAccount?.id == accountID { finish() }
            } catch {
                isWorking = false
                guard appState.activeAccount?.id == accountID else { return }
                Haptics.error()
                report(error)
            }
        }
    }

    private func report(_ error: any Error) {
        if filter == .locked, TimelineModel.isLostElevation(error) {
            appState.lockLockedFolder()
            appState.showToast("The Locked Folder has locked itself. Enter your PIN again.", icon: "lock.fill")
        } else {
            appState.showError(error)
        }
    }
}

private struct AlbumPick: Identifiable {
    let id = UUID()
    let assetIDs: [String]
}

private struct Question {
    let title: String
    let message: String
    let choices: [Choice]
}

private struct Choice: Identifiable {
    let title: String
    let role: ButtonRole?
    let action: @MainActor () -> Void

    var id: String { title }
}

/// An entry of the grid's long-press menu.
struct TimelineMenuAction {
    let title: String
    let systemImage: String
    var isDestructive = false
    let perform: @MainActor () -> Void
}

/// Reusable sheet to add one or more assets to an existing or newly created album.
struct AddToAlbumPickerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let assetIDs: [String]
    var onComplete: () -> Void = {}

    @State private var newAlbumName = ""
    @State private var isWorking = false

    /// Viewers of a shared album may not add to it.
    private var albums: [Album] {
        appState.albums.filter { appState.role(in: $0) != .viewer }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("New Album") {
                    HStack {
                        TextField("Album name", text: $newAlbumName)
                        Button("Create") {
                            Task { await createAndAdd() }
                        }
                        .disabled(newAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                    }
                }

                if albums.isEmpty {
                    ListPlaceholder(list: .albums) { EmptyView() }
                        .listRowBackground(Color.clear)
                } else {
                    Section("Existing Albums") {
                        ForEach(albums) { album in
                            Button {
                                Task { await add(to: album) }
                            } label: {
                                HStack(spacing: 12) {
                                    if let cover = album.albumThumbnailAssetId {
                                        AsyncAssetImage(
                                            resourceID: cover,
                                            variant: .thumbnail,
                                            thumbhash: nil,
                                            maxPixelSize: 160
                                        )
                                        .frame(width: 44, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    } else {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color(.secondarySystemFill))
                                            .frame(width: 44, height: 44)
                                            .overlay(Image(systemName: "rectangle.stack").foregroundStyle(.secondary))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.albumName)
                                            .foregroundStyle(.primary)
                                        Text(counted(album.assetCount, "item"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(isWorking)
                        }
                    }
                }
            }
            .navigationTitle("Add to Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func add(to album: Album) async {
        guard let client = appState.activeClient else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let outcome = BulkOutcome(try await client.addAssetsToAlbum(albumID: album.id, assetIDs: assetIDs))
            guard outcome.succeeded + outcome.alreadyThere > 0 else {
                refused("Your server refused to add \(assetIDs.count == 1 ? "this photo" : "these photos"). Photos of other people or from the Locked Folder can’t always be added.")
                return
            }
            if outcome.succeeded == 0, outcome.refused == 0 {
                appState.showToast("Already in \(album.albumName)", icon: "info.circle.fill")
            } else {
                var parts: [String] = []
                if outcome.succeeded > 0 {
                    let these = assetIDs.count == 1 ? "" : " \(counted(outcome.succeeded, "item"))"
                    parts.append("Added\(these) to \(album.albumName)")
                }
                if outcome.alreadyThere > 0 { parts.append("\(outcome.alreadyThere.formatted()) already there") }
                if outcome.refused > 0 { parts.append("\(outcome.refused.formatted()) refused by your server") }
                appState.showToast(
                    parts.joined(separator: ", "),
                    icon: outcome.refused > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                )
            }
            finish()
        } catch {
            appState.showError(error)
        }
    }

    private func createAndAdd() async {
        guard let client = appState.activeClient else { return }
        let name = newAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let album = try await client.createAlbum(CreateAlbumRequest(albumName: name, assetIds: assetIDs))
            // The server leaves out photos it refuses without saying so.
            if album.assetCount >= assetIDs.count {
                appState.showToast("Created “\(name)” with \(counted(album.assetCount, "item"))")
            } else if album.assetCount > 0 {
                refused("Created “\(name)” with \(album.assetCount.formatted()) of \(counted(assetIDs.count, "item")). Your server refused the others.")
            } else {
                refused("Created “\(name)”, but it is empty: your server refused to add the photos.")
            }
            finish()
        } catch {
            appState.showError(error)
        }
    }

    private func refused(_ message: String) {
        Haptics.error()
        appState.showToast(message, icon: "exclamationmark.triangle.fill")
    }

    private func finish() {
        Task { await appState.refreshCounts() }
        onComplete()
        dismiss()
    }
}
