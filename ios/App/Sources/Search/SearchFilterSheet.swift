import LightwellApple
import LightwellCore
import SwiftUI

enum SearchQueryMode: String, CaseIterable, Identifiable {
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
        case .context: return "Search scenes, objects, places…"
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

struct SearchFilterState: Equatable {
    var mode: SearchQueryMode = .context
    var mediaType: SearchMediaTypeFilter = .all
    var favoritesOnly = false
    var motionOnly = false
    var notInAlbumOnly = false
    var archivedOnly = false

    var country = ""
    var state = ""
    var city = ""

    var cameraMake = ""
    var cameraModel = ""
    var lensModel = ""

    var selectedPersonIDs: Set<String> = []
    var selectedAlbumIDs: Set<String> = []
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

    mutating func resetAll() {
        let currentMode = mode
        self = SearchFilterState()
        self.mode = currentMode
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
                Section("Search Mode") {
                    Picker("Mode", selection: $filters.mode) {
                        ForEach(SearchQueryMode.allCases) { mode in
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

                Section("Camera & Lens") {
                    suggestionPicker("Camera Make", selection: $filters.cameraMake, options: makes)
                    suggestionPicker("Camera Model", selection: $filters.cameraModel, options: models)
                    suggestionPicker("Lens", selection: $filters.lensModel, options: lenses)
                }

                Section("Date Taken") {
                    Toggle("Taken After", isOn: $filters.useTakenAfter)
                    if filters.useTakenAfter {
                        DatePicker("After", selection: $filters.takenAfter, displayedComponents: .date)
                    }
                    Toggle("Taken Before", isOn: $filters.useTakenBefore)
                    if filters.useTakenBefore {
                        DatePicker("Before", selection: $filters.takenBefore, displayedComponents: .date)
                    }
                }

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

                if !appState.people.isEmpty {
                    Section("People") {
                        ForEach(appState.people.prefix(20)) { person in
                            multiSelectRow(
                                title: person.displayName,
                                isSelected: filters.selectedPersonIDs.contains(person.id)
                            ) {
                                toggle(&filters.selectedPersonIDs, id: person.id)
                            }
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
                                title: tag.name,
                                isSelected: filters.selectedTagIDs.contains(tag.id)
                            ) {
                                toggle(&filters.selectedTagIDs, id: tag.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Search Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        Haptics.selection()
                        filters.resetAll()
                    }
                    .disabled(!filters.hasAnyFilter)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        Haptics.lightImpact()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                await loadInitialSuggestions()
            }
            .onChange(of: filters.country) { _, _ in
                filters.state = ""
                filters.city = ""
                Task { await reloadLocationSuggestions() }
            }
            .onChange(of: filters.cameraMake) { _, _ in
                filters.cameraModel = ""
                Task { await reloadCameraSuggestions() }
            }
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
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private func toggle(_ set: inout Set<String>, id: String) {
        Haptics.selection()
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
    }

    private func loadInitialSuggestions() async {
        guard let client = appState.activeClient else { return }
        async let cTask = try? client.fetchSearchSuggestions(type: .country)
        async let sTask = try? client.fetchSearchSuggestions(type: .state, country: filters.country.nilIfBlank)
        async let cityTask = try? client.fetchSearchSuggestions(type: .city, country: filters.country.nilIfBlank, state: filters.state.nilIfBlank)
        async let makeTask = try? client.fetchSearchSuggestions(type: .cameraMake)
        async let modelTask = try? client.fetchSearchSuggestions(type: .cameraModel, make: filters.cameraMake.nilIfBlank)
        async let lensTask = try? client.fetchSearchSuggestions(type: .cameraLensModel, make: filters.cameraMake.nilIfBlank, model: filters.cameraModel.nilIfBlank)

        countries = (await cTask) ?? []
        states = (await sTask) ?? []
        cities = (await cityTask) ?? []
        makes = (await makeTask) ?? []
        models = (await modelTask) ?? []
        lenses = (await lensTask) ?? []
    }

    private func reloadLocationSuggestions() async {
        guard let client = appState.activeClient else { return }
        async let sTask = try? client.fetchSearchSuggestions(type: .state, country: filters.country.nilIfBlank)
        async let cityTask = try? client.fetchSearchSuggestions(type: .city, country: filters.country.nilIfBlank)
        states = (await sTask) ?? []
        cities = (await cityTask) ?? []
    }

    private func reloadCameraSuggestions() async {
        guard let client = appState.activeClient else { return }
        async let modelTask = try? client.fetchSearchSuggestions(type: .cameraModel, make: filters.cameraMake.nilIfBlank)
        async let lensTask = try? client.fetchSearchSuggestions(type: .cameraLensModel, make: filters.cameraMake.nilIfBlank)
        models = (await modelTask) ?? []
        lenses = (await lensTask) ?? []
    }
}

private extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
