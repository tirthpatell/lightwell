import LightwellApple
import LightwellCore
import SwiftUI

enum SearchQueryMode: String, Codable, CaseIterable, Identifiable {
    case context = "Smart"
    case ocr = "OCR Text"
    case filename = "Filename"
    case description = "Caption"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .context: return "sparkles"
        case .ocr: return "doc.text.viewfinder"
        case .filename: return "doc"
        case .description: return "text.bubble"
        }
    }

    var placeholder: String {
        switch self {
        case .context: return "Search scenes, objects, colors…"
        case .ocr: return "Search text inside photos (OCR)…"
        case .filename: return "Search original filename…"
        case .description: return "Search photo captions…"
        }
    }
}

enum SearchMediaTypeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case videos = "Videos"

    var id: String { rawValue }

    var assetType: AssetType? {
        switch self {
        case .all: return nil
        case .photos: return .image
        case .videos: return .video
        }
    }
}

extension AppState {
    /// The kinds of search this server can do.
    var searchModes: [SearchQueryMode] {
        SearchQueryMode.allCases.filter { mode in
            switch mode {
            case .context: supportsSmartSearch
            case .ocr: serverFeatures.ocr
            case .filename, .description: true
            }
        }
    }

    var defaultSearchMode: SearchQueryMode { supportsSmartSearch ? .context : .filename }

    func searchMode(for filters: SearchFilterState) -> SearchQueryMode {
        guard let mode = filters.mode, searchModes.contains(mode) else { return defaultSearchMode }
        return mode
    }
}

struct SearchFilterState: Equatable {
    /// Nil is the server's default.
    var mode: SearchQueryMode?
    var mediaType: SearchMediaTypeFilter = .all
    var favoritesOnly = false
    var motionOnly = false
    // The server ignores "not in any album" when an album is given.
    var notInAlbumOnly = false {
        didSet { if notInAlbumOnly { selectedAlbumIDs = [] } }
    }
    var archivedOnly = false

    var country = ""
    var state = ""
    var city = ""

    var cameraMake = ""
    var cameraModel = ""
    var lensModel = ""

    var selectedPersonIDs: Set<String> = []
    var selectedAlbumIDs: Set<String> = [] {
        didSet { if !selectedAlbumIDs.isEmpty { notInAlbumOnly = false } }
    }
    var selectedTagIDs: Set<String> = []

    var useTakenAfter = false
    var takenAfter = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    var useTakenBefore = false
    var takenBefore = Date()

    var rating: Int? = nil

    var activeAdvancedCount: Int {
        var count = 0
        if motionOnly { count += 1 }
        if notInAlbumOnly { count += 1 }
        if archivedOnly { count += 1 }
        if !country.isEmpty { count += 1 }
        if !state.isEmpty { count += 1 }
        if !city.isEmpty { count += 1 }
        if !cameraMake.isEmpty { count += 1 }
        if !cameraModel.isEmpty { count += 1 }
        if !lensModel.isEmpty { count += 1 }
        if !selectedPersonIDs.isEmpty { count += 1 }
        if !selectedAlbumIDs.isEmpty { count += 1 }
        if !selectedTagIDs.isEmpty { count += 1 }
        if useTakenAfter || useTakenBefore { count += 1 }
        if rating != nil { count += 1 }
        return count
    }

    var hasAnyFilter: Bool {
        mediaType != .all || favoritesOnly || activeAdvancedCount > 0
    }

    var visibility: AssetVisibility { archivedOnly ? .archive : .timeline }

    /// The first moment of the first day, in the wall-clock time photos carry (`Asset.localDateTime`).
    var firstMoment: Date? { useTakenAfter ? Self.wallClockMidnight(of: takenAfter) : nil }

    /// The first moment after the last day.
    var endMoment: Date? { useTakenBefore ? Self.wallClockMidnight(of: takenBefore, addingDays: 1) : nil }

    func matchesDates(_ asset: Asset) -> Bool {
        guard useTakenAfter || useTakenBefore,
              let date = ImmichDateParser.parse(asset.localDateTime) ?? ImmichDateParser.parse(asset.fileCreatedAt)
        else { return true }
        return date >= firstMoment ?? .distantPast && date < endMoment ?? .distantFuture
    }

    private static func wallClockMidnight(of date: Date, addingDays days: Int = 0) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        calendar.timeZone = .gmt
        return calendar.date(from: day)?.addingTimeInterval(Double(days) * 86_400)
    }
}

/// Full Immich search filter sheet powered by live `/api/search/suggestions`.
struct SearchFilterSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @Binding var filters: SearchFilterState

    @State private var countries: [String] = []
    @State private var states: [String] = []
    @State private var cities: [String] = []
    @State private var makes: [String] = []
    @State private var models: [String] = []
    @State private var lenses: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                modeMediaAndPlaceSections
                cameraAndDateSections
                ratingAndListSections
            }
            .navigationTitle("Search Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        Haptics.selection()
                        filters = SearchFilterState()
                    }
                    .disabled(!filters.hasAnyFilter && modeSelection.wrappedValue == appState.defaultSearchMode)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        Haptics.lightImpact()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task { await loadCountriesAndMakes() }
            .task(id: [filters.country, filters.state]) { await loadStatesAndCities() }
            .task(id: [filters.cameraMake, filters.cameraModel]) { await loadModelsAndLenses() }
            .onChange(of: filters.country) {
                filters.state = ""
                filters.city = ""
            }
            .onChange(of: filters.state) { filters.city = "" }
            .onChange(of: filters.cameraMake) {
                filters.cameraModel = ""
                filters.lensModel = ""
            }
            .onChange(of: filters.cameraModel) { filters.lensModel = "" }
        }
    }

    // Split up: in one piece the form takes the compiler too long.
    @ViewBuilder
    private var modeMediaAndPlaceSections: some View {
        Section("Search Mode") {
            Picker("Mode", selection: modeSelection) {
                ForEach(appState.searchModes) { mode in
                    Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }

        Section("Media & Flags") {
            Picker("Media Type", selection: $filters.mediaType) {
                ForEach(SearchMediaTypeFilter.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Favorites Only", isOn: $filters.favoritesOnly)
            Toggle("Motion / Live Photos", isOn: $filters.motionOnly)
            Toggle("Not in Any Album", isOn: $filters.notInAlbumOnly)
            Toggle("Archived Only", isOn: $filters.archivedOnly)
        }

        Section("Place") {
            suggestionPicker("Country", selection: $filters.country, options: countries)
            suggestionPicker("State / Region", selection: $filters.state, options: states)
            suggestionPicker("City", selection: $filters.city, options: cities)
        }
    }

    @ViewBuilder
    private var cameraAndDateSections: some View {
        Section("Camera & Lens") {
            suggestionPicker("Camera Make", selection: $filters.cameraMake, options: makes)
            suggestionPicker("Camera Model", selection: $filters.cameraModel, options: models)
            suggestionPicker("Lens", selection: $filters.lensModel, options: lenses)
        }

        Section {
            Toggle("From", isOn: $filters.useTakenAfter)
            if filters.useTakenAfter {
                DatePicker("First Day", selection: $filters.takenAfter, displayedComponents: .date)
            }
            Toggle("Until", isOn: $filters.useTakenBefore)
            if filters.useTakenBefore {
                DatePicker("Last Day", selection: $filters.takenBefore, displayedComponents: .date)
            }
        } header: {
            Text("Date Taken")
        } footer: {
            Text("Both days are included, by the local date where each photo was taken.")
        }
    }

    @ViewBuilder
    private var ratingAndListSections: some View {
        Section("Rating") {
            HStack(spacing: 12) {
                Text("Stars")
                Spacer()
                ForEach(1...5, id: \.self) { star in
                    Button {
                        Haptics.selection()
                        filters.rating = (filters.rating == star) ? nil : star
                    } label: {
                        Image(systemName: (filters.rating ?? 0) >= star ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle((filters.rating ?? 0) >= star ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(star) \(star == 1 ? "Star" : "Stars")")
                }
            }
        }

        if !appState.people.isEmpty || appState.loadState(of: .people) != .loaded {
            Section {
                NavigationLink {
                    PeopleFilterPage(selection: $filters.selectedPersonIDs)
                } label: {
                    LabeledContent("People", value: filters.selectedPersonIDs.isEmpty
                        ? "Any"
                        : "\(filters.selectedPersonIDs.count) selected")
                }
            }
        }

        if !appState.albums.isEmpty {
            Section("Albums") {
                ForEach(appState.albums) { album in
                    multiSelectRow(
                        title: album.albumName,
                        isSelected: filters.selectedAlbumIDs.contains(album.id)
                    ) {
                        toggle(&filters.selectedAlbumIDs, id: album.id)
                    }
                }
            }
        }

        if !appState.tags.isEmpty {
            Section("Tags") {
                ForEach(appState.tags) { tag in
                    multiSelectRow(
                        title: tag.displayName,
                        isSelected: filters.selectedTagIDs.contains(tag.id)
                    ) {
                        toggle(&filters.selectedTagIDs, id: tag.id)
                    }
                }
            }
        }
    }

    private var modeSelection: Binding<SearchQueryMode> {
        Binding {
            appState.searchMode(for: filters)
        } set: {
            filters.mode = $0
        }
    }

    private func suggestionPicker(_ title: String, selection: Binding<String>, options: [String]) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag("")
            // The current choice must be in the list while the options load.
            if !selection.wrappedValue.isEmpty, !options.contains(selection.wrappedValue) {
                Text(selection.wrappedValue).tag(selection.wrappedValue)
            }
            ForEach(options, id: \.self) { opt in
                Text(opt).tag(opt)
            }
        }
    }

    private func multiSelectRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                SelectionCheckmark(isSelected: isSelected)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggle(_ set: inout Set<String>, id: String) {
        Haptics.selection()
        set.formSymmetricDifference([id])
    }

    private func loadCountriesAndMakes() async {
        guard let client = appState.activeClient else { return }
        async let countryTask = try? client.fetchSearchSuggestions(type: .country)
        async let makeTask = try? client.fetchSearchSuggestions(type: .cameraMake)
        let (newCountries, newMakes) = await (countryTask, makeTask)
        guard !Task.isCancelled else { return }
        countries = newCountries ?? []
        makes = newMakes ?? []
    }

    private func loadStatesAndCities() async {
        guard let client = appState.activeClient else { return }
        let country = filters.country.nilIfBlank
        let state = filters.state.nilIfBlank
        async let stateTask = try? client.fetchSearchSuggestions(type: .state, country: country)
        async let cityTask = try? client.fetchSearchSuggestions(type: .city, country: country, state: state)
        let (newStates, newCities) = await (stateTask, cityTask)
        // Another choice was made meanwhile: its own lists are on the way.
        guard !Task.isCancelled else { return }
        states = newStates ?? []
        cities = newCities ?? []
    }

    private func loadModelsAndLenses() async {
        guard let client = appState.activeClient else { return }
        let make = filters.cameraMake.nilIfBlank
        let model = filters.cameraModel.nilIfBlank
        async let modelTask = try? client.fetchSearchSuggestions(type: .cameraModel, make: make)
        async let lensTask = try? client.fetchSearchSuggestions(type: .cameraLensModel, make: make, model: model)
        let (newModels, newLenses) = await (modelTask, lensTask)
        guard !Task.isCancelled else { return }
        models = newModels ?? []
        lenses = newLenses ?? []
    }
}

private struct SelectionCheckmark: View {
    let isSelected: Bool

    var body: some View {
        if isSelected {
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(Color.accentColor)
        }
    }
}

private struct PeopleFilterPage: View {
    @Environment(AppState.self) private var appState

    @Binding var selection: Set<String>
    @State private var searchText = ""

    private var people: [Person] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return appState.people }
        return appState.people.filter { $0.name.localizedStandardContains(term) }
    }

    var body: some View {
        Group {
            if appState.people.isEmpty {
                ListPlaceholder(list: .people) {
                    ContentUnavailableView(
                        "No People Found",
                        systemImage: "person.2",
                        description: Text("Faces recognized by your Immich server will appear here.")
                    )
                }
            } else {
                let matches = people
                List(matches) { person in
                    row(for: person)
                }
                .overlay {
                    if matches.isEmpty { ContentUnavailableView.search(text: searchText) }
                }
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search by name"
                )
            }
        }
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear") {
                    Haptics.selection()
                    selection = []
                }
                .disabled(selection.isEmpty)
            }
        }
    }

    private func row(for person: Person) -> some View {
        let isSelected = selection.contains(person.id)
        return Button {
            Haptics.selection()
            selection.formSymmetricDifference([person.id])
        } label: {
            HStack(spacing: 12) {
                AsyncAssetImage(
                    resourceID: person.id,
                    variant: .personThumbnail,
                    thumbhash: nil,
                    maxPixelSize: 180,
                    version: person.updatedAt
                )
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                Text(person.displayName)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                SelectionCheckmark(isSelected: isSelected)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
