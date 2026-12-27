import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

// MARK: - Album Activity & Comments Sheet

struct AlbumActivitySheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let album: Album
    /// Called with a photo to show once this sheet has closed.
    let onOpenPhoto: (TimelineItem) -> Void

    @State private var activities: [AlbumActivity] = []
    @State private var stats: ActivityStatistics?
    @State private var newComment = ""
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var isSending = false
    @State private var likeBounce = 0

    private var isEnabled: Bool { album.isActivityEnabled != false }

    /// The user's like of the album itself, not of a photo in it.
    private var ownLike: AlbumActivity? {
        activities.first {
            $0.type == .like && $0.assetId == nil && $0.user.id == appState.activeAccount?.userID
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    if let stats {
                        Section {
                            summary(stats)
                        } footer: {
                            if !isEnabled {
                                Text("Comments and likes are turned off for this album.")
                            }
                        }
                    }

                    Section("Activity") {
                        activityRows
                    }
                }

                if isEnabled {
                    Divider()
                    commentField
                }
            }
            .navigationTitle("Album Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await loadActivities()
            }
        }
    }

    private func summary(_ stats: ActivityStatistics) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill")
                Text(counted(stats.likes, "Like"))
            }
            .foregroundStyle(.pink)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()

            HStack(spacing: 5) {
                Image(systemName: "bubble.left.fill")
                Text(counted(stats.comments, "Comment"))
            }
            .foregroundStyle(.secondary)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .fixedSize()

            Spacer(minLength: 4)

            if isEnabled {
                Button {
                    Task { await toggleLike() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: ownLike == nil ? "heart" : "heart.fill")
                        Text(ownLike == nil ? "Like" : "Liked")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.pink)
                    .symbolEffect(.bounce, value: likeBounce)
                }
                .buttonStyle(.bordered)
                .tint(.pink)
                .controlSize(.small)
                .fixedSize()
                .disabled(isSending || isLoading)
                .accessibilityLabel(ownLike == nil ? "Like Album" : "Remove Like")
            }
        }
    }

    @ViewBuilder
    private var activityRows: some View {
        if isLoading && activities.isEmpty {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        } else if let loadError, activities.isEmpty {
            ContentUnavailableView {
                Label("Unable to Load", systemImage: "wifi.exclamationmark")
            } description: {
                Text(loadError)
            } actions: {
                Button("Try Again") { Task { await loadActivities() } }
            }
            .listRowBackground(Color.clear)
        } else if activities.isEmpty {
            ContentUnavailableView(
                "No Activity Yet",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Comments and likes on “\(album.albumName)” will appear here.")
            )
            .listRowBackground(Color.clear)
        } else {
            ForEach(activities) { activity in
                AlbumActivityRow(activity: activity) { assetID in
                    Task { await openPhoto(assetID) }
                }
                .swipeActions(edge: .trailing) {
                    if activity.user.id == appState.activeAccount?.userID {
                        Button("Delete", role: .destructive) {
                            Task { await deleteActivity(activity) }
                        }
                    }
                }
            }
        }
    }

    private var commentField: some View {
        HStack(spacing: 10) {
            TextField("Add a comment…", text: $newComment, axis: .vertical)
                .lineLimit(1...3)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            Button {
                Task { await sendComment() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
            }
            .disabled(!canSend || isSending)
            .accessibilityLabel("Send Comment")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        !newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadActivities() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            async let list = client.fetchActivities(albumID: album.id)
            async let statistics = client.fetchActivityStatistics(albumID: album.id)
            let (loadedActivities, loadedStatistics) = try await (list, statistics)
            activities = loadedActivities
            stats = loadedStatistics
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func openPhoto(_ assetID: String) async {
        guard let client = appState.activeClient else { return }
        do {
            onOpenPhoto(TimelineItem(asset: try await client.fetchAsset(id: assetID)))
            dismiss()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func sendComment() async {
        guard let client = appState.activeClient else { return }
        let trimmed = newComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        do {
            let created = try await client.createActivity(
                CreateActivityRequest(albumId: album.id, type: .comment, comment: trimmed)
            )
            withAnimation(.snappy) {
                activities.append(created)
                newComment = ""
            }
            Haptics.success()
            await refreshStatistics(client)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func toggleLike() async {
        guard let client = appState.activeClient else { return }
        if let ownLike {
            await deleteActivity(ownLike)
            return
        }
        isSending = true
        defer { isSending = false }
        likeBounce += 1
        Haptics.favorite(added: true)
        do {
            let created = try await client.createActivity(
                CreateActivityRequest(albumId: album.id, type: .like)
            )
            // The server returns the existing like when there is one.
            if !activities.contains(where: { $0.id == created.id }) {
                withAnimation(.snappy) { activities.append(created) }
            }
            await refreshStatistics(client)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func deleteActivity(_ activity: AlbumActivity) async {
        guard let client = appState.activeClient else { return }
        isSending = true
        defer { isSending = false }
        Haptics.warning()
        do {
            try await client.deleteActivity(id: activity.id)
            withAnimation(.snappy) {
                activities.removeAll { $0.id == activity.id }
            }
            await refreshStatistics(client)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func refreshStatistics(_ client: ImmichClient) async {
        if let fresh = try? await client.fetchActivityStatistics(albumID: album.id) { stats = fresh }
    }
}

private struct AlbumActivityRow: View {
    let activity: AlbumActivity
    let onOpenPhoto: (String) -> Void

    private var initialLetter: String {
        let first = activity.user.displayName.first.map(String.init) ?? "?"
        return first.uppercased()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: 34, height: 34)
                Text(initialLetter)
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(activity.user.displayName)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let date = activity.createdDate {
                        Text(date, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if activity.type == .like {
                    Label(activity.assetId == nil ? "Liked this album" : "Liked a photo", systemImage: "heart.fill")
                        .font(.subheadline)
                        .foregroundStyle(.pink)
                } else if let text = activity.comment {
                    Text(text)
                        .font(.subheadline)
                }
            }

            if let assetID = activity.assetId {
                Button {
                    onOpenPhoto(assetID)
                } label: {
                    AsyncAssetImage(resourceID: assetID, variant: .thumbnail, thumbhash: nil, maxPixelSize: 160)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Photo")
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Shared Links Manager

struct SharedLinksView: View {
    @Environment(AppState.self) private var appState

    @State private var linkToDelete: SharedLink?

    var body: some View {
        Group {
            if appState.sharedLinks.isEmpty {
                ListPlaceholder(list: .sharedLinks) {
                    ContentUnavailableView(
                        "No Shared Links",
                        systemImage: "link",
                        description: Text("Links you create for albums or individual photos will appear here.")
                    )
                }
            } else {
                List {
                    ForEach(appState.sharedLinks) { link in
                        HStack(spacing: 14) {
                            if let coverID = link.coverAssetID {
                                AsyncAssetImage(
                                    resourceID: coverID,
                                    variant: .thumbnail,
                                    thumbhash: nil,
                                    maxPixelSize: 160
                                )
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(.secondarySystemFill))
                                    .frame(width: 52, height: 52)
                                    .overlay(Image(systemName: "link").foregroundStyle(.secondary))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(link.displayTitle)
                                    .font(.headline)
                                    .lineLimit(1)

                                Text(details(of: link))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                if link.expirationDate != nil || link.hasPassword {
                                    restrictions(of: link)
                                }
                            }

                            Spacer()

                            Button {
                                copyLink(link)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(link.isExpired)
                            .accessibilityLabel("Copy Link")
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            Button("Revoke", role: .destructive) {
                                linkToDelete = link
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Shared Links")
        .refreshable {
            await appState.refreshActiveAccountMetadata()
        }
        .confirmationDialog(
            "Revoke Share Link?",
            isPresented: Binding(
                get: { linkToDelete != nil },
                set: { if !$0 { linkToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke Link", role: .destructive) {
                if let link = linkToDelete {
                    Task { await revoke(link) }
                }
            }
            Button("Cancel", role: .cancel) {
                linkToDelete = nil
            }
        } message: {
            Text("Anyone with this link will no longer be able to view the shared items.")
        }
    }

    private func details(of link: SharedLink) -> String {
        var parts = [link.type == "ALBUM" ? "Album" : "Photos"]
        if link.allowDownload { parts.append("Download") }
        if link.allowUpload { parts.append("Upload") }
        return parts.joined(separator: " • ")
    }

    private func restrictions(of link: SharedLink) -> some View {
        HStack(spacing: 8) {
            if link.isExpired {
                Label("Expired", systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.red)
            } else if let date = link.expirationDate {
                Label("Expires \(date.formatted(date: .abbreviated, time: .omitted))", systemImage: "clock")
            }
            if link.hasPassword {
                Label("Password", systemImage: "lock")
            }
        }
        // Lists give label icons a wide column of their own.
        .labelStyle(.titleOnly)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func copyLink(_ link: SharedLink) {
        guard let url = appState.publicShareURL(for: link) else { return }
        UIPasteboard.general.string = url.absoluteString
        Haptics.success()
        appState.showToast(link.hasPassword ? "Link copied. It asks for a password." : "Share link copied", icon: "link")
    }

    private func revoke(_ link: SharedLink) async {
        guard let client = appState.activeClient else { return }
        Haptics.warning()
        do {
            try await client.deleteSharedLink(id: link.id)
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Share link revoked", icon: "link.badge.plus")
        } catch {
            Haptics.error()
            appState.showError(error)
        }
        linkToDelete = nil
    }
}

// MARK: - Duplicate Finder & Review

struct DuplicatesView: View {
    @Environment(AppState.self) private var appState

    @State private var processingGroupID: String?
    @State private var groupToResolve: DuplicateGroup?

    var body: some View {
        Group {
            if appState.duplicates.isEmpty {
                ListPlaceholder(list: .duplicates) { noDuplicates }
            } else {
                List {
                    ForEach(appState.duplicates) { group in
                        let keepSet = group.keepAssetIDs
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(Array(group.assets.enumerated()), id: \.element.id) { idx, asset in
                                        let isKeep = keepSet.contains(asset.id)
                                        Button {
                                            let items = group.assets.map { TimelineItem(asset: $0) }
                                            appState.activeViewer = ViewerPresentation(items: items, initialIndex: idx)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ZStack(alignment: .topLeading) {
                                                    AsyncAssetImage(
                                                        resourceID: asset.id,
                                                        variant: .thumbnail,
                                                        thumbhash: asset.thumbhash,
                                                        maxPixelSize: 320
                                                    )
                                                    .frame(width: 148, height: 148)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                                    if isKeep {
                                                        Text("Keep")
                                                            .font(.caption2.bold())
                                                            .foregroundStyle(.white)
                                                            .padding(.horizontal, 8)
                                                            .padding(.vertical, 3)
                                                            .background(Color.green, in: Capsule())
                                                            .padding(8)
                                                    }
                                                }

                                                Text(asset.originalFileName)
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if let size = asset.exifInfo?.fileSizeInByte {
                                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .frame(width: 148)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            let trashCandidates = group.assets.filter { !keepSet.contains($0.id) }
                            if !trashCandidates.isEmpty {
                                Button(role: .destructive) {
                                    groupToResolve = group
                                } label: {
                                    HStack {
                                        if processingGroupID == group.id {
                                            ProgressView().controlSize(.small)
                                        }
                                        Label(
                                            "Keep Best & \(appState.isTrashEnabled ? "Trash" : "Delete") \(counted(trashCandidates.count, "Duplicate"))…",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                                .disabled(processingGroupID != nil)
                            }
                        } header: {
                            Text("\(group.assets.count) Similar Items")
                        }
                    }
                }
            }
        }
        .navigationTitle("Duplicates")
        .refreshable {
            await appState.refreshActiveAccountMetadata()
        }
        .confirmationDialog(
            "Keep the Best Copy?",
            isPresented: Binding(
                get: { groupToResolve != nil },
                set: { if !$0 { groupToResolve = nil } }
            ),
            titleVisibility: .visible,
            presenting: groupToResolve
        ) { group in
            Button(appState.isTrashEnabled ? "Move Others to Trash" : "Delete Others Permanently", role: .destructive) {
                Task { await resolve(group) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            Text(explanation(for: group))
        }
    }

    private var noDuplicates: some View {
        let isOff = appState.hasLoadedFeatures && !appState.serverFeatures.duplicateDetection
        return ContentUnavailableView(
            isOff ? "Duplicate Detection Is Off" : "No Duplicates Found",
            systemImage: "sparkles.rectangle.stack",
            description: Text(
                isOff
                    ? "Your Immich server does not look for duplicates. Its administrator can turn this on."
                    : "Your Immich server has not detected any duplicate photos or videos."
            )
        )
    }

    private func explanation(for group: DuplicateGroup) -> String {
        let count = group.assets.count - group.keepAssetIDs.count
        let subject = count == 1 ? "The other copy" : "The other \(count) copies"
        var text = appState.isTrashEnabled
            ? "\(subject) will be moved to Trash."
            : "\(subject) will be deleted permanently and can’t be restored."
        // The server merges only into a single kept photo, and the most private visibility wins.
        guard group.keepAssetIDs.count == 1 else { return text }
        text += " The kept one takes over their albums, favorite, tags, rating, caption and location."
        if archivesKept(group) { text += " It will also be archived, because one of the copies is." }
        return text
    }

    private func archivesKept(_ group: DuplicateGroup) -> Bool {
        let archived = Set(group.assets.filter { $0.effectiveVisibility == .archive }.map(\.id))
        return group.keepAssetIDs.count == 1 && !archived.isEmpty && archived.isDisjoint(with: group.keepAssetIDs)
    }

    private func resolve(_ group: DuplicateGroup) async {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        processingGroupID = group.id
        defer { processingGroupID = nil }
        Haptics.warning()
        do {
            // A copy may have been deleted elsewhere since this list was loaded.
            let current = try await client.fetchDuplicates()
            guard appState.activeAccount?.id == accountID else { return }
            guard let fresh = current.first(where: { $0.id == group.id }),
                  Set(fresh.assets.map(\.id)) == Set(group.assets.map(\.id)),
                  fresh.keepAssetIDs == group.keepAssetIDs,
                  explanation(for: fresh) == explanation(for: group)
            else {
                appState.duplicates = current
                Haptics.error()
                appState.showToast("These copies have changed. Please check them again.", icon: "exclamationmark.triangle.fill")
                return
            }

            let trash = group.assets.map(\.id).filter { !group.keepAssetIDs.contains($0) }
            let results = try await client.resolveDuplicates(
                ResolveDuplicatesRequest(duplicateID: group.id, keep: Array(group.keepAssetIDs), trash: trash)
            )
            guard appState.activeAccount?.id == accountID else { return }
            // The server answers 200 even when it refused.
            guard results.first?.success == true else {
                throw ImmichError.rejected("The server couldn’t merge these copies.")
            }
            Haptics.success()
            appState.duplicates.removeAll { $0.id == group.id }
            appState.libraryChanged(appState.isTrashEnabled ? .trashed : .deleted, assetIDs: trash)
            if archivesKept(fresh) {
                Task {
                    // Two changes in one frame would reach other screens as one.
                    try? await Task.sleep(for: .milliseconds(100))
                    if appState.activeAccount?.id == accountID {
                        appState.libraryChanged(.visibility(.archive), assetIDs: fresh.keepAssetIDs)
                    }
                }
            }
            appState.showToast(
                appState.isTrashEnabled
                    ? "Moved \(counted(trash.count, "duplicate")) to Trash"
                    : "Deleted \(counted(trash.count, "duplicate"))",
                icon: "trash.fill"
            )
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}

// MARK: - Tags Browser

struct TagsView: View {
    @Environment(AppState.self) private var appState

    @State private var showCreateTag = false
    @State private var newTagName = ""

    var body: some View {
        Group {
            if appState.tags.isEmpty {
                ListPlaceholder(list: .tags) {
                    ContentUnavailableView {
                        Label("No Tags", systemImage: "tag")
                    } description: {
                        Text("Create tags to organize your photos across albums and dates.")
                    } actions: {
                        Button("New Tag") { showCreateTag = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                List(appState.tags) { tag in
                    NavigationLink {
                        TimelineScreen(
                            title: tag.displayName,
                            filter: .tag(id: tag.id),
                            emptyIcon: "tag",
                            emptyTitle: "No Tagged Photos",
                            emptyMessage: "Photos tagged with “\(tag.displayName)” will appear here."
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tag.fill")
                                .foregroundStyle(Color(hex: tag.color) ?? Color.accentColor)
                            Text(tag.displayName)
                                .font(.body)
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle("Tags")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreateTag = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Tag")
            }
        }
        .refreshable {
            await appState.refreshActiveAccountMetadata()
        }
        .alert("New Tag", isPresented: $showCreateTag) {
            TextField("Tag name", text: $newTagName)
            Button("Create") {
                Task { await createTag() }
            }
            Button("Cancel", role: .cancel) { newTagName = "" }
        } message: {
            Text("Use a slash to put a tag inside another one, as in Trips/Paris.")
        }
    }

    private func createTag() async {
        let value = newTagName.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        guard !value.isEmpty, let client = appState.activeClient else { return }
        let existed = appState.tags.contains { $0.value == value }
        do {
            let created = try await client.upsertTags([value])
            newTagName = ""
            Haptics.success()
            let name = created.first?.displayName ?? value
            appState.showToast(existed ? "“\(name)” already exists" : "Created tag “\(name)”", icon: "tag.fill")
            await appState.refreshActiveAccountMetadata()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}

// MARK: - Person Detail with Rename & Favorite

struct PersonDetailScreen: View {
    @Environment(AppState.self) private var appState

    let person: Person

    @State private var displayName: String
    @State private var isFavorite: Bool
    @State private var showRenameAlert = false
    @State private var renameDraft = ""

    init(person: Person) {
        self.person = person
        _displayName = State(initialValue: person.displayName)
        _isFavorite = State(initialValue: person.isFavorite ?? false)
    }

    var body: some View {
        TimelineScreen(
            title: displayName,
            filter: .person(id: person.id),
            emptyIcon: "person.crop.circle",
            emptyTitle: "No Photos",
            emptyMessage: "Photos of \(displayName) will appear here."
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        renameDraft = displayName == "Unnamed" ? "" : displayName
                        showRenameAlert = true
                    } label: {
                        Label("Rename Person", systemImage: "pencil")
                    }
                    Button {
                        Task { await toggleFavorite() }
                    } label: {
                        Label(
                            isFavorite ? "Remove from Favorites" : "Favorite Person",
                            systemImage: isFavorite ? "heart.slash" : "heart"
                        )
                    }
                } label: {
                    Image(systemName: "person.crop.circle.badge.ellipsis")
                }
            }
        }
        .alert("Rename Person", isPresented: $showRenameAlert) {
            TextField("Name", text: $renameDraft)
            Button("Save") {
                Task { await saveRename() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave the field empty to remove the name.")
        }
    }

    private func saveRename() async {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (displayName == "Unnamed" ? "" : displayName), let client = appState.activeClient else { return }
        do {
            let updated = try await client.updatePerson(id: person.id, payload: UpdatePersonRequest(name: trimmed))
            displayName = updated.displayName
            Haptics.success()
            appState.showToast(trimmed.isEmpty ? "Name removed" : "Renamed to \(updated.displayName)")
            await appState.refreshActiveAccountMetadata()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func toggleFavorite() async {
        guard let client = appState.activeClient else { return }
        let next = !isFavorite
        isFavorite = next
        Haptics.favorite(added: next)
        do {
            _ = try await client.updatePerson(id: person.id, payload: UpdatePersonRequest(isFavorite: next))
            await appState.refreshActiveAccountMetadata()
        } catch {
            isFavorite = !next
            Haptics.error()
            appState.showError(error)
        }
    }
}

private extension Color {
    init?(hex: String?) {
        guard var raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("#") { raw.removeFirst() }
        guard raw.count == 6, let val = UInt64(raw, radix: 16) else { return nil }
        self.init(
            red: Double((val >> 16) & 0xFF) / 255.0,
            green: Double((val >> 8) & 0xFF) / 255.0,
            blue: Double(val & 0xFF) / 255.0
        )
    }
}
