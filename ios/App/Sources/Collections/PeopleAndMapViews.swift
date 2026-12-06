import LightwellApple
import LightwellCore
import MapKit
import SwiftUI

// MARK: - People Grid

struct PeopleGridView: View {
    @Environment(AppState.self) private var appState

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 16)
    ]

    var body: some View {
        Group {
            if appState.people.isEmpty {
                ContentUnavailableView(
                    "No People Found",
                    systemImage: "person.2",
                    description: Text("Faces recognized by your Immich server will appear here.")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(appState.people) { person in
                            NavigationLink {
                                TimelineScreen(
                                    title: person.displayName,
                                    filter: .person(id: person.id),
                                    emptyIcon: "person.crop.circle",
                                    emptyTitle: "No Photos",
                                    emptyMessage: "Photos of \(person.displayName) will appear here."
                                )
                            } label: {
                                VStack(spacing: 8) {
                                    AsyncAssetImage(
                                        resourceID: person.id,
                                        variant: .personThumbnail,
                                        thumbhash: nil,
                                        maxPixelSize: 240
                                    )
                                    .frame(width: 88, height: 88)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

                                    Text(person.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle("People")
        .refreshable {
            await appState.refreshActiveAccountMetadata()
        }
    }
}

// MARK: - Interactive Map Explorer

struct MapExploreView: View {
    @Environment(AppState.self) private var appState

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedMarker: LightwellCore.MapMarker?

    var body: some View {
        ZStack(alignment: .bottom) {
            if appState.mapMarkers.isEmpty {
                ContentUnavailableView(
                    "No Geotagged Photos",
                    systemImage: "map",
                    description: Text("Photos with GPS coordinates will appear on this map.")
                )
            } else {
                Map(position: $cameraPosition) {
                    ForEach(appState.mapMarkers) { marker in
                        Annotation(
                            marker.city ?? "",
                            coordinate: CLLocationCoordinate2D(latitude: marker.lat, longitude: marker.lon)
                        ) {
                            Button {
                                selectedMarker = marker
                            } label: {
                                AsyncAssetImage(
                                    resourceID: marker.id,
                                    variant: .thumbnail,
                                    thumbhash: nil,
                                    maxPixelSize: 120
                                )
                                .environment(appState)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(.white, lineWidth: 2.5)
                                )
                                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .mapControls {
                    MapCompass()
                    MapScaleView()
                    MapUserLocationButton()
                }
                .ignoresSafeArea(edges: .bottom)

                if let marker = selectedMarker {
                    selectedMarkerCard(marker)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if appState.mapMarkers.isEmpty {
                await appState.refreshActiveAccountMetadata()
            }
        }
    }

    private func selectedMarkerCard(_ marker: LightwellCore.MapMarker) -> some View {
        HStack(spacing: 14) {
            AsyncAssetImage(
                resourceID: marker.id,
                variant: .thumbnail,
                thumbhash: nil,
                maxPixelSize: 200
            )
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(marker.city ?? marker.country ?? "Photo Location")
                    .font(.headline)
                    .lineLimit(1)
                if let subtitle = [marker.state, marker.country].compactMap({ $0 }).filter({ !$0.isEmpty }).joined(separator: ", ").nilIfEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button("Open") {
                let items = appState.mapMarkers.map {
                    TimelineItem(
                        id: $0.id,
                        fileCreatedAt: "",
                        isFavorite: false,
                        isVideo: false,
                        city: $0.city,
                        country: $0.country
                    )
                }
                let idx = items.firstIndex(where: { $0.id == marker.id }) ?? 0
                appState.activeViewer = ViewerPresentation(items: items, initialIndex: idx)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                withAnimation(.snappy) { selectedMarker = nil }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.title3)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
    }
}

// MARK: - Memories Card & Story Viewer

struct MemoryCardView: View {
    let memory: Memory

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let cover = memory.assets.first {
                AsyncAssetImage(
                    resourceID: cover.id,
                    variant: .preview,
                    thumbhash: cover.thumbhash,
                    maxPixelSize: 600
                )
            } else {
                Color(.secondarySystemFill)
            }

            LinearGradient(
                colors: [.black.opacity(0.75), .clear],
                startPoint: .bottom,
                endPoint: .center
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(memory.title)
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                if let sub = memory.subtitle {
                    Text(sub)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(14)
        }
        .frame(width: 240, height: 158)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
    }
}

struct MemoryStoryView: View {
    @Environment(\.dismiss) private var dismiss
    let memory: Memory
    @State private var index = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if !memory.assets.isEmpty {
                TabView(selection: $index) {
                    ForEach(Array(memory.assets.enumerated()), id: \.element.id) { idx, asset in
                        AsyncAssetImage(
                            resourceID: asset.id,
                            variant: .preview,
                            thumbhash: asset.thumbhash,
                            maxPixelSize: 2000,
                            contentMode: .fit
                        )
                        .ignoresSafeArea()
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
            }

            VStack {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(memory.title)
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        if let sub = memory.subtitle {
                            Text(sub)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Videos Utility Screen

struct VideosScreen: View {
    @Environment(AppState.self) private var appState

    @State private var videos: [Asset] = []
    @State private var isLoading = false

    private let columns = [
        GridItem(.adaptive(minimum: 112, maximum: 180), spacing: 2)
    ]

    var body: some View {
        Group {
            if isLoading && videos.isEmpty {
                ProgressView("Loading Videos…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if videos.isEmpty {
                ContentUnavailableView(
                    "No Videos",
                    systemImage: "video",
                    description: Text("Videos in your Immich library will appear here.")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(Array(videos.enumerated()), id: \.element.id) { idx, asset in
                            Button {
                                let items = videos.map { TimelineItem(asset: $0) }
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
                                        if let dur = asset.duration, dur.seconds > 0 {
                                            Text(dur.formattedBadge)
                                                .font(.caption2.monospacedDigit().weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                                .padding(6)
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
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadVideos()
        }
        .refreshable {
            await loadVideos()
        }
    }

    private func loadVideos() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        if let resp = try? await client.metadataSearch(MetadataSearchRequest(type: .video, size: 120)) {
            videos = resp.assets.items
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
