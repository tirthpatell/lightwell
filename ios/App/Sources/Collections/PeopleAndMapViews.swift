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
                ListPlaceholder(list: .people) {
                    ContentUnavailableView(
                        "No People Found",
                        systemImage: "person.2",
                        description: Text("Faces recognized by your Immich server will appear here.")
                    )
                }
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
                                        maxPixelSize: 240,
                                        version: person.updatedAt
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
    /// All markers of the map; the array is shared, not copied, between the clusters.
    let markers: [LightwellCore.MapMarker]
    /// The cluster's own ones in `markers`, newest first and never empty.
    var positions: [Int]
    /// The place names all photos have in common, the most precise one first.
    let placeNames: [String]
    let latitude: Double
    let longitude: Double
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double

    var representative: LightwellCore.MapMarker { markers[positions[0]] }
    var count: Int { positions.count }
    var id: String { "\(representative.id)-\(count)" }

    /// Nil when nothing is left.
    func removing(_ isRemoved: (LightwellCore.MapMarker) -> Bool) -> MapPhotoCluster? {
        var copy = self
        copy.positions.removeAll { isRemoved(markers[$0]) }
        return copy.positions.isEmpty ? nil : copy
    }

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
        lhs.id == rhs.id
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
        var positions: [Int]
        var city: String?
        var state: String?
        var country: String?
        var sumLat: Double
        var sumLon: Double
        var minLat: Double
        var maxLat: Double
        var minLon: Double
        var maxLon: Double

        init(_ marker: LightwellCore.MapMarker, at position: Int) {
            positions = [position]
            (city, state, country) = (marker.city, marker.state, marker.country)
            (sumLat, minLat, maxLat) = (marker.lat, marker.lat, marker.lat)
            (sumLon, minLon, maxLon) = (marker.lon, marker.lon, marker.lon)
        }

        mutating func add(_ marker: LightwellCore.MapMarker, at position: Int) {
            positions.append(position)
            // Keep only the names shared by all; equal cities in different states are not the same one.
            if marker.country != country { country = nil; state = nil; city = nil }
            if marker.state != state { state = nil; city = nil }
            if marker.city != city { city = nil }
            sumLat += marker.lat
            sumLon += marker.lon
            minLat = min(minLat, marker.lat)
            maxLat = max(maxLat, marker.lat)
            minLon = min(minLon, marker.lon)
            maxLon = max(maxLon, marker.lon)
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
        let latDelta = max((maxLat - minLat) * 1.25, 0.05)
        let lonDelta = max((maxLon - minLon) * 1.25, 0.05)
        // More than fits on the screen: the middle may be an empty ocean, so start where most photos are.
        if latDelta > 115 || lonDelta > 140 {
            let world = MapViewport(centerLat: 0, centerLon: 0, latDelta: 180, lonDelta: 360)
            if let largest = cluster(markers: markers, in: world).first {
                let region = largest.zoomRegion
                return MapViewport(
                    centerLat: region.center.latitude,
                    centerLon: region.center.longitude,
                    latDelta: max(region.span.latitudeDelta, 0.05),
                    lonDelta: max(region.span.longitudeDelta, 0.05)
                )
            }
        }
        return MapViewport(
            centerLat: (minLat + maxLat) / 2.0,
            centerLon: (minLon + maxLon) / 2.0,
            latDelta: latDelta,
            lonDelta: lonDelta
        )
    }

    /// The largest cluster first. The grid has about 80 cells including the margin, which bounds their number.
    static func cluster(markers: [LightwellCore.MapMarker], in viewport: MapViewport) -> [MapPhotoCluster] {
        let latMargin = viewport.latDelta * 0.65
        let lonMargin = viewport.lonDelta * 0.65
        let cellLat = max(viewport.latDelta / 6.5, 0.00025)
        let cellLon = max(viewport.lonDelta / 4.8, 0.00025)

        var buckets: [Bucket] = []
        var indexByCell: [CellKey: Int] = [:]

        for (position, marker) in markers.enumerated() {
            // The remainder also finds photos on the other side of the date line.
            guard abs(marker.lat - viewport.centerLat) <= latMargin,
                  abs((marker.lon - viewport.centerLon).remainder(dividingBy: 360)) <= lonMargin
            else { continue }

            let key = CellKey(
                x: Int(floor(marker.lon / cellLon)),
                y: Int(floor(marker.lat / cellLat))
            )

            if let index = indexByCell[key] {
                // In place: copying the bucket out would copy its positions for every photo.
                buckets[index].add(marker, at: position)
            } else {
                indexByCell[key] = buckets.count
                buckets.append(Bucket(marker, at: position))
            }
        }

        return buckets
            .sorted { $0.positions.count > $1.positions.count }
            .map { bucket in
                let count = Double(bucket.positions.count)
                return MapPhotoCluster(
                    markers: markers,
                    positions: bucket.positions,
                    placeNames: [bucket.city, bucket.state, bucket.country].compactMap { $0 }.filter { !$0.isEmpty },
                    latitude: bucket.sumLat / count,
                    longitude: bucket.sumLon / count,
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
    @State private var isOnScreen = false
    @State private var clusterTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            if appState.mapMarkers.isEmpty {
                ListPlaceholder(list: .map) {
                    ContentUnavailableView(
                        "No Geotagged Photos",
                        systemImage: "map",
                        description: Text("Photos with GPS coordinates will appear on this map.")
                    )
                }
            } else if isInitializing {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            if let cluster = selectedCluster {
                let current = Set(appState.mapMarkers)
                selectedCluster = cluster.removing { !current.contains($0) }
            }
            if !isInitializing, let visibleRegion { scheduleClusterUpdate(for: visibleRegion) }
        }
        .onChange(of: appState.lastChange) { _, change in
            if let change { apply(change) }
        }
        .task {
            await appState.refreshMapMarkersIfNeeded()
        }
        .task(id: appState.mapMarkers.isEmpty) {
            let markers = appState.mapMarkers
            guard isInitializing, !markers.isEmpty else { return }
            let (initialViewport, initialClusters) = await Task.detached(priority: .userInitiated) {
                let viewport = MapClusterEngine.initialViewport(for: markers)
                let computed = MapClusterEngine.cluster(markers: markers, in: viewport)
                return (viewport, computed)
            }.value
            guard !Task.isCancelled else { return }

            let region = initialViewport.region
            visibleRegion = region
            cameraPosition = .region(region)
            clusters = initialClusters
            isInitializing = false
        }
        .onAppear { isOnScreen = true }
        .onDisappear {
            isOnScreen = false
            clusterTask?.cancel()
        }
    }

    private func apply(_ change: LibraryChange) {
        switch change.kind {
        case .favorite:
            break
        case _ where change.removesFromLibrary:
            selectedCluster = selectedCluster?.removing { change.assetIDs.contains($0.id) }
        default:
            // Off screen, the next opening fetches them.
            guard isOnScreen else { return }
            Task { await appState.refreshMapMarkersIfNeeded() }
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
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(cluster.placeNames.first ?? (cluster.count == 1 ? "Photo Location" : "Photos in This Area"))
                        .font(.headline)
                        .lineLimit(1)
                    let otherNames = cluster.placeNames.dropFirst().joined(separator: ", ")
                    let countText = counted(cluster.count, "photo")
                    Text(otherNames.isEmpty ? countText : "\(otherNames) • \(countText)")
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
                    openClusterViewer(cluster, at: cluster.representative)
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

            if cluster.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(cluster.positions.prefix(8).map { cluster.markers[$0] }) { item in
                            Button {
                                openClusterViewer(cluster, at: item)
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

    /// Hands the viewer the first photos; it asks for the others while swiping.
    private func openClusterViewer(_ cluster: MapPhotoCluster, at marker: LightwellCore.MapMarker) {
        let items = viewerItems(of: cluster, positions: cluster.positions.prefix(Self.viewerPageSize))
        appState.activeViewer = ViewerPresentation(
            items: items,
            initialIndex: items.firstIndex { $0.id == marker.id } ?? 0,
            loadMore: { edge, assetID in
                guard edge == .end,
                      let last = cluster.positions.firstIndex(where: { cluster.markers[$0].id == assetID })
                else { return [] }
                // Photos trashed since then must not come back.
                let current = Set(appState.mapMarkers.map(\.id))
                let rest = cluster.positions[(last + 1)...].lazy.filter { current.contains(cluster.markers[$0].id) }
                return viewerItems(of: cluster, positions: rest.prefix(Self.viewerPageSize))
            }
        )
    }

    private static let viewerPageSize = 200

    private func viewerItems(of cluster: MapPhotoCluster, positions: some Sequence<Int>) -> [TimelineItem] {
        positions.map { position in
            let marker = cluster.markers[position]
            return TimelineItem(
                id: marker.id,
                fileCreatedAt: "",
                isFavorite: false,
                isVideo: false,
                city: marker.city,
                country: marker.country
            )
        }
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
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let memory: Memory

    @State private var assets: [Asset]
    @State private var viewer: ViewerPresentation?
    @State private var index = 0
    @State private var segmentProgress: Double = 0
    @State private var isPaused = false
    @State private var pressedAt: Date?

    private let slideDuration: TimeInterval = 4.5

    init(memory: Memory) {
        self.memory = memory
        _assets = State(initialValue: memory.assets)
    }

    private var isHeld: Bool { isPaused || viewer != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if assets.indices.contains(index) {
                let asset = assets[index]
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

                if asset.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .accessibilityHidden(true)
                }
            }

            // Tap zones at the sides to step, in the middle to open, press-and-hold to pause.
            GeometryReader { geo in
                HStack(spacing: 0) {
                    tapZone("Previous") { stepBackward() }
                        .frame(width: geo.size.width * 0.25)
                    tapZone(currentIsVideo ? "Play Video" : "Open Photo") { openCurrent() }
                    tapZone("Next") { stepForward() }
                        .frame(width: geo.size.width * 0.25)
                }
            }
            .onLongPressGesture(minimumDuration: 0.25, pressing: { pressing in
                isPaused = pressing
                if pressing { pressedAt = Date() }
            }, perform: {})

            VStack(spacing: 12) {
                // Animated segmented story progress bar
                HStack(spacing: 4) {
                    ForEach(0..<max(assets.count, 1), id: \.self) { idx in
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
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16)

                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $viewer, onDismiss: {
            if assets.isEmpty { dismiss() }
        }) { presentation in
            AssetViewerView(presentation: presentation)
                .presentationBackground(.clear)
        }
        .onChange(of: appState.lastChange) { _, change in
            if let change { apply(change) }
        }
        .task(id: "\(index)-\(isHeld)") {
            guard !isHeld, !assets.isEmpty else { return }
            let tickMs: UInt64 = 50
            let increment = (Double(tickMs) / 1000.0) / slideDuration
            while !Task.isCancelled && !isHeld {
                try? await Task.sleep(for: .milliseconds(Int(tickMs)))
                guard !Task.isCancelled, !isHeld else { break }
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

    private var currentIsVideo: Bool { assets.indices.contains(index) && assets[index].isVideo }

    private func tapZone(_ label: String, action: @escaping () -> Void) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                // Letting go after holding to pause is not a tap.
                let heldFor = pressedAt.map { Date().timeIntervalSince($0) } ?? 0
                pressedAt = nil
                if heldFor < 0.5 { action() }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func openCurrent() {
        guard assets.indices.contains(index) else { return }
        Haptics.selection()
        viewer = ViewerPresentation(items: assets.map { TimelineItem(asset: $0) }, initialIndex: index)
    }

    /// Photos can be deleted, edited or favorited in the viewer opened from here.
    private func apply(_ change: LibraryChange) {
        if change.kind == .edited, let client = appState.activeClient {
            Task {
                let fresh = await assets.refetched(change.assetIDs, client: client)
                assets.replace(with: fresh)
            }
            return
        }
        let currentID = assets.indices.contains(index) ? assets[index].id : nil
        guard assets.update(after: change, visibility: .timeline) > 0 else { return }
        if let position = assets.firstIndex(where: { $0.id == currentID }) {
            index = position
        } else {
            index = min(index, max(assets.count - 1, 0))
            segmentProgress = 0
        }
        if assets.isEmpty, viewer == nil { dismiss() }
    }

    private func stepForward() {
        Haptics.selection()
        if index + 1 < assets.count {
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
    @State private var answeredNextPage: Int?
    @State private var removedCount = 0
    @State private var errorMessage: String?
    /// Changes with every request, so the answer of a page asked for before a refresh is dropped.
    @State private var loadID = UUID()

    private let pageSize = 120
    private let columns = [
        GridItem(.adaptive(minimum: 112, maximum: 180), spacing: 2)
    ]

    var body: some View {
        Group {
            if videos.isEmpty {
                if let errorMessage {
                    ContentUnavailableView {
                        Label("Unable to Load Videos", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        retryButton.buttonStyle(.borderedProminent)
                    }
                } else if nextPage != nil {
                    ProgressView("Loading Videos…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Page after page while they hold only partners' hidden videos; ends with this screen.
                        .task(id: nextPage) { await load() }
                } else {
                    ContentUnavailableView(
                        "No Videos",
                        systemImage: "video",
                        description: Text("Videos in your Immich library will appear here.")
                    )
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 2) {
                        Section {
                            ForEach(Array(videos.enumerated()), id: \.element.id) { idx, asset in
                                videoCell(asset, at: idx)
                            }
                        } footer: {
                            if nextPage != nil { nextPageRow }
                        }
                    }
                }
            }
        }
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await load(fromStart: true)
        }
        .onChange(of: appState.showPartnerPhotos) {
            Task { await load(fromStart: true) }
        }
        .onChange(of: appState.lastChange) { _, change in
            if let change { apply(change) }
        }
    }

    private func videoCell(_ asset: Asset, at idx: Int) -> some View {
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
                        maxPixelSize: 360,
                        isPrivate: asset.effectiveVisibility == .locked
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
            if idx >= videos.count - 12, errorMessage == nil { Task { await load() } }
        }
    }

    private var retryButton: some View {
        Button("Try Again") {
            errorMessage = nil
            Task { await load() }
        }
    }

    @ViewBuilder
    private var nextPageRow: some View {
        if let errorMessage {
            VStack(spacing: 8) {
                Text("Unable to load more videos. \(errorMessage)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                retryButton.buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: .infinity)
        } else {
            ProgressView()
                .padding()
                .frame(maxWidth: .infinity)
                // Also loads when the cells above were on screen before the last page arrived.
                .task(id: nextPage) { await load() }
        }
    }

    private func apply(_ change: LibraryChange) {
        switch change.kind {
        case .restored, .visibility(.timeline):
            Task { await load(fromStart: true) }
        default:
            let dropped = videos.update(after: change, visibility: .timeline)
            removedCount += dropped
            nextPage = answeredNextPage.map { pageAfterRemoving(removedCount, before: $0, pageSize: pageSize) }
        }
    }

    /// Goes on to the following pages while everything found is hidden or already listed.
    private func load(fromStart: Bool = false) async {
        guard fromStart || !isLoading, let firstPage = fromStart ? 1 : nextPage, let client = appState.activeClient
        else { return }
        let id = UUID()
        loadID = id
        isLoading = true
        defer { if loadID == id { isLoading = false } }
        let known = fromStart ? [] : Set(videos.map(\.id))
        do {
            var found: [Asset] = []
            var next: Int? = firstPage
            var pagesLeft = maxSkippedPages
            while let page = next, found.isEmpty, pagesLeft > 0 {
                pagesLeft -= 1
                let response = try await client.metadataSearch(
                    MetadataSearchRequest(type: .video, page: page, size: pageSize)
                )
                guard loadID == id, !Task.isCancelled else { return }
                found = response.assets.items.filter { !known.contains($0.id) && appState.isShown($0) }
                next = response.assets.nextPage.flatMap(Int.init)
            }
            videos = fromStart ? found : videos + found
            nextPage = next
            (answeredNextPage, removedCount) = (next, 0)
            errorMessage = nil
        } catch {
            guard loadID == id, !Task.isCancelled else { return }
            if fromStart, !videos.isEmpty {
                appState.showError(error)
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}
