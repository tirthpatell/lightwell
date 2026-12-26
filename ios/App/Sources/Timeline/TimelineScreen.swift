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
    @State private var showAddToAlbumSheet = false
    @State private var contextAlbumAssetIDs: [String]?
    @State private var showDeleteConfirm = false
    @State private var showEmptyTrashConfirm = false
    @State private var itemToDeletePermanently: TimelineItem?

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
        ]
    }

    private var selectionCountTitle: String {
        model.selectedIDs.isEmpty ? "Select Items" : "\(model.selectedIDs.count) Selected"
    }

    var body: some View {
        contentView
        .navigationTitle(model.isSelecting ? selectionCountTitle : title)
        .navigationBarTitleDisplayMode(model.isSelecting ? .inline : .large)
        .toolbar(model.isSelecting ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if model.isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") {
                        withAnimation(.snappy) { model.clearSelection() }
                    }
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    let ids = Array(model.selectedIDs)
                    if filter == .trash {
                        Button {
                            Task {
                                do {
                                    try await model.restoreAssets(ids: ids)
                                    model.clearSelection()
                                    appState.notifyLibraryChanged()
                                    appState.showToast("Restored \(ids.count) item\(ids.count == 1 ? "" : "s")")
                                } catch {
                                    appState.showError(error)
                                }
                            }
                        } label: {
                            Label("Restore", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(ids.isEmpty)

                        Spacer()
                    } else {
                        Button {
                            Task {
                                do {
                                    try await model.setFavorite(true, for: ids)
                                    model.clearSelection()
                                    appState.showToast("Added to Favorites")
                                } catch {
                                    appState.showError(error)
                                }
                            }
                        } label: {
                            Image(systemName: "heart")
                        }
                        .disabled(ids.isEmpty)
                        .accessibilityLabel("Favorite")

                        Spacer()

                        Button {
                            showAddToAlbumSheet = true
                        } label: {
                            Image(systemName: "rectangle.stack.badge.plus")
                        }
                        .disabled(ids.isEmpty)
                        .accessibilityLabel("Add to Album")

                        if ids.count >= 2 {
                            Spacer()

                            Button {
                                Task {
                                    guard let client = appState.activeClient else { return }
                                    do {
                                        _ = try await client.createStack(assetIDs: ids)
                                        Haptics.success()
                                        model.clearSelection()
                                        appState.notifyLibraryChanged()
                                        appState.showToast("Stacked \(ids.count) photos", icon: "square.stack.fill")
                                    } catch {
                                        Haptics.error()
                                        appState.showError(error)
                                    }
                                }
                            } label: {
                                Image(systemName: "square.stack.3d.up")
                            }
                            .accessibilityLabel("Stack Selected")
                        }

                        Spacer()

                        Button {
                            Task {
                                do {
                                    let target: AssetVisibility = (filter == .archive) ? .timeline : .archive
                                    try await model.setVisibility(target, for: ids)
                                    model.clearSelection()
                                    appState.notifyLibraryChanged()
                                    appState.showToast(target == .archive ? "Archived" : "Unarchived")
                                } catch {
                                    appState.showError(error)
                                }
                            }
                        } label: {
                            Image(systemName: filter == .archive ? "tray.and.arrow.up" : "archivebox")
                        }
                        .disabled(ids.isEmpty)
                        .accessibilityLabel(filter == .archive ? "Unarchive" : "Archive")

                        Spacer()
                    }

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(ids.isEmpty)
                    .accessibilityLabel("Delete")
                }
            } else {
                if showsAccountButton {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            withAnimation(.snappy) { model.isSelecting = true }
                        } label: {
                            Text("Select")
                        }
                        .disabled(model.totalAssetCount == 0)

                        accountAvatarButton
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if model.totalAssetCount > 0 {
                                Button {
                                    withAnimation(.snappy) { model.isSelecting = true }
                                } label: {
                                    Label("Select", systemImage: "checkmark.circle")
                                }
                            }
                            if filter == .trash, model.totalAssetCount > 0 {
                                Button(role: .destructive) {
                                    showEmptyTrashConfirm = true
                                } label: {
                                    Label("Empty Trash", systemImage: "trash.slash")
                                }
                            }
                            Button {
                                Task { await model.load(forceNetwork: true) }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .task(id: reloadID) {
            await model.bind(
                accountID: appState.activeAccount?.id,
                client: appState.activeClient,
                cache: appState.timelineCache
            )
        }
        .sheet(isPresented: $showAddToAlbumSheet) {
            AddToAlbumPickerSheet(assetIDs: Array(model.selectedIDs)) {
                model.clearSelection()
            }
        }
        .sheet(isPresented: Binding(
            get: { contextAlbumAssetIDs != nil },
            set: { if !$0 { contextAlbumAssetIDs = nil } }
        )) {
            if let ids = contextAlbumAssetIDs {
                AddToAlbumPickerSheet(assetIDs: ids) {
                    contextAlbumAssetIDs = nil
                }
            }
        }
        .confirmationDialog(
            filter == .trash ? "Permanently Delete Selected?" : "Move Selected to Trash?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(
                filter == .trash ? "Delete Permanently" : "Move to Trash",
                role: .destructive
            ) {
                let ids = Array(model.selectedIDs)
                Task {
                    do {
                        try await model.deleteAssets(ids: ids, force: filter == .trash)
                        model.clearSelection()
                        appState.notifyLibraryChanged()
                        appState.showToast(filter == .trash ? "Deleted permanently" : "Moved to Trash")
                    } catch {
                        appState.showError(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete Permanently?",
            isPresented: Binding(
                get: { itemToDeletePermanently != nil },
                set: { if !$0 { itemToDeletePermanently = nil } }
            ),
            titleVisibility: .visible,
            presenting: itemToDeletePermanently
        ) { item in
            Button("Delete Permanently", role: .destructive) {
                Task {
                    do {
                        try await model.deleteAssets(ids: [item.id], force: true)
                        appState.notifyLibraryChanged()
                        appState.showToast("Deleted permanently", icon: "trash.fill")
                    } catch {
                        Haptics.error()
                        appState.showError(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This item will be removed from your Immich server and can’t be restored.")
        }
        .confirmationDialog(
            "Empty Trash?",
            isPresented: $showEmptyTrashConfirm,
            titleVisibility: .visible
        ) {
            Button("Empty Trash", role: .destructive) {
                Task {
                    guard let client = appState.activeClient else { return }
                    do {
                        _ = try await client.emptyTrash()
                        await model.load(forceNetwork: true)
                        appState.notifyLibraryChanged()
                        appState.showToast("Trash emptied")
                    } catch {
                        appState.showError(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All items in Trash will be permanently deleted from your Immich server.")
        }
    }

    @ViewBuilder
    private var contentView: some View {
        if let account = appState.activeAccount, let client = appState.activeClient {
            if model.isLoadingInitial && model.buckets.isEmpty {
                ProgressView("Loading Library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.errorMessage, model.buckets.isEmpty {
                ContentUnavailableView {
                    Label("Unable to Load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") {
                        Task { await model.load(forceNetwork: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if model.buckets.isEmpty {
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
                TimelineCollectionView(
                    model: model,
                    accountID: account.id,
                    client: client,
                    imagePipeline: appState.imagePipeline,
                    revision: model.revision,
                    isSelecting: model.isSelecting,
                    selectedIDs: model.selectedIDs,
                    onSelectItem: { timeBucket, item in
                        if let viewer = model.viewerContext(startingAt: timeBucket, item: item) {
                            appState.activeViewer = viewer
                        }
                    },
                    onToggleSelection: { assetID in
                        model.toggleSelection(for: assetID)
                    },
                    onContextAction: { item, action in
                        handleContextAction(item: item, action: action)
                    },
                    onRefresh: {
                        await model.load(forceNetwork: true)
                        Task { await appState.refreshActiveAccountMetadata() }
                    }
                )
                .ignoresSafeArea(edges: .bottom)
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

    private func handleContextAction(item: TimelineItem, action: TimelineContextAction) {
        switch action {
        case .toggleFavorite:
            let next = !item.isFavorite
            Haptics.favorite(added: next)
            Task {
                do {
                    try await model.setFavorite(next, for: [item.id])
                    appState.showToast(next ? "Added to Favorites" : "Removed from Favorites", icon: next ? "heart.fill" : "heart.slash")
                } catch {
                    Haptics.error()
                    appState.showError(error)
                }
            }
        case .addToAlbum:
            Haptics.selection()
            contextAlbumAssetIDs = [item.id]
        case .toggleArchive:
            Haptics.lightImpact()
            let target: AssetVisibility = item.visibility == .archive ? .timeline : .archive
            Task {
                do {
                    try await model.setVisibility(target, for: [item.id])
                    appState.notifyLibraryChanged()
                    appState.showToast(target == .archive ? "Archived" : "Unarchived", icon: "archivebox.fill")
                } catch {
                    Haptics.error()
                    appState.showError(error)
                }
            }
        case .restore:
            Haptics.lightImpact()
            Task {
                do {
                    try await model.restoreAssets(ids: [item.id])
                    appState.notifyLibraryChanged()
                    appState.showToast("Restored", icon: "arrow.uturn.backward")
                } catch {
                    Haptics.error()
                    appState.showError(error)
                }
            }
        case .deletePermanently:
            Haptics.warning()
            itemToDeletePermanently = item
        case .trash:
            Haptics.warning()
            Task {
                do {
                    try await model.deleteAssets(ids: [item.id])
                    appState.notifyLibraryChanged()
                    appState.showToast("Moved to Trash", icon: "trash.fill")
                } catch {
                    Haptics.error()
                    appState.showError(error)
                }
            }
        }
    }
}

enum TimelineContextAction {
    case toggleFavorite
    case addToAlbum
    case toggleArchive
    case trash
    case restore
    case deletePermanently
}

/// Reusable sheet to add one or more assets to an existing or newly created album.
struct AddToAlbumPickerSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let assetIDs: [String]
    var onComplete: () -> Void = {}

    @State private var newAlbumName = ""
    @State private var isWorking = false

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

                if !appState.albums.isEmpty {
                    Section("Existing Albums") {
                        ForEach(appState.albums) { album in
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
                                        Text("\(album.assetCount) items")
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
            _ = try await client.addAssetsToAlbum(albumID: album.id, assetIDs: assetIDs)
            await appState.refreshCounts()
            appState.showToast("Added to \(album.albumName)")
            onComplete()
            dismiss()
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
            _ = try await client.createAlbum(CreateAlbumRequest(albumName: name, assetIds: assetIDs))
            await appState.refreshCounts()
            appState.showToast("Created \"\(name)\"")
            onComplete()
            dismiss()
        } catch {
            appState.showError(error)
        }
    }
}
