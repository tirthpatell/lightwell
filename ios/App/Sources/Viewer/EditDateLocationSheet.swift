import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

/// Edit capture date/time and GPS coordinates for an Immich asset (`PUT /api/assets/{id}`).
struct EditDateLocationSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let item: TimelineItem
    let asset: Asset?
    let onSaved: (Asset) -> Void

    @State private var date: Date
    @State private var updateDate = true
    @State private var updateLocation = false
    @State private var placeQuery = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var selectedCoordinate: CLLocationCoordinate2D?
    @State private var selectedPlaceName: String?
    @State private var isSaving = false

    init(item: TimelineItem, asset: Asset?, onSaved: @escaping (Asset) -> Void) {
        self.item = item
        self.asset = asset
        self.onSaved = onSaved
        let initialDate = asset?.captureDate ?? ImmichDateParser.parse(item.fileCreatedAt) ?? Date()
        _date = State(initialValue: initialDate)
        if let lat = asset?.exifInfo?.latitude, let lon = asset?.exifInfo?.longitude,
           asset?.exifInfo?.hasCoordinates == true
        {
            _selectedCoordinate = State(initialValue: CLLocationCoordinate2D(latitude: lat, longitude: lon))
            _selectedPlaceName = State(initialValue: asset?.exifInfo?.locationSummary)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Date & Time") {
                    Toggle("Adjust Capture Date", isOn: $updateDate)
                    if updateDate {
                        DatePicker("Captured", selection: $date, displayedComponents: [.date, .hourAndMinute])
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
                                .disabled(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !searchResults.isEmpty {
                            ForEach(Array(searchResults.prefix(5).enumerated()), id: \.offset) { _, mapItem in
                                Button {
                                    Haptics.selection()
                                    selectedCoordinate = mapItem.location.coordinate
                                    selectedPlaceName = mapItem.name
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
                    .disabled(isSaving || (!updateDate && (!updateLocation || selectedCoordinate == nil)))
                }
            }
        }
    }

    private func searchPlace() async {
        let trimmed = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        if let response = try? await MKLocalSearch(request: request).start() {
            searchResults = response.mapItems
        }
    }

    private func save() async {
        guard let client = appState.activeClient else { return }
        isSaving = true
        defer { isSaving = false }
        let payload = UpdateAssetRequest(
            dateTimeOriginal: updateDate ? ImmichDateParser.iso8601String(from: date) : nil,
            latitude: updateLocation ? selectedCoordinate?.latitude : nil,
            longitude: updateLocation ? selectedCoordinate?.longitude : nil
        )
        do {
            let updated = try await client.updateAsset(id: item.id, update: payload)
            Haptics.success()
            onSaved(updated)
            appState.notifyLibraryChanged()
            appState.showToast("Metadata updated", icon: "checkmark.circle.fill")
            dismiss()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}
