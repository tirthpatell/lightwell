import LightwellApple
import LightwellCore
import SwiftUI

enum SearchMediaFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case videos = "Videos"
    case favorites = "Favorites"

    var id: String { rawValue }
}

/// Smart CLIP + Metadata search with filter chips, recent history, and explore empty state.
struct SearchScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var query = ""
    @State private var selectedFilter: SearchMediaFilter = .all
    @State private var results: [Asset] = []
    @State private var exploreCities: [Asset] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var recentQueries: [String] = []
    @State private var searchTask: Task<Void, Never>?

    private let recentKey = "lightwell.recentSearches.v1"

    private let resultColumns = [
        GridItem(.adaptive(minimum: 110, maximum: 180), spacing: 2)
    ]

    var body: some View {
        Group {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedFilter == .all {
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
            prompt: "Search photos, places, cameras…"
        )
        .onSubmit(of: .search) {
            recordRecent(query)
            triggerSearch(immediate: true)
        }
        .onChange(of: query) { _, _ in
            triggerSearch(immediate: false)
        }
        .onChange(of: selectedFilter) { _, _ in
            triggerSearch(immediate: true)
        }
        .task {
            recentQueries = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
            if let client = appState.activeClient {
                exploreCities = (try? await client.fetchCities()) ?? []
            }
        }
    }

    private var filterChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchMediaFilter.allCases) { filter in
                    Button {
                        withAnimation(.snappy) { selectedFilter = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                selectedFilter == filter
                                    ? Color.accentColor
                                    : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(selectedFilter == filter ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var exploreEmptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                filterChipBar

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
                                        TimelineScreen(
                                            title: person.displayName,
                                            filter: .person(id: person.id)
                                        )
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
                                            query = city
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

                VStack(alignment: .leading, spacing: 10) {
                    Text("Suggested Searches")
                        .font(.title3.bold())
                        .padding(.horizontal, 16)

                    let suggestions = ["Sunset", "Mountains", "Architecture", "Kyoto", "Aurora", "Ocean"]
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(suggestions, id: \.self) { term in
                            Button {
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

    private var searchResultsView: some View {
        VStack(spacing: 0) {
            filterChipBar

            if isSearching && results.isEmpty {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasSearched && results.isEmpty {
                ContentUnavailableView.search(text: query)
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
                }
            }
        }
        .background(Color(.systemBackground))
    }

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && selectedFilter == .all {
            results = []
            hasSearched = false
            isSearching = false
            return
        }

        searchTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
            }
            await executeSearch(term: trimmed)
        }
    }

    private func executeSearch(term: String) async {
        guard let client = appState.activeClient else { return }
        isSearching = true
        defer { isSearching = false }

        let typeFilter: AssetType? = switch selectedFilter {
        case .photos: .image
        case .videos: .video
        case .all, .favorites: nil
        }
        let favFilter: Bool? = (selectedFilter == .favorites) ? true : nil

        do {
            var found: [Asset] = []
            if !term.isEmpty {
                // 1. Try Smart Search (CLIP semantic search)
                if let smart = try? await client.smartSearch(
                    SmartSearchRequest(query: term, type: typeFilter, isFavorite: favFilter, size: 80)
                ) {
                    found = smart.assets.items
                }
                // 2. Supplement with city / camera / filename metadata search if smart search returned empty
                if found.isEmpty {
                    let byCity = try? await client.metadataSearch(
                        MetadataSearchRequest(type: typeFilter, isFavorite: favFilter, city: term, size: 80)
                    )
                    if let items = byCity?.assets.items, !items.isEmpty {
                        found = items
                    } else {
                        let byFile = try? await client.metadataSearch(
                            MetadataSearchRequest(type: typeFilter, isFavorite: favFilter, originalFileName: term, size: 80)
                        )
                        found = byFile?.assets.items ?? []
                    }
                }
            } else {
                let meta = try await client.metadataSearch(
                    MetadataSearchRequest(type: typeFilter, isFavorite: favFilter, size: 120)
                )
                found = meta.assets.items
            }

            if !Task.isCancelled {
                results = found
                hasSearched = true
            }
        } catch {
            if !Task.isCancelled {
                results = []
                hasSearched = true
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
