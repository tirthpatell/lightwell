import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

/// What the user has just entered. The server's answer still has the old date and place name: background jobs
/// update them some seconds later.
struct EnteredMetadata {
    struct Place { var name: String? }

    let id = UUID()
    var date: Date?
    var place: Place?
}

extension EnteredMetadata? {
    func placeName(or saved: String?) -> String? {
        if let place = self?.place { place.name } else { saved }
    }
}

/// Edit capture date/time and GPS coordinates for an Immich asset (`PUT /api/assets/{id}`).
struct EditDateLocationSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let asset: Asset
    let onSaved: (Asset, EnteredMetadata) -> Void

    /// Wall-clock time encoded as UTC, like everywhere else; the picker runs in GMT to match.
    @State private var date: Date
    @State private var initialDate: Date
    @State private var updateDate = true
    @State private var updateLocation = false
    @State private var placeQuery = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var searchMessage: String?
    @State private var isSearching = false
    @State private var selectedCoordinate: CLLocationCoordinate2D?
    @State private var selectedPlaceName: String?
    @State private var hasPickedPlace = false
    @State private var isSaving = false

    init(asset: Asset, entered: EnteredMetadata?, onSaved: @escaping (Asset, EnteredMetadata) -> Void) {
        self.asset = asset
        self.onSaved = onSaved
        let initialDate = entered?.date ?? asset.captureDate ?? Date()
        _initialDate = State(initialValue: initialDate)
        _date = State(initialValue: initialDate)
        if let exif = asset.exifInfo, exif.hasCoordinates, let lat = exif.latitude, let lon = exif.longitude {
            _selectedCoordinate = State(initialValue: CLLocationCoordinate2D(latitude: lat, longitude: lon))
            _selectedPlaceName = State(initialValue: entered.placeName(or: exif.locationSummary))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Date & Time") {
                    Toggle("Adjust Capture Date", isOn: $updateDate)
                    if updateDate {
                        DatePicker("Captured", selection: $date, displayedComponents: [.date, .hourAndMinute])
                            .environment(\.timeZone, .gmt)
                    }
                }

                Section("Location") {
                    Toggle("Adjust Location", isOn: $updateLocation)
                    if updateLocation {
                        HStack {
                            TextField("Search city or place…", text: $placeQuery)
                                .submitLabel(.search)
                                .onSubmit { Task { await searchPlace() } }
                            Button("Find") { Task { await searchPlace() } }
                                .disabled(
                                    isSearching || placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                )
                        }

                        if isSearching {
                            ProgressView()
                        } else if let searchMessage {
                            Text(searchMessage)
                                .foregroundStyle(.secondary)
                        }

                        if !searchResults.isEmpty {
                            ForEach(Array(searchResults.prefix(5).enumerated()), id: \.offset) { _, mapItem in
                                Button {
                                    Haptics.selection()
                                    selectedCoordinate = mapItem.location.coordinate
                                    selectedPlaceName = mapItem.name
                                    hasPickedPlace = true
                                    searchResults = []
                                    placeQuery = mapItem.name ?? ""
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mapItem.name ?? "Location")
                                            .foregroundStyle(.primary)
                                        if let addr = mapItem.address?.shortAddress {
                                            Text(addr)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }

                        if let coord = selectedCoordinate {
                            let region = MKCoordinateRegion(
                                center: coord,
                                span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08)
                            )
                            Map(initialPosition: .region(region), interactionModes: []) {
                                Marker(selectedPlaceName ?? "Selected", coordinate: coord)
                            }
                            .frame(height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .id("\(coord.latitude)-\(coord.longitude)")

                            Text(String(format: "%.4f°, %.4f°", coord.latitude, coord.longitude))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Adjust Date & Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        Task { await save() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || (!changesDate && !changesPlace))
                }
            }
        }
    }

    private var changesDate: Bool { updateDate && date != initialDate }
    private var changesPlace: Bool { updateLocation && hasPickedPlace && selectedCoordinate != nil }

    private func searchPlace() async {
        let trimmed = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        searchResults = []
        searchMessage = nil
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        do {
            searchResults = try await MKLocalSearch(request: request).start().mapItems
            if searchResults.isEmpty { searchMessage = "No places found." }
        } catch {
            searchMessage = (error as? MKError)?.code == .placemarkNotFound
                ? "No places found."
                : "The search failed: \(error.localizedDescription)"
        }
    }

    private func save() async {
        guard let client = appState.activeClient else { return }
        isSaving = true
        defer { isSaving = false }
        let payload = UpdateAssetRequest(
            dateTimeOriginal: changesDate
                ? ImmichDateParser.iso8601String(wallClock: date, offset: asset.captureTimeZoneOffset)
                : nil,
            latitude: changesPlace ? selectedCoordinate?.latitude : nil,
            longitude: changesPlace ? selectedCoordinate?.longitude : nil
        )
        do {
            let updated = try await client.updateAsset(id: asset.id, update: payload)
            Haptics.success()
            onSaved(updated, EnteredMetadata(
                date: changesDate ? date : nil,
                place: changesPlace ? EnteredMetadata.Place(name: selectedPlaceName) : nil
            ))
            appState.showToast(changesPlace ? (changesDate ? "Date and location saved" : "Location saved") : "Date saved", icon: "checkmark.circle.fill")
            dismiss()
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}
