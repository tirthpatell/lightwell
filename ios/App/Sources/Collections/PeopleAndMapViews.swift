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
                                PersonDetailScreen(person: person)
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

// MARK: - Interactive Map Explorer (Viewport-Clustered for 100k+ Photos)

private struct MapPhotoCluster: Identifiable, Equatable, Sendable {
    let id: String
    let latitude: Double
    let longitude: Double
    let representative: LightwellCore.MapMarker
    let count: Int
    let sampleMarkers: [LightwellCore.MapMarker]
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var canZoomCloser: Bool {
        count > 1 && max(maxLat - minLat, maxLon - minLon) > 0.0015
    }

    var zoomRegion: MKCoordinateRegion {
        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2.0,
            longitude: (minLon + maxLon) / 2.0
        )
        let latDelta = max((maxLat - minLat) * 1.45, 0.006)
        let lonDelta = max((maxLon - minLon) * 1.45, 0.006)
        return MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: min(latDelta, 120), longitudeDelta: min(lonDelta, 140))
        )
    }

    var formattedCount: String {
        if count >= 10_000 {
            return "\(count / 1000)K"
        } else if count >= 1000 {
            let k = Double(count) / 1000.0
            return String(format: "%.1fK", k)
        }
        return "\(count)"
    }

    static func == (lhs: MapPhotoCluster, rhs: MapPhotoCluster) -> Bool {
        lhs.id == rhs.id && lhs.count == rhs.count
    }
}

private struct MapViewport: Sendable {
    let centerLat: Double
    let centerLon: Double
    let latDelta: Double
    let lonDelta: Double

    init(region: MKCoordinateRegion) {
        self.centerLat = region.center.latitude
        self.centerLon = region.center.longitude
        self.latDelta = region.span.latitudeDelta
        self.lonDelta = region.span.longitudeDelta
    }

    init(centerLat: Double, centerLon: Double, latDelta: Double, lonDelta: Double) {
        self.centerLat = centerLat
        self.centerLon = centerLon
        self.latDelta = latDelta
        self.lonDelta = lonDelta
    }

    var region: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
    }
}

private enum MapClusterEngine {
    struct CellKey: Hashable {
        let x: Int
        let y: Int
    }

    struct Bucket {
        var representative: LightwellCore.MapMarker
        var count: Int
        var sumLat: Double
        var sumLon: Double
        var minLat: Double
        var maxLat: Double
        var minLon: Double
        var maxLon: Double
        var samples: [LightwellCore.MapMarker]

        mutating func add(_ marker: LightwellCore.MapMarker) {
            count += 1
            sumLat += marker.lat
            sumLon += marker.lon
            minLat = min(minLat, marker.lat)
            maxLat = max(maxLat, marker.lat)
            minLon = min(minLon, marker.lon)
            maxLon = max(maxLon, marker.lon)
            // Enough to browse; the strip on the card shows the first few.
            if samples.count < 1000 { samples.append(marker) }
        }
    }

    static func initialViewport(for markers: [LightwellCore.MapMarker]) -> MapViewport {
        guard let first = markers.first else {
            return MapViewport(centerLat: 37.3346, centerLon: -122.0090, latDelta: 60, lonDelta: 60)
        }
        var minLat = first.lat
        var maxLat = first.lat
        var minLon = first.lon
        var maxLon = first.lon
        for marker in markers {
            if marker.lat < minLat { minLat = marker.lat }
            if marker.lat > maxLat { maxLat = marker.lat }
            if marker.lon < minLon { minLon = marker.lon }
            if marker.lon > maxLon { maxLon = marker.lon }
        }
        return MapViewport(
            centerLat: (minLat + maxLat) / 2.0,
            centerLon: (minLon + maxLon) / 2.0,
            latDelta: min(max((maxLat - minLat) * 1.25, 0.05), 115.0),
            lonDelta: min(max((maxLon - minLon) * 1.25, 0.05), 140.0)
        )
    }

    static func cluster(
        markers: [LightwellCore.MapMarker],
        in viewport: MapViewport,
        maxClusters: Int = 36
    ) -> [MapPhotoCluster] {
        guard !markers.isEmpty else { return [] }

        let filterByBounds = viewport.latDelta < 110 && viewport.lonDelta < 240
        let latMargin = viewport.latDelta * 0.65
        let lonMargin = viewport.lonDelta * 0.65
        let boundMinLat = viewport.centerLat - latMargin
        let boundMaxLat = viewport.centerLat + latMargin
        let boundMinLon = viewport.centerLon - lonMargin
        let boundMaxLon = viewport.centerLon + lonMargin

        let cellLat = max(viewport.latDelta / 6.5, 0.00025)
        let cellLon = max(viewport.lonDelta / 4.8, 0.00025)

        var buckets: [Bucket] = []
        var indexByCell: [CellKey: Int] = [:]

        for marker in markers {
            if filterByBounds {
                if marker.lat < boundMinLat || marker.lat > boundMaxLat
                    || marker.lon < boundMinLon || marker.lon > boundMaxLon
                {
                    continue
                }
            }

            let key = CellKey(
                x: Int(floor(marker.lon / cellLon)),
                y: Int(floor(marker.lat / cellLat))
            )

            if let index = indexByCell[key] {
                // In place: copying the bucket out would copy its markers for every photo.
                buckets[index].add(marker)
            } else {
                indexByCell[key] = buckets.count
                buckets.append(Bucket(
                    representative: marker,
                    count: 1,
                    sumLat: marker.lat,
                    sumLon: marker.lon,
                    minLat: marker.lat,
                    maxLat: marker.lat,
                    minLon: marker.lon,
                    maxLon: marker.lon,
                    samples: [marker]
                ))
            }
        }

        let sorted = buckets
            .sorted { $0.count > $1.count }
            .prefix(maxClusters)

        return sorted.map { bucket in
            MapPhotoCluster(
                id: "\(bucket.representative.id)-\(bucket.count)",
                latitude: bucket.sumLat / Double(bucket.count),
                longitude: bucket.sumLon / Double(bucket.count),
                representative: bucket.representative,
                count: bucket.count,
                sampleMarkers: bucket.samples,
                minLat: bucket.minLat,
                maxLat: bucket.maxLat,
                minLon: bucket.minLon,
                maxLon: bucket.maxLon
            )
        }
    }
}

struct MapExploreView: View {
    @Environment(AppState.self) private var appState

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var clusters: [MapPhotoCluster] = []
    @State private var selectedCluster: MapPhotoCluster?
    @State private var isInitializing = true
    @State private var clusterTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            if appState.mapMarkers.isEmpty && !isInitializing {
                ContentUnavailableView(
                    "No Geotagged Photos",
                    systemImage: "map",
                    description: Text("Photos with GPS coordinates will appear on this map.")
                )
            } else {
                Map(position: $cameraPosition) {
                    ForEach(clusters) { cluster in
                        Annotation(
                            "",
                            coordinate: cluster.coordinate,
                            anchor: .center
                        ) {
                            Button {
                                handleClusterTap(cluster)
                            } label: {
                                MapClusterTileView(cluster: cluster)
                                    .environment(appState)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    visibleRegion = context.region
                    scheduleClusterUpdate(for: context.region)
                }
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .ignoresSafeArea(edges: .bottom)

                if let cluster = selectedCluster {
                    selectedClusterCard(cluster)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: appState.mapMarkers) {
            if !isInitializing, let visibleRegion { scheduleClusterUpdate(for: visibleRegion) }
        }
        .task {
            if appState.mapMarkers.isEmpty {
                await appState.refreshActiveAccountMetadata()
            }
            let markers = appState.mapMarkers
            guard !markers.isEmpty else {
                isInitializing = false
                return
            }
            let (initialViewport, initialClusters) = await Task.detached(priority: .userInitiated) {
                let viewport = MapClusterEngine.initialViewport(for: markers)
                let computed = MapClusterEngine.cluster(markers: markers, in: viewport)
                return (viewport, computed)
            }.value

            let region = initialViewport.region
            visibleRegion = region
            cameraPosition = .region(region)
            clusters = initialClusters
            isInitializing = false
        }
        .onDisappear {
            clusterTask?.cancel()
        }
    }

    private func scheduleClusterUpdate(for region: MKCoordinateRegion) {
        clusterTask?.cancel()
        let markers = appState.mapMarkers
        guard !markers.isEmpty else {
            clusters = []
            return
        }
        let viewport = MapViewport(region: region)
        clusterTask = Task {
            let computed = await Task.detached(priority: .userInitiated) {
                MapClusterEngine.cluster(markers: markers, in: viewport)
            }.value
            guard !Task.isCancelled else { return }
            clusters = computed
        }
    }

    private func handleClusterTap(_ cluster: MapPhotoCluster) {
        Haptics.selection()
        let currentLatDelta = visibleRegion?.span.latitudeDelta ?? 10
        if cluster.canZoomCloser && currentLatDelta > 0.03 {
            let nextRegion = cluster.zoomRegion
            withAnimation(.easeInOut(duration: 0.45)) {
                cameraPosition = .region(nextRegion)
                selectedCluster = cluster
            }
        } else {
            withAnimation(.snappy) {
                selectedCluster = cluster
            }
        }
    }

    private func selectedClusterCard(_ cluster: MapPhotoCluster) -> some View {
        let marker = cluster.representative
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(marker.city ?? marker.country ?? "Photo Location")
                        .font(.headline)
                        .lineLimit(1)
                    let locationSub = [marker.state, marker.country]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: ", ")
                    let countText = cluster.count == 1 ? "1 photo" : "\(cluster.count.formatted()) photos"
                    Text(locationSub.isEmpty ? countText : "\(locationSub) • \(countText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if cluster.canZoomCloser {
                    Button {
                        Haptics.lightImpact()
                        withAnimation(.easeInOut(duration: 0.45)) {
                            cameraPosition = .region(cluster.zoomRegion)
                        }
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Zoom In")
                }

                Button(cluster.count == 1 ? "Open" : "View") {
                    openClusterViewer(cluster, startIndex: 0)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    withAnimation(.snappy) { selectedCluster = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
            }

            if cluster.sampleMarkers.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(cluster.sampleMarkers.prefix(8).enumerated()), id: \.element.id) { idx, item in
                            Button {
                                openClusterViewer(cluster, startIndex: idx)
                            } label: {
                                AsyncAssetImage(
                                    resourceID: item.id,
                                    variant: .thumbnail,
                                    thumbhash: nil,
                                    maxPixelSize: 160
                                )
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
    }

    private func openClusterViewer(_ cluster: MapPhotoCluster, startIndex: Int) {
        let items = cluster.sampleMarkers.map {
            TimelineItem(
                id: $0.id,
                fileCreatedAt: "",
                isFavorite: false,
                isVideo: false,
                city: $0.city,
                country: $0.country
            )
        }
        let safeIndex = min(max(startIndex, 0), max(items.count - 1, 0))
        appState.activeViewer = ViewerPresentation(items: items, initialIndex: safeIndex)
    }
}

private struct MapClusterTileView: View {
    let cluster: MapPhotoCluster

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AsyncAssetImage(
                resourceID: cluster.representative.id,
                variant: .thumbnail,
                thumbhash: nil,
                maxPixelSize: 120
            )
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white, lineWidth: 2.5)
            )
            .shadow(color: .black.opacity(0.32), radius: 5, y: 2)

            if cluster.count > 1 {
                Text(cluster.formattedCount)
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                    .offset(x: 8, y: -7)
            }
        }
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
    @State private var segmentProgress: Double = 0
    @State private var isPaused = false

    private let slideDuration: TimeInterval = 4.5

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if memory.assets.indices.contains(index) {
                let asset = memory.assets[index]
                AsyncAssetImage(
                    resourceID: asset.id,
                    variant: .preview,
                    thumbhash: asset.thumbhash,
                    maxPixelSize: 2000,
                    contentMode: .fit
                )
                .id(asset.id)
                .transition(.opacity)
                .ignoresSafeArea()
            }

            // Left / Right tap zones + press-and-hold pause
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { stepBackward() }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { stepForward() }
            }
            .onLongPressGesture(minimumDuration: 0.25, pressing: { pressing in
                isPaused = pressing
            }, perform: {})

            VStack(spacing: 12) {
                // Animated segmented story progress bar
                HStack(spacing: 4) {
                    ForEach(0..<max(memory.assets.count, 1), id: \.self) { idx in
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.3))
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: geo.size.width * barFill(for: idx))
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(memory.title)
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        if let sub = memory.subtitle {
                            Text(sub)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.82))
                        }
                    }
                    Spacer()
                    Button {
                        Haptics.softImpact()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding(.horizontal, 16)

                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .task(id: "\(index)-\(isPaused)") {
            guard !isPaused, !memory.assets.isEmpty else { return }
            let tickMs: UInt64 = 50
            let increment = (Double(tickMs) / 1000.0) / slideDuration
            while !Task.isCancelled && !isPaused {
                try? await Task.sleep(for: .milliseconds(Int(tickMs)))
                guard !Task.isCancelled, !isPaused else { break }
                if segmentProgress + increment >= 1.0 {
                    stepForward()
                    break
                } else {
                    segmentProgress += increment
                }
            }
        }
    }

    private func barFill(for idx: Int) -> Double {
        if idx < index { return 1.0 }
        if idx > index { return 0.0 }
        return min(max(segmentProgress, 0), 1)
    }

    private func stepForward() {
        Haptics.selection()
        if index + 1 < memory.assets.count {
            withAnimation(.easeInOut(duration: 0.22)) {
                index += 1
                segmentProgress = 0
            }
        } else {
            dismiss()
        }
    }

    private func stepBackward() {
        Haptics.selection()
        withAnimation(.easeInOut(duration: 0.22)) {
            if segmentProgress > 0.25 || index == 0 {
                segmentProgress = 0
            } else {
                index -= 1
                segmentProgress = 0
            }
        }
    }
}

// MARK: - Videos Utility Screen

struct VideosScreen: View {
    @Environment(AppState.self) private var appState

    @State private var videos: [Asset] = []
    @State private var isLoading = false
    @State private var nextPage: Int? = 1
    @State private var errorMessage: String?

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
                    description: Text(errorMessage ?? "Videos in your Immich library will appear here.")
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
                            .onAppear {
                                if idx >= videos.count - 12 { Task { await loadNextPage() } }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if videos.isEmpty { await loadNextPage() }
        }
        .refreshable {
            await reload()
        }
    }

    private func reload() async {
        guard !isLoading else { return }
        nextPage = 1
        await loadNextPage()
    }

    private func loadNextPage() async {
        guard !isLoading, let page = nextPage, let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await client.metadataSearch(MetadataSearchRequest(type: .video, page: page, size: 120))
            let known = page == 1 ? [] : Set(videos.map(\.id))
            let fresh = response.assets.items.filter { !known.contains($0.id) }
            videos = page == 1 ? fresh : videos + fresh
            nextPage = response.assets.nextPage.flatMap(Int.init)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
