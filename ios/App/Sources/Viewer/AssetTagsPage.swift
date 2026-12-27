import LightwellApple
import LightwellCore
import SwiftUI

/// All tags with a checkmark at those the photo has.
struct AssetTagsPage: View {
    @Environment(AppState.self) private var appState

    let assetID: String
    let onChanged: () async -> Void

    @State private var assigned: [Tag]
    /// Assigned when the page opened: unchecking one must not make its row disappear.
    @State private var initial: [Tag]
    @State private var savingIDs: Set<String> = []
    @State private var query = ""
    @State private var isNamingTag = false
    @State private var newName = ""

    init(assetID: String, assigned: [Tag], onChanged: @escaping () async -> Void) {
        self.assetID = assetID
        self.onChanged = onChanged
        _initial = State(initialValue: assigned)
        _assigned = State(initialValue: assigned)
    }

    private var allTags: [Tag] {
        let known = Set(appState.tags.map(\.id))
        return (appState.tags + initial.filter { !known.contains($0.id) }).sortedByPath()
    }

    private var shownTags: [Tag] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? allTags : allTags.filter {
            $0.value.localizedStandardContains(trimmed) || $0.displayName.localizedStandardContains(trimmed)
        }
    }

    var body: some View {
        List(shownTags) { tag in
            let isAssigned = assigned.contains { $0.id == tag.id }
            Button {
                Task { await setTag(tag, assigned: !isAssigned) }
            } label: {
                HStack {
                    Text(tag.displayName)
                        .foregroundStyle(.primary)
                    Spacer()
                    if savingIDs.contains(tag.id) {
                        ProgressView()
                    } else if isAssigned {
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(savingIDs.contains(tag.id))
            .accessibilityAddTraits(isAssigned ? .isSelected : [])
        }
        .overlay {
            if allTags.isEmpty {
                ListPlaceholder(list: .tags) {
                    ContentUnavailableView {
                        Label("No Tags", systemImage: "tag")
                    } actions: {
                        Button("New Tag") { nameNewTag() }
                    }
                }
            } else if shownTags.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Tag", systemImage: "plus") { nameNewTag() }
            }
        }
        .alert("New Tag", isPresented: $isNamingTag) {
            TextField("Name", text: $newName)
            Button("Add") { Task { await createTag() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The new tag is added to this photo. “Trips/Kyoto” puts Kyoto inside Trips.")
        }
    }

    private func nameNewTag() {
        newName = shownTags.isEmpty ? query.trimmingCharacters(in: .whitespaces) : ""
        isNamingTag = true
    }

    private func createTag() async {
        let name = newName.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        guard !name.isEmpty, let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        do {
            guard let tag = try await client.upsertTags([name]).first else { throw ImmichError.invalidResponse }
            // The answer leaves out parents that were created along with it.
            let tags = try? await client.fetchTags()
            guard appState.activeAccount?.id == accountID else { return }
            appState.tags = (tags ?? appState.tags.filter { $0.id != tag.id } + [tag]).sortedByPath()
            query = ""
            await setTag(tag, assigned: true)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func setTag(_ tag: Tag, assigned isWanted: Bool) async {
        guard let client = appState.activeClient, savingIDs.insert(tag.id).inserted else { return }
        defer { savingIDs.remove(tag.id) }
        do {
            let isRefused: Bool
            if isWanted {
                let results = try await client.tagAssets(tagID: tag.id, assetIDs: [assetID])
                isRefused = BulkOutcome(results).refused > 0
            } else {
                // "Not found" means that the photo does not have the tag any more.
                let results = try await client.untagAssets(tagID: tag.id, assetIDs: [assetID])
                isRefused = results.contains { !$0.success && $0.error != "not_found" }
            }
            guard !isRefused else { throw ImmichError.rejected("The server did not allow changing this tag.") }
            assigned.removeAll { $0.id == tag.id }
            if isWanted { assigned.append(tag) }
            Haptics.selection()
            appState.notifyLibraryChanged()
            await onChanged()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}

private extension [Tag] {
    func sortedByPath() -> [Tag] {
        sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
    }
}
