import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

/// EXIF, camera, description, people, and MapKit location inspector sheet.
struct AssetInspectorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let item: TimelineItem
    let asset: Asset?
    let onAssetUpdated: (Asset) -> Void

    @State private var descriptionText = ""
    @State private var isSavingDescription = false
    @State private var hasInitializedDescription = false
    @State private var ocrBoxes: [AssetOCRBox] = []
    @State private var currentRating: Int = 0
    @State private var showEditDateLocation = false

    var body: some View {
        NavigationStack {
            List {
                dateAndFileSection
                ratingSection
                descriptionSection
                if !ocrBoxes.isEmpty {
                    ocrSection
                }
                if let exif = asset?.exifInfo, exif.cameraSummary != nil || !exif.exposureSpecs.isEmpty {
                    cameraSection(exif)
                }
                if let exif = asset?.exifInfo, exif.hasCoordinates,
                   let lat = exif.latitude, let lon = exif.longitude
                {
                    locationSection(lat: lat, lon: lon, title: exif.locationSummary)
                }
                if let people = asset?.people, !people.isEmpty {
                    peopleSection(people)
                }
                if !appState.tags.isEmpty || !(asset?.tags ?? []).isEmpty {
                    tagsSection
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Adjust") {
                        Haptics.selection()
                        showEditDateLocation = true
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showEditDateLocation) {
                EditDateLocationSheet(item: item, asset: asset) { updated in
                    onAssetUpdated(updated)
                }
            }
            .onAppear {
                if !hasInitializedDescription {
                    descriptionText = asset?.exifInfo?.description ?? ""
                    currentRating = asset?.exifInfo?.rating ?? 0
                    hasInitializedDescription = true
                }
            }
            .onChange(of: asset?.id) { _, _ in
                descriptionText = asset?.exifInfo?.description ?? ""
                currentRating = asset?.exifInfo?.rating ?? 0
            }
            .task(id: item.id) {
                guard let client = appState.activeClient else { return }
                if let boxes = try? await client.fetchAssetOCR(id: item.id) {
                    ocrBoxes = boxes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                }
            }
        }
    }

    private var dateAndFileSection: some View {
        Section {
            if let date = asset?.captureDate ?? ImmichDateParser.parse(item.fileCreatedAt) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(date.formatted(date: .complete, time: .shortened))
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
                let mpStr = mp >= 0.5 ? String(format: "%.1f MP • ", mp) : ""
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

    private var ratingSection: some View {
        Section("Rating") {
            HStack(spacing: 12) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        Task { await updateRating(star == currentRating ? 0 : star) }
                    } label: {
                        Image(systemName: currentRating >= star ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(currentRating >= star ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(star) \(star == 1 ? "Star" : "Stars")")
                }
                Spacer()
                if currentRating > 0 {
                    Text("\(currentRating) / 5")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var ocrSection: some View {
        let joinedText = ocrBoxes.map(\.text).joined(separator: " ")
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(joinedText)
                    .font(.subheadline)
                    .textSelection(.enabled)

                Button {
                    UIPasteboard.general.string = joinedText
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

    private func updateRating(_ newRating: Int) async {
        guard let client = appState.activeClient else { return }
        Haptics.selection()
        currentRating = newRating
        do {
            let updated = try await client.updateAsset(
                id: item.id,
                update: UpdateAssetRequest(rating: newRating)
            )
            onAssetUpdated(updated)
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private var descriptionSection: some View {
        Section("Caption") {
            HStack(alignment: .center, spacing: 10) {
                TextField("Add a caption…", text: $descriptionText, axis: .vertical)
                    .lineLimit(1...4)
                if descriptionText != (asset?.exifInfo?.description ?? "") {
                    Button(isSavingDescription ? "Saving…" : "Save") {
                        Task { await saveDescription() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(isSavingDescription)
                }
            }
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
                                maxPixelSize: 160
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

    private var tagsSection: some View {
        let assignedIDs = Set((asset?.tags ?? []).map(\.id))
        return Section("Tags") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(appState.tags) { tag in
                        let isAssigned = assignedIDs.contains(tag.id)
                        Button {
                            Task { await toggleTag(tag, assigned: isAssigned) }
                        } label: {
                            Label(tag.name, systemImage: isAssigned ? "tag.fill" : "tag")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    isAssigned ? Color.accentColor : Color(.tertiarySystemFill),
                                    in: Capsule()
                                )
                                .foregroundStyle(isAssigned ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
    }

    private func toggleTag(_ tag: Tag, assigned: Bool) async {
        guard let client = appState.activeClient else { return }
        Haptics.selection()
        do {
            if assigned {
                _ = try await client.untagAssets(tagID: tag.id, assetIDs: [item.id])
            } else {
                _ = try await client.tagAssets(tagID: tag.id, assetIDs: [item.id])
            }
            if let refreshed = try? await client.fetchAsset(id: item.id) {
                onAssetUpdated(refreshed)
            }
            Haptics.success()
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func saveDescription() async {
        guard let client = appState.activeClient else { return }
        isSavingDescription = true
        defer { isSavingDescription = false }
        do {
            let updated = try await client.updateAsset(
                id: item.id,
                update: UpdateAssetRequest(description: descriptionText)
            )
            onAssetUpdated(updated)
            Haptics.success()
            appState.showToast("Caption saved", icon: "checkmark.circle.fill")
        } catch {
            Haptics.error()
            appState.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}
