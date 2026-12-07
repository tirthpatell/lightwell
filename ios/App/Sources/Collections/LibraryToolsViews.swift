import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

// MARK: - Album Activity & Comments Sheet

struct AlbumActivitySheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let album: Album

    @State private var activities: [AlbumActivity] = []
    @State private var stats = ActivityStatistics()
    @State private var newComment = ""
    @State private var isLoading = true
    @State private var isSending = false
    @State private var likeBounce = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        HStack(spacing: 14) {
                            HStack(spacing: 5) {
                                Image(systemName: "heart.fill")
                                    .foregroundStyle(.pink)
                                Text("\(stats.likes) \(stats.likes == 1 ? "Like" : "Likes")")
                                    .foregroundStyle(.pink)
                            }
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()

                            HStack(spacing: 5) {
                                Image(systemName: "bubble.left.fill")
                                    .foregroundStyle(.secondary)
                                Text("\(stats.comments) \(stats.comments == 1 ? "Comment" : "Comments")")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .fixedSize()

                            Spacer(minLength: 4)

                            Button {
                                Task { await sendLike() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "heart.fill")
                                    Text("Like")
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.pink)
                                .symbolEffect(.bounce, value: likeBounce)
                            }
                            .buttonStyle(.bordered)
                            .tint(.pink)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }

                    Section("Activity") {
                        if isLoading && activities.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        } else if activities.isEmpty {
                            ContentUnavailableView(
                                "No Activity Yet",
                                systemImage: "bubble.left.and.bubble.right",
                                description: Text("Comments and likes on \"\(album.albumName)\" will appear here.")
                            )
                            .listRowBackground(Color.clear)
                        } else {
                            ForEach(activities) { activity in
                                AlbumActivityRow(activity: activity)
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
                }

                Divider()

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

    private var canSend: Bool {
        !newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadActivities() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        async let listTask = try? client.fetchActivities(albumID: album.id)
        async let statsTask = try? client.fetchActivityStatistics(albumID: album.id)
        if let list = await listTask { activities = list }
        if let st = await statsTask { stats = st }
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
                stats = ActivityStatistics(comments: stats.comments + 1, likes: stats.likes)
                newComment = ""
            }
            Haptics.success()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func sendLike() async {
        guard let client = appState.activeClient else { return }
        likeBounce += 1
        Haptics.favorite(added: true)
        do {
            let created = try await client.createActivity(
                CreateActivityRequest(albumId: album.id, type: .like)
            )
            withAnimation(.snappy) {
                activities.append(created)
                stats = ActivityStatistics(comments: stats.comments, likes: stats.likes + 1)
            }
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func deleteActivity(_ activity: AlbumActivity) async {
        guard let client = appState.activeClient else { return }
        Haptics.warning()
        do {
            try await client.deleteActivity(id: activity.id)
            withAnimation(.snappy) {
                activities.removeAll { $0.id == activity.id }
            }
            if let st = try? await client.fetchActivityStatistics(albumID: album.id) {
                stats = st
            }
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}

// MARK: - Shared Links Manager

private struct AlbumActivityRow: View {
    let activity: AlbumActivity

    private var initialLetter: String {
        let first = activity.user.name.first.map(String.init) ?? "?"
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
                    Text(activity.user.name)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let date = activity.createdDate {
                        Text(date, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if activity.type == .like {
                    Label("Liked this album", systemImage: "heart.fill")
                        .font(.subheadline)
                        .foregroundStyle(.pink)
                } else if let text = activity.comment {
                    Text(text)
                        .font(.subheadline)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct SharedLinksView: View {
    @Environment(AppState.self) private var appState

    @State private var linkToDelete: SharedLink?

    var body: some View {
        Group {
            if appState.sharedLinks.isEmpty {
                ContentUnavailableView(
                    "No Shared Links",
                    systemImage: "link",
                    description: Text("Links you create for albums or individual photos will appear here.")
                )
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

                                HStack(spacing: 8) {
                                    Text(link.type == "ALBUM" ? "Album" : "Photo")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    if link.allowDownload {
                                        Label("Download", systemImage: "arrow.down.circle")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if link.allowUpload {
                                        Label("Upload", systemImage: "arrow.up.circle")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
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

    private func copyLink(_ link: SharedLink) {
        guard let client = appState.activeClient else { return }
        let url = client.publicShareURL(for: link)
        UIPasteboard.general.string = url.absoluteString
        Haptics.success()
        appState.showToast("Share link copied", icon: "link")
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
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
        linkToDelete = nil
    }
}

// MARK: - Duplicate Finder & Review

struct DuplicatesView: View {
    @Environment(AppState.self) private var appState

    @State private var processingGroupID: String?

    var body: some View {
        Group {
            if appState.duplicates.isEmpty {
                ContentUnavailableView(
                    "No Duplicates Found",
                    systemImage: "sparkles.rectangle.stack",
                    description: Text("Your Immich server has not detected any duplicate photos or videos.")
                )
            } else {
                List {
                    ForEach(appState.duplicates) { group in
                        let keepSet = Set(group.suggestedKeepAssetIds ?? [group.assets.first?.id].compactMap { $0 })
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
                                    Task { await trashDuplicates(trashCandidates.map(\.id), groupID: group.id) }
                                } label: {
                                    HStack {
                                        if processingGroupID == group.id {
                                            ProgressView().controlSize(.small)
                                        }
                                        Label(
                                            "Keep Best & Trash \(trashCandidates.count) Duplicate\(trashCandidates.count == 1 ? "" : "s")",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                                .disabled(processingGroupID == group.id)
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
    }

    private func trashDuplicates(_ ids: [String], groupID: String) async {
        guard let client = appState.activeClient else { return }
        processingGroupID = groupID
        defer { processingGroupID = nil }
        Haptics.warning()
        do {
            try await client.deleteAssets(ids: ids, force: false)
            Haptics.success()
            appState.notifyLibraryChanged()
            appState.showToast("Moved \(ids.count) duplicate\(ids.count == 1 ? "" : "s") to Trash", icon: "trash.fill")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
                ContentUnavailableView {
                    Label("No Tags", systemImage: "tag")
                } description: {
                    Text("Create tags to organize your photos across albums and dates.")
                } actions: {
                    Button("New Tag") { showCreateTag = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                List(appState.tags) { tag in
                    NavigationLink {
                        TimelineScreen(
                            title: tag.name,
                            filter: .tag(id: tag.id),
                            emptyIcon: "tag",
                            emptyTitle: "No Tagged Photos",
                            emptyMessage: "Photos tagged with \"\(tag.name)\" will appear here."
                        )
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tag.fill")
                                .foregroundStyle(Color(hex: tag.color) ?? Color.accentColor)
                            Text(tag.name)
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
        }
    }

    private func createTag() async {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client = appState.activeClient else { return }
        do {
            _ = try await client.createTag(CreateTagRequest(name: trimmed))
            newTagName = ""
            Haptics.success()
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Created tag \"\(trimmed)\"", icon: "tag.fill")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
                        renameDraft = person.name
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
        }
    }

    private func saveRename() async {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client = appState.activeClient else { return }
        do {
            let updated = try await client.updatePerson(id: person.id, payload: UpdatePersonRequest(name: trimmed))
            displayName = updated.displayName
            Haptics.success()
            await appState.refreshActiveAccountMetadata()
            appState.showToast("Renamed to \(updated.displayName)")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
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
