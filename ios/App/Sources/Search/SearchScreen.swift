import LightwellApple
import LightwellCore
import SwiftUI

/// Full-parity Immich Search screen supporting Smart CLIP, OCR Text-in-Image, Filename,
/// Caption, Place, Camera/Lens, Date Range, Rating, Motion, People, Albums, and Tags filters.
struct SearchScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var query = ""
    @State private var filters = SearchFilterState()
    @State private var showFilterSheet = false

    @State private var results: [Asset] = []
    @State private var currentPage = 1
    @State private var hasNextPage = false
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    /// Changes with every new query, so a late page of the old one is not appended to the new results.
    @State private var searchID = UUID()

    @State private var exploreCities: [Asset] = []
    @State private var cameraModels: [String] = []
    @State private var recentQueries: [String] = []
    @State private var searchTask: Task<Void, Never>?

    private let recentKey = "lightwell.recentSearches.v1"

    private let resultColumns = [
        GridItem(.adaptive(minimum: 110, maximum: 180), spacing: 2)
    ]

    private var isShowingResults: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filters.hasAnyFilter
    }

    var body: some View {
        Group {
            if !isShowingResults {
                exploreEmptyState
            } else {
                searchResultsView
            }
        }
        .navigationTitle("Search")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    showFilterSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: filters.activeAdvancedCount > 0
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "line.3.horizontal.decrease.circle")
                        if filters.activeAdvancedCount > 0 {
                            Text("\(filters.activeAdvancedCount)")
                                .font(.caption.bold().monospacedDigit())
                        }
                    }
                }
                .accessibilityLabel("Search Filters")
            }
        }
        .searchable(
            text: $query,
            placement: horizontalSizeClass == .regular
                ? .navigationBarDrawer(displayMode: .always)
                : .automatic,
            prompt: filters.mode.placeholder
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
        .sheet(isPresented: $showFilterSheet) {
            SearchFilterSheet(filters: $filters)
        }
        .task {
            recentQueries = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
            if let client = appState.activeClient {
                async let citiesTask = try? client.fetchCities()
                async let camsTask = try? client.fetchSearchSuggestions(type: .cameraModel)
                exploreCities = (await citiesTask) ?? []
                cameraModels = (await camsTask) ?? []
            }
        }
    }

    // MARK: - Quick Mode & Filter Strip

    private var quickControlsBar: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // Mode toggle pills (Smart vs OCR Text)
                    modeChip(.context)
                    if appState.serverFeatures.ocr {
                        modeChip(.ocr)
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

                    Button {
                        Haptics.selection()
                        showFilterSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "slider.horizontal.3")
                            Text(filters.activeAdvancedCount > 0 ? "Filters (\(filters.activeAdvancedCount))" : "Filters")
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            filters.activeAdvancedCount > 0 ? Color.accentColor : Color(.tertiarySystemFill),
                            in: Capsule()
                        )
                        .foregroundStyle(filters.activeAdvancedCount > 0 ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }

            if filters.activeAdvancedCount > 0 {
                activeTokensRow
            }
        }
    }

    private func modeChip(_ mode: SearchQueryMode) -> some View {
        let selected = filters.mode == mode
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
                    removableToken("After \(filters.takenAfter.formatted(date: .abbreviated, time: .omitted))") {
                        filters.useTakenAfter = false
                    }
                }
                if filters.useTakenBefore {
                    removableToken("Before \(filters.takenBefore.formatted(date: .abbreviated, time: .omitted))") {
                        filters.useTakenBefore = false
                    }
                }
                if !filters.selectedPersonIDs.isEmpty {
                    removableToken("\(filters.selectedPersonIDs.count) People") { filters.selectedPersonIDs.removeAll() }
                }
                if !filters.selectedAlbumIDs.isEmpty {
                    removableToken("\(filters.selectedAlbumIDs.count) Albums") { filters.selectedAlbumIDs.removeAll() }
                }
                if !filters.selectedTagIDs.isEmpty {
                    removableToken("\(filters.selectedTagIDs.count) Tags") { filters.selectedTagIDs.removeAll() }
                }
                Button("Clear All") {
                    Haptics.selection()
                    filters.resetAll()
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

                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Recent")
                                .font(.title3.bold())
                            Spacer()
                            Button("Clear") {
                                recentQueries = []
                                UserDefaults.standard.removeObject(forKey: recentKey)
                            }
                            .font(.subheadline)
                        }
                        .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentQueries, id: \.self) { term in
                                    Button {
                                        Haptics.selection()
                                        query = term
                                    } label: {
                                        Label(term, systemImage: "clock.arrow.circlepath")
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
                                                maxPixelSize: 180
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

                if !exploreCities.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Places")
                            .font(.title3.bold())
                            .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(exploreCities.prefix(12)) { cityAsset in
                                    if let city = cityAsset.exifInfo?.city, !city.isEmpty {
                                        Button {
                                            Haptics.selection()
                                            filters.city = city
                                        } label: {
                                            ZStack(alignment: .bottomLeading) {
                                                AsyncAssetImage(
                                                    resourceID: cityAsset.id,
                                                    variant: .thumbnail,
                                                    thumbhash: cityAsset.thumbhash,
                                                    maxPixelSize: 320
                                                )
                                                LinearGradient(
                                                    colors: [.black.opacity(0.68), .clear],
                                                    startPoint: .bottom,
                                                    endPoint: .center
                                                )
                                                Text(city)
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
                            HStack(spacing: 8) {
                                ForEach(cameraModels.prefix(10), id: \.self) { model in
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

                VStack(alignment: .leading, spacing: 10) {
                    Text("Suggested Searches")
                        .font(.title3.bold())
                        .padding(.horizontal, 16)

                    let suggestions = ["Sunset", "Mountains", "Architecture", "Kyoto", "Aurora", "Ocean"]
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
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Results Grid

    private var searchResultsView: some View {
        VStack(spacing: 0) {
            quickControlsBar

            if isSearching && results.isEmpty {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasSearched && results.isEmpty {
                ContentUnavailableView {
                    Label(
                        errorMessage == nil ? "No Matching Photos" : "Search Failed",
                        systemImage: errorMessage == nil ? "magnifyingglass" : "exclamationmark.triangle"
                    )
                } description: {
                    Text(errorMessage ?? "Try adjusting your search text or active filters.")
                } actions: {
                    if filters.hasAnyFilter {
                        Button("Clear Filters") {
                            filters.resetAll()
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
                                            maxPixelSize: 360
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

                    if hasNextPage {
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
            }
        }
        .background(Color(.systemBackground))
    }

    // MARK: - Search Execution

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        searchID = UUID()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !filters.hasAnyFilter {
            results = []
            hasSearched = false
            hasNextPage = false
            isSearching = false
            return
        }

        searchTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            await executeSearch(term: trimmed, page: 1, append: false)
        }
    }

    private func loadNextPage() async {
        guard hasNextPage, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        await executeSearch(term: trimmed, page: currentPage + 1, append: true)
    }

    private func executeSearch(term: String, page: Int, append: Bool) async {
        guard let client = appState.activeClient else { return }
        let id = searchID
        if !append { isSearching = true }
        defer { if !append, id == searchID { isSearching = false } }

        // The pickers offer whole days: from the start of the first to the end of the last.
        let calendar = Calendar.current
        let takenAfterISO = filters.useTakenAfter
            ? ImmichDateParser.iso8601String(from: calendar.startOfDay(for: filters.takenAfter))
            : nil
        let dayAfterLast = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: filters.takenBefore))
        let takenBeforeISO = filters.useTakenBefore ? dayAfterLast.map(ImmichDateParser.iso8601String(from:)) : nil
        let visibility: AssetVisibility? = filters.archivedOnly ? .archive : nil
        let personIDs = filters.selectedPersonIDs.isEmpty ? nil : Array(filters.selectedPersonIDs)
        let albumIDs = filters.selectedAlbumIDs.isEmpty ? nil : Array(filters.selectedAlbumIDs)
        let tagIDs = filters.selectedTagIDs.isEmpty ? nil : Array(filters.selectedTagIDs)

        do {
            let response: SearchResponse
            if !term.isEmpty && filters.mode == .context {
                response = try await client.smartSearch(
                    SmartSearchRequest(
                        query: term,
                        type: filters.mediaType.assetType,
                        isFavorite: filters.favoritesOnly ? true : nil,
                        isMotion: filters.motionOnly ? true : nil,
                        isNotInAlbum: filters.notInAlbumOnly ? true : nil,
                        visibility: visibility,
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
                        size: 60
                    )
                )
            } else {
                response = try await client.metadataSearch(
                    MetadataSearchRequest(
                        ocr: (!term.isEmpty && filters.mode == .ocr) ? term : nil,
                        description: (!term.isEmpty && filters.mode == .description) ? term : nil,
                        originalFileName: (!term.isEmpty && filters.mode == .filename) ? term : nil,
                        type: filters.mediaType.assetType,
                        isFavorite: filters.favoritesOnly ? true : nil,
                        isMotion: filters.motionOnly ? true : nil,
                        isNotInAlbum: filters.notInAlbumOnly ? true : nil,
                        visibility: visibility ?? .timeline,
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
                        size: 60
                    )
                )
            }

            if !Task.isCancelled, id == searchID {
                errorMessage = nil
                if append {
                    let known = Set(results.map(\.id))
                    results.append(contentsOf: response.assets.items.filter { !known.contains($0.id) })
                } else {
                    results = response.assets.items
                }
                currentPage = page
                hasNextPage = response.assets.nextPage != nil
                hasSearched = true
            }
        } catch {
            guard !Task.isCancelled, id == searchID else { return }
            if append {
                appState.showError(error)
            } else {
                results = []
                hasNextPage = false
                hasSearched = true
                errorMessage = error.localizedDescription
            }
        }
    }

    private func recordRecent(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = recentQueries.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        recentQueries = Array(updated.prefix(8))
        UserDefaults.standard.set(recentQueries, forKey: recentKey)
    }
}
