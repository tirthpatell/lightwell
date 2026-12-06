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

    var body: some View {
        NavigationStack {
            List {
                dateAndFileSection
                descriptionSection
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
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if !hasInitializedDescription {
                    descriptionText = asset?.exifInfo?.description ?? ""
                    hasInitializedDescription = true
                }
            }
            .onChange(of: asset?.id) { _, _ in
                descriptionText = asset?.exifInfo?.description ?? ""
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
            appState.showToast("Caption saved")
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }
}
