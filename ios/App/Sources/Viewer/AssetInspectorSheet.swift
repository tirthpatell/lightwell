import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

/// EXIF, camera, description, people, and MapKit location inspector sheet.
struct AssetInspectorSheet: View {
    private enum Page: Hashable { case tags }

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let item: TimelineItem
    let asset: Asset?
    /// Shown instead of the asset's own date and place while the server still works on them.
    let entered: EnteredMetadata?
    /// False for other people's photos and for those in the Trash.
    let canEdit: Bool
    /// Fetches the details and hands them to the viewer, which passes them back in `asset`.
    let loadDetails: () async throws -> Void
    let onAssetUpdated: (Asset) -> Void
    let onMetadataEntered: (Asset, EnteredMetadata) -> Void
    let onTagsChanged: () async -> Void

    /// What was typed; nil while the caption is untouched.
    @State private var captionDraft: String?
    @State private var isSavingCaption = false
    @State private var captionError: String?
    @State private var ocrText = ""
    /// The tapped rating while it is being saved.
    @State private var savingRating: Int?
    @State private var loadError: String?
    @State private var showEditDateLocation = false

    private var savedCaption: String { asset?.exifInfo?.description ?? "" }
    private var hasUnsavedCaption: Bool { captionDraft.map { $0 != savedCaption } ?? false }
    private var visiblePeople: [Person] { asset?.people?.filter { $0.isHidden != true } ?? [] }

    var body: some View {
        NavigationStack {
            List {
                dateAndFileSection
                if asset == nil {
                    detailsPlaceholder
                } else {
                    ratingSection
                    captionSection
                }
                if !ocrText.isEmpty {
                    ocrSection
                }
                if let exif = asset?.exifInfo, exif.cameraSummary != nil || !exif.exposureSpecs.isEmpty {
                    cameraSection(exif)
                }
                if let exif = asset?.exifInfo, exif.hasCoordinates,
                   let lat = exif.latitude, let lon = exif.longitude
                {
                    locationSection(lat: lat, lon: lon, title: entered.placeName(or: exif.locationSummary))
                }
                if !visiblePeople.isEmpty {
                    peopleSection(visiblePeople)
                }
                tagsSection
            }
            .navigationDestination(for: Page.self) { _ in
                AssetTagsPage(assetID: item.id, assigned: asset?.tags ?? [], onChanged: onTagsChanged)
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canEdit, asset != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Adjust") {
                            Haptics.selection()
                            showEditDateLocation = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Task { if await saveCaption() { dismiss() } }
                    }
                    .disabled(isSavingCaption)
                }
            }
            .sheet(isPresented: $showEditDateLocation) {
                if let asset {
                    EditDateLocationSheet(asset: asset, entered: entered, onSaved: onMetadataEntered)
                }
            }
            .alert(
                "Caption Not Saved",
                isPresented: Binding(get: { captionError != nil }, set: { if !$0 { captionError = nil } })
            ) {
                Button("Discard Caption", role: .destructive) {
                    captionDraft = nil
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text(captionError ?? "")
            }
            .task(id: item.id) {
                if asset == nil { await loadMissingDetails() }
            }
            .task(id: item.id) {
                ocrText = ""
                guard let client = appState.activeClient else { return }
                ocrText = (try? await client.fetchAssetOCR(id: item.id))?.readingOrderText ?? ""
            }
        }
        .interactiveDismissDisabled(hasUnsavedCaption)
    }

    private func loadMissingDetails() async {
        loadError = nil
        do {
            try await loadDetails()
        } catch {
            if !(error is CancellationError) { loadError = error.localizedDescription }
        }
    }

    private var detailsPlaceholder: some View {
        Section {
            if let loadError {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Details Not Loaded")
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Try Again") { Task { await loadMissingDetails() } }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading Details…")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var dateAndFileSection: some View {
        Section {
            if let date = entered?.date ?? asset?.captureDate ?? item.captureDate {
                VStack(alignment: .leading, spacing: 3) {
                    Text(date.wallClockFormatted(date: .complete, time: .shortened))
                        .font(.headline)
                    if let tz = asset?.exifInfo?.timeZone {
                        Text(tz)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            if let filename = asset?.originalFileName {
                LabeledContent("Filename", value: filename)
            }

            if let w = asset?.pixelWidth, let h = asset?.pixelHeight, w > 0, h > 0 {
                let mp = Double(w * h) / 1_000_000.0
                let mpStr = mp >= 0.5 && !item.isVideo ? String(format: "%.1f MP • ", mp) : ""
                LabeledContent("Dimensions", value: "\(mpStr)\(w) × \(h)")
            }

            if let size = asset?.exifInfo?.fileSizeInByte {
                LabeledContent("File Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }

            if item.isVideo, let duration = asset?.duration ?? item.duration, duration.seconds > 0 {
                LabeledContent("Duration", value: duration.formattedBadge)
            }
        }
    }

    @ViewBuilder
    private var ratingSection: some View {
        let rating = savingRating ?? asset?.exifInfo?.rating ?? 0
        if canEdit || rating > 0 {
            Section("Rating") {
                HStack(spacing: 12) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            Task { await updateRating(star == rating ? 0 : star) }
                        } label: {
                            Image(systemName: rating >= star ? "star.fill" : "star")
                                .font(.title3)
                                .foregroundStyle(rating >= star ? .orange : .secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(counted(star, "Star"))
                    }
                    .allowsHitTesting(canEdit)
                    Spacer()
                    if rating > 0 {
                        Text("\(rating) / 5")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var ocrSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(ocrText)
                    .font(.subheadline)
                    .textSelection(.enabled)

                Button {
                    UIPasteboard.general.string = ocrText
                    Haptics.success()
                    appState.showToast("Text copied", icon: "doc.on.doc")
                } label: {
                    Label("Copy Detected Text", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
        } header: {
            Label("Detected Text (OCR)", systemImage: "doc.text.viewfinder")
        }
    }

    private func updateRating(_ rating: Int) async {
        guard canEdit, savingRating == nil, let client = appState.activeClient else { return }
        Haptics.selection()
        savingRating = rating
        defer { savingRating = nil }
        do {
            let updated = try await client.updateAsset(id: item.id, update: UpdateAssetRequest(rating: rating))
            onAssetUpdated(updated)
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    @ViewBuilder
    private var captionSection: some View {
        if canEdit {
            Section("Caption") {
                HStack(alignment: .center, spacing: 10) {
                    TextField(
                        "Add a caption…",
                        text: Binding(get: { captionDraft ?? savedCaption }, set: { captionDraft = $0 }),
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                    .disabled(isSavingCaption)
                    if hasUnsavedCaption {
                        Button(isSavingCaption ? "Saving…" : "Save") {
                            Task { await saveCaption() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .disabled(isSavingCaption)
                    }
                }
            }
        } else if !savedCaption.isEmpty {
            Section("Caption") {
                Text(savedCaption)
                    .textSelection(.enabled)
            }
        }
    }

    /// True when nothing is left to save.
    @discardableResult
    private func saveCaption() async -> Bool {
        guard hasUnsavedCaption, let captionDraft, let client = appState.activeClient else { return true }
        isSavingCaption = true
        defer { isSavingCaption = false }
        do {
            let updated = try await client.updateAsset(
                id: item.id,
                update: UpdateAssetRequest(description: captionDraft)
            )
            onAssetUpdated(updated)
            self.captionDraft = nil
            Haptics.success()
            appState.showToast("Caption saved", icon: "checkmark.circle.fill")
            return true
        } catch {
            Haptics.error()
            captionError = error.localizedDescription
            return false
        }
    }

    private func cameraSection(_ exif: ExifInfo) -> some View {
        Section("Camera") {
            if let camera = exif.cameraSummary {
                HStack(spacing: 12) {
                    Image(systemName: "camera.aperture")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(camera)
                            .font(.headline)
                        if let lens = exif.lensModel, !lens.isEmpty {
                            Text(lens)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            let specs = exif.exposureSpecs
            if !specs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(specs, id: \.self) { spec in
                            Text(spec)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
        }
    }

    private func locationSection(lat: Double, lon: Double, title: String?) -> some View {
        let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let region = MKCoordinateRegion(
            center: coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )
        return Section("Location") {
            VStack(alignment: .leading, spacing: 8) {
                Map(initialPosition: .region(region), interactionModes: []) {
                    Marker(title ?? "Photo", coordinate: coordinate)
                }
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                // The initial position is read only once.
                .id("\(lat),\(lon)")

                if let title {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                }
                Text(String(format: "%.4f°, %.4f°", lat, lon))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func peopleSection(_ people: [Person]) -> some View {
        Section("People") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(people) { person in
                        VStack(spacing: 6) {
                            AsyncAssetImage(
                                resourceID: person.id,
                                variant: .personThumbnail,
                                thumbhash: nil,
                                maxPixelSize: 160,
                                version: person.updatedAt
                            )
                            .frame(width: 52, height: 52)
                            .clipShape(Circle())

                            Text(person.displayName)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .frame(width: 64)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var tagsSection: some View {
        if let asset {
            let tags = asset.tags ?? []
            if canEdit || !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags) { tag in
                        Label(tag.displayName, systemImage: "tag")
                    }
                    if canEdit {
                        NavigationLink(tags.isEmpty ? "Add Tag" : "Edit Tags", value: Page.tags)
                    }
                }
            }
        }
    }
}
