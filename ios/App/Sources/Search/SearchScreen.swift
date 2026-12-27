import LightwellApple
import LightwellCore
import SwiftUI

private struct RecentSearch: Codable, Hashable {
    let text: String
    let mode: SearchQueryMode
}

/// A city with its number of photos and the newest one of them.
private struct SearchPlace: Identifiable, Sendable {
    let city: String
    let assetID: String
    var count: Int

    var id: String { city }

    static func mostPhotographed(in markers: [LightwellCore.MapMarker]) -> [SearchPlace] {
        var places: [String: SearchPlace] = [:]
        for marker in markers {
            guard let city = marker.city, !city.isEmpty else { continue }
            places[city, default: SearchPlace(city: city, assetID: marker.id, count: 0)].count += 1
        }
        return places.values.sorted { ($1.count, $0.city) < ($0.count, $1.city) }
    }
}

/// Full-parity Immich Search screen supporting Smart CLIP, OCR Text-in-Image, Filename,
/// Caption, Place, Camera/Lens, Date Range, Rating, Motion, People, Albums, and Tags filters.
struct SearchScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var query = ""
    @State private var filters = SearchFilterState()
    @State private var showFilterSheet = false

    @State private var results: [Asset] = []
    @State private var nextPage: Int?
    /// The server's own next page; removals since then shift what is on it.
    @State private var answeredNextPage: Int?
    @State private var removedCount = 0
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    /// Changes with every new query, so a late page of the old one is not appended to the new results.
    @State private var searchID = UUID()

    @State private var places: [SearchPlace] = []
    @State private var cameraModels: [String] = []
    @State private var recentSearches: [RecentSearch] = []
    @State private var searchTask: Task<Void, Never>?

    private let pageSize = 60

    private let resultColumns = [
        GridItem(.adaptive(minimum: 110, maximum: 180), spacing: 2)
    ]

    private var isShowingResults: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filters.hasAnyFilter
    }

    private var mode: SearchQueryMode { appState.searchMode(for: filters) }

    private var isNarrowed: Bool { filters.hasAnyFilter || mode != appState.defaultSearchMode }

    var body: some View {
        Group {
            if !isShowingResults {
                exploreEmptyState
            } else {
                searchResultsView
            }
        }
        .navigationTitle("Search")
        .searchable(
            text: $query,
            placement: horizontalSizeClass == .regular
                ? .navigationBarDrawer(displayMode: .always)
                : .automatic,
            prompt: mode.placeholder
        )
        .onSubmit(of: .search) {
            recordRecent(query)
            triggerSearch(immediate: true)
        }
        .onChange(of: query) { _, _ in
            triggerSearch(immediate: false)
        }
        .onChange(of: filters) { _, _ in
            triggerSearch(immediate: true)
        }
        .onChange(of: mode) {
            triggerSearch(immediate: true)
        }
        .onChange(of: appState.showPartnerPhotos) {
            triggerSearch(immediate: true)
        }
        .onChange(of: appState.lastChange) { _, change in
            if let change { apply(change) }
        }
        .sheet(isPresented: $showFilterSheet) {
            SearchFilterSheet(filters: $filters)
        }
        .task {
            loadRecents()
            if cameraModels.isEmpty { await loadCameraModels() }
        }
        .task(id: appState.mapMarkers.count) {
            let markers = appState.mapMarkers
            places = await Task.detached(priority: .userInitiated) {
                SearchPlace.mostPhotographed(in: markers)
            }.value
        }
    }

    // MARK: - Quick Mode & Filter Strip

    private var quickControlsBar: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filtersChip

                    // The default and OCR, plus whichever other mode was chosen in the filters.
                    ForEach(appState.searchModes) { candidate in
                        if candidate == appState.defaultSearchMode || candidate == .ocr || candidate == mode {
                            modeChip(candidate)
                        }
                    }

                    Divider().frame(height: 18)

                    quickFilterChip(
                        title: "Photos",
                        isActive: filters.mediaType == .photos
                    ) {
                        filters.mediaType = (filters.mediaType == .photos) ? .all : .photos
                    }

                    quickFilterChip(
                        title: "Videos",
                        isActive: filters.mediaType == .videos
                    ) {
                        filters.mediaType = (filters.mediaType == .videos) ? .all : .videos
                    }

                    quickFilterChip(
                        title: "Favorites",
                        systemImage: "heart.fill",
                        isActive: filters.favoritesOnly
                    ) {
                        filters.favoritesOnly.toggle()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }

            if filters.activeAdvancedCount > 0 {
                activeTokensRow
            }
        }
    }

    private var filtersChip: some View {
        let count = filters.activeAdvancedCount
        return Button {
            Haptics.selection()
            showFilterSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                if count > 0 {
                    Text("\(count)").monospacedDigit()
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .frame(minHeight: 34)
            .background(count > 0 ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(count > 0 ? .white : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filters")
        .accessibilityValue(count > 0 ? "\(count) active" : "")
    }

    private func modeChip(_ mode: SearchQueryMode) -> some View {
        let selected = self.mode == mode
        return Button {
            Haptics.selection()
            withAnimation(.snappy) { filters.mode = mode }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.systemImage)
                    .font(.caption)
                Text(mode.rawValue)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func quickFilterChip(
        title: String,
        systemImage: String? = nil,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            withAnimation(.snappy) { action() }
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption)
                }
                Text(title)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(isActive ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(isActive ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var activeTokensRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !filters.country.isEmpty {
                    removableToken(filters.country) { filters.country = "" }
                }
                if !filters.state.isEmpty {
                    removableToken(filters.state) { filters.state = "" }
                }
                if !filters.city.isEmpty {
                    removableToken(filters.city) { filters.city = "" }
                }
                if !filters.cameraMake.isEmpty {
                    removableToken(filters.cameraMake) { filters.cameraMake = "" }
                }
                if !filters.cameraModel.isEmpty {
                    removableToken(filters.cameraModel) { filters.cameraModel = "" }
                }
                if !filters.lensModel.isEmpty {
                    removableToken(filters.lensModel) { filters.lensModel = "" }
                }
                if filters.motionOnly {
                    removableToken("Live Photos") { filters.motionOnly = false }
                }
                if filters.notInAlbumOnly {
                    removableToken("Not in Album") { filters.notInAlbumOnly = false }
                }
                if filters.archivedOnly {
                    removableToken("Archived") { filters.archivedOnly = false }
                }
                if let rating = filters.rating {
                    removableToken("\(rating)★") { filters.rating = nil }
                }
                if filters.useTakenAfter {
                    removableToken("From \(filters.takenAfter.formatted(date: .abbreviated, time: .omitted))") {
                        filters.useTakenAfter = false
                    }
                }
                if filters.useTakenBefore {
                    removableToken("Until \(filters.takenBefore.formatted(date: .abbreviated, time: .omitted))") {
                        filters.useTakenBefore = false
                    }
                }
                if !filters.selectedPersonIDs.isEmpty {
                    removableToken(counted(filters.selectedPersonIDs.count, "Person", "People")) { filters.selectedPersonIDs.removeAll() }
                }
                if !filters.selectedAlbumIDs.isEmpty {
                    removableToken(counted(filters.selectedAlbumIDs.count, "Album")) { filters.selectedAlbumIDs.removeAll() }
                }
                if !filters.selectedTagIDs.isEmpty {
                    removableToken(counted(filters.selectedTagIDs.count, "Tag")) { filters.selectedTagIDs.removeAll() }
                }
                Button("Clear All") {
                    Haptics.selection()
                    filters = SearchFilterState()
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private func removableToken(_ label: String, onRemove: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            withAnimation(.snappy) { onRemove() }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Explore Empty State

    private var exploreEmptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                quickControlsBar

                if !recentSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Recent")
                                .font(.title3.bold())
                            Spacer()
                            Button("Clear") {
                                saveRecents([])
                            }
                            .font(.subheadline)
                        }
                        .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentSearches, id: \.self) { recent in
                                    Button {
                                        Haptics.selection()
                                        filters.mode = recent.mode
                                        query = recent.text
                                    } label: {
                                        Label(
                                            recent.text,
                                            systemImage: recent.mode == appState.defaultSearchMode
                                                ? "clock.arrow.circlepath"
                                                : recent.mode.systemImage
                                        )
                                            .font(.subheadline)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if !appState.people.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("People")
                            .font(.title3.bold())
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(appState.people.prefix(10)) { person in
                                    NavigationLink {
                                        PersonDetailScreen(person: person)
                                    } label: {
                                        VStack(spacing: 6) {
                                            AsyncAssetImage(
                                                resourceID: person.id,
                                                variant: .personThumbnail,
                                                thumbhash: nil,
                                                maxPixelSize: 180,
                                                version: person.updatedAt
                                            )
                                            .frame(width: 64, height: 64)
                                            .clipShape(Circle())
                                            Text(person.displayName)
                                                .font(.caption)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 70)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if !places.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Places")
                            .font(.title3.bold())
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(places) { place in
                                    Button {
                                        Haptics.selection()
                                        filters.city = place.city
                                    } label: {
                                        ZStack(alignment: .bottomLeading) {
                                            AsyncAssetImage(
                                                resourceID: place.assetID,
                                                variant: .thumbnail,
                                                thumbhash: nil,
                                                maxPixelSize: 320
                                            )
                                            LinearGradient(
                                                colors: [.black.opacity(0.68), .clear],
                                                startPoint: .bottom,
                                                endPoint: .center
                                            )
                                            Text(place.city)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                                .padding(10)
                                        }
                                        .frame(width: 136, height: 104)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if !cameraModels.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Cameras")
                            .font(.title3.bold())
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 8) {
                                ForEach(cameraModels, id: \.self) { model in
                                    Button {
                                        Haptics.selection()
                                        filters.cameraModel = model
                                    } label: {
                                        Label(model, systemImage: "camera")
                                            .font(.subheadline.weight(.medium))
                                            .padding(.horizontal, 13)
                                            .padding(.vertical, 8)
                                            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if appState.supportsSmartSearch {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Suggested Searches")
                            .font(.title3.bold())
                            .padding(.horizontal, 16)

                        let suggestions = ["Sunset", "Mountains", "Architecture", "Beach", "Aurora", "Ocean"]
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                            ForEach(suggestions, id: \.self) { term in
                                Button {
                                    Haptics.selection()
                                    filters.mode = .context
                                    query = term
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "sparkles")
                                            .font(.caption)
                                            .foregroundStyle(Color.accentColor)
                                        Text(term)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Results Grid

    private var searchResultsView: some View {
        VStack(spacing: 0) {
            quickControlsBar

            if (isSearching || isLoadingMore) && results.isEmpty {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasSearched && results.isEmpty {
                ContentUnavailableView {
                    Label(
                        errorMessage == nil ? "No Matching Photos" : "Search Failed",
                        systemImage: errorMessage == nil ? "magnifyingglass" : "exclamationmark.triangle"
                    )
                } description: {
                    Text(errorMessage ?? (nextPage == nil
                        ? "Try adjusting your search text or active filters."
                        : "Nothing to show among the first results. There are more to go through."))
                } actions: {
                    if nextPage != nil {
                        Button("Search Further") { Task { await loadNextPage() } }
                            .buttonStyle(.borderedProminent)
                    }
                    if isNarrowed {
                        Button("Clear Filters") {
                            filters = SearchFilterState()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: resultColumns, spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, asset in
                            Button {
                                let items = results.map { TimelineItem(asset: $0) }
                                appState.activeViewer = ViewerPresentation(items: items, initialIndex: idx)
                            } label: {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        AsyncAssetImage(
                                            resourceID: asset.id,
                                            variant: .thumbnail,
                                            thumbhash: asset.thumbhash,
                                            maxPixelSize: 360,
                                            isPrivate: asset.effectiveVisibility == .locked
                                        )
                                    }
                                    .overlay(alignment: .bottomTrailing) {
                                        if asset.isVideo, let dur = asset.duration, dur.seconds > 0 {
                                            Text(dur.formattedBadge)
                                                .font(.caption2.monospacedDigit().weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                                .padding(5)
                                        }
                                    }
                                    .clipped()
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if nextPage != nil {
                        Button {
                            Task { await loadNextPage() }
                        } label: {
                            HStack(spacing: 8) {
                                if isLoadingMore {
                                    ProgressView().controlSize(.small)
                                }
                                Text(isLoadingMore ? "Loading…" : "Load More Results")
                                    .font(.subheadline.weight(.medium))
                            }
                            .padding(.vertical, 14)
                        }
                        .disabled(isLoadingMore)
                    }
                }
                // Until the answer arrives these are the photos of the previous search.
                .opacity(isSearching ? 0.35 : 1)
                .overlay {
                    if isSearching { ProgressView().controlSize(.large) }
                }
            }
        }
        .background(Color(.systemBackground))
    }

    // MARK: - Search Execution

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        let id = UUID()
        searchID = id
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isShowingResults else {
            results = []
            hasSearched = false
            nextPage = nil
            isSearching = false
            return
        }

        isSearching = true
        searchTask = Task {
            if !immediate { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await executeSearch(term: trimmed, page: 1, append: false)
            if id == searchID { isSearching = false }
        }
    }

    private func loadNextPage() async {
        guard let nextPage, !isLoadingMore, !isSearching else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        await executeSearch(term: trimmed, page: nextPage, append: true)
    }

    /// Goes on to the following pages while everything found is hidden or already listed.
    private func executeSearch(term: String, page: Int, append: Bool) async {
        guard let client = appState.activeClient else { return }
        let id = searchID
        let known = append ? Set(results.map(\.id)) : []
        do {
            var found: [Asset] = []
            var next: Int? = page
            var pagesLeft = maxSkippedPages
            while let page = next, found.isEmpty, pagesLeft > 0 {
                pagesLeft -= 1
                let response = try await fetchPage(page, term: term, client: client)
                guard !Task.isCancelled, id == searchID else { return }
                // An album also holds photos of its other members.
                let isAlbumSearch = !filters.selectedAlbumIDs.isEmpty
                found = response.assets.items.filter {
                    !known.contains($0.id) && (isAlbumSearch || appState.isShown($0)) && filters.matchesDates($0)
                }
                next = response.assets.nextPage.flatMap(Int.init)
            }
            errorMessage = nil
            results = append ? results + found : found
            nextPage = next
            (answeredNextPage, removedCount) = (next, 0)
            hasSearched = true
        } catch {
            guard !Task.isCancelled, id == searchID else { return }
            if append {
                appState.showError(error)
            } else {
                results = []
                nextPage = nil
                hasSearched = true
                errorMessage = error.localizedDescription
            }
        }
    }

    private func fetchPage(_ page: Int, term: String, client: ImmichClient) async throws -> SearchResponse {
        // The server compares the instant of capture. A calendar day lasts from UTC+14 to UTC-12;
        // `matchesDates` then goes by the local date of each photo.
        let takenAfterISO = filters.firstMoment.map { ImmichDateParser.iso8601String(from: $0 - 14 * 3600) }
        let takenBeforeISO = filters.endMoment.map { ImmichDateParser.iso8601String(from: $0 + 12 * 3600) }
        let personIDs = filters.selectedPersonIDs.isEmpty ? nil : Array(filters.selectedPersonIDs)
        let albumIDs = filters.selectedAlbumIDs.isEmpty ? nil : Array(filters.selectedAlbumIDs)
        let tagIDs = filters.selectedTagIDs.isEmpty ? nil : Array(filters.selectedTagIDs)

        if !term.isEmpty && mode == .context {
            return try await client.smartSearch(
                SmartSearchRequest(
                    query: term,
                    type: filters.mediaType.assetType,
                    isFavorite: filters.favoritesOnly ? true : nil,
                    isMotion: filters.motionOnly ? true : nil,
                    isNotInAlbum: filters.notInAlbumOnly ? true : nil,
                    visibility: filters.visibility,
                    country: filters.country.isEmpty ? nil : filters.country,
                    state: filters.state.isEmpty ? nil : filters.state,
                    city: filters.city.isEmpty ? nil : filters.city,
                    make: filters.cameraMake.isEmpty ? nil : filters.cameraMake,
                    model: filters.cameraModel.isEmpty ? nil : filters.cameraModel,
                    lensModel: filters.lensModel.isEmpty ? nil : filters.lensModel,
                    personIds: personIDs,
                    albumIds: albumIDs,
                    tagIds: tagIDs,
                    takenAfter: takenAfterISO,
                    takenBefore: takenBeforeISO,
                    rating: filters.rating,
                    page: page,
                    size: pageSize
                )
            )
        } else {
            return try await client.metadataSearch(
                MetadataSearchRequest(
                    ocr: (!term.isEmpty && mode == .ocr) ? term : nil,
                    description: (!term.isEmpty && mode == .description) ? term : nil,
                    originalFileName: (!term.isEmpty && mode == .filename) ? term : nil,
                    type: filters.mediaType.assetType,
                    isFavorite: filters.favoritesOnly ? true : nil,
                    isMotion: filters.motionOnly ? true : nil,
                    isNotInAlbum: filters.notInAlbumOnly ? true : nil,
                    visibility: filters.visibility,
                    country: filters.country.isEmpty ? nil : filters.country,
                    state: filters.state.isEmpty ? nil : filters.state,
                    city: filters.city.isEmpty ? nil : filters.city,
                    make: filters.cameraMake.isEmpty ? nil : filters.cameraMake,
                    model: filters.cameraModel.isEmpty ? nil : filters.cameraModel,
                    lensModel: filters.lensModel.isEmpty ? nil : filters.lensModel,
                    personIds: personIDs,
                    albumIds: albumIDs,
                    tagIds: tagIDs,
                    takenAfter: takenAfterISO,
                    takenBefore: takenBeforeISO,
                    rating: filters.rating,
                    page: page,
                    size: pageSize
                )
            )
        }
    }

    private func apply(_ change: LibraryChange) {
        switch change.kind {
        case .edited:
            guard let client = appState.activeClient else { return }
            Task {
                let fresh = await results.refetched(change.assetIDs, client: client)
                results.replace(with: fresh)
            }
        case .restored, .visibility(filters.visibility):
            if isShowingResults, !change.assetIDs.isSubset(of: results.map(\.id)) { triggerSearch(immediate: true) }
        default:
            let dropped = results.update(
                after: change,
                visibility: filters.visibility,
                favoritesOnly: filters.favoritesOnly
            )
            removedCount += dropped
            nextPage = answeredNextPage.map { pageAfterRemoving(removedCount, before: $0, pageSize: pageSize) }
            if results.isEmpty, nextPage != nil { Task { await loadNextPage() } }
        }
    }

    // MARK: - Explore Data

    /// The cameras of the newest photos first; the server lists all of them by name.
    private func loadCameraModels() async {
        guard let client = appState.activeClient else { return }
        async let modelsTask = try? client.fetchSearchSuggestions(type: .cameraModel)
        async let recentTask = try? client.metadataSearch(MetadataSearchRequest(size: 200))
        let (models, recent) = await (modelsTask, recentTask)
        var uses: [String: Int] = [:]
        for asset in recent?.assets.items ?? [] where appState.isShown(asset) {
            if let model = asset.exifInfo?.model { uses[model, default: 0] += 1 }
        }
        guard !Task.isCancelled else { return }
        cameraModels = (models ?? []).sorted {
            let (first, second) = (uses[$0] ?? 0, uses[$1] ?? 0)
            return first == second ? $0.localizedStandardCompare($1) == .orderedAscending : first > second
        }
    }

    private var recentsKey: String? {
        (appState.activeAccount?.id).map { AppState.recentSearchesKey(for: $0) }
    }

    private func loadRecents() {
        guard let recentsKey, let data = UserDefaults.standard.data(forKey: recentsKey) else { return }
        recentSearches = (try? JSONDecoder().decode([RecentSearch].self, from: data)) ?? []
    }

    private func saveRecents(_ searches: [RecentSearch]) {
        recentSearches = searches
        guard let recentsKey else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(searches), forKey: recentsKey)
    }

    private func recordRecent(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let others = recentSearches.filter {
            $0.mode != mode || $0.text.caseInsensitiveCompare(trimmed) != .orderedSame
        }
        saveRecents(Array(([RecentSearch(text: trimmed, mode: mode)] + others).prefix(8)))
    }
}

extension [Asset] {
    /// Follows a change made elsewhere and returns how many photos no longer belong to this list.
    mutating func update(after change: LibraryChange, visibility: AssetVisibility, favoritesOnly: Bool = false) -> Int {
        let countBefore = count
        switch change.kind {
        case .trashed, .deleted:
            removeAll { change.assetIDs.contains($0.id) }
        case .visibility(let new) where new != visibility:
            removeAll { change.assetIDs.contains($0.id) }
        case .favorite(false) where favoritesOnly:
            removeAll { change.assetIDs.contains($0.id) }
        case .favorite(let isFavorite):
            for index in indices where change.assetIDs.contains(self[index].id) {
                self[index].isFavorite = isFavorite
            }
        case .visibility, .restored, .edited:
            break
        }
        return countBefore - count
    }

    /// The current state of those photos of this list that were edited; without the ones that cannot be fetched.
    func refetched(_ ids: Set<String>, client: ImmichClient) async -> [Asset] {
        var fresh: [Asset] = []
        for asset in self where ids.contains(asset.id) {
            if let current = try? await client.fetchAsset(id: asset.id) { fresh.append(current) }
        }
        return fresh
    }

    mutating func replace(with fresh: [Asset]) {
        for asset in fresh {
            if let index = firstIndex(where: { $0.id == asset.id }) { self[index] = asset }
        }
    }
}

/// The server's pages move up by the removed photos, so the next one starts earlier.
/// `count` photos were removed since the page before `next` was loaded.
func pageAfterRemoving(_ count: Int, before next: Int, pageSize: Int) -> Int {
    max(1, next - (count + pageSize - 1) / pageSize)
}

/// How many pages in a row may turn out empty after filtering before the user is asked.
let maxSkippedPages = 5
