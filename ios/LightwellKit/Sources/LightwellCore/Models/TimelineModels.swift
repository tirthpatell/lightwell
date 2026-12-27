import Foundation

/// High-level summary returned by `GET /api/timeline/buckets`.
public struct TimeBucketSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let timeBucket: String
    public let count: Int

    public var id: String { timeBucket }

    public init(timeBucket: String, count: Int) {
        self.timeBucket = timeBucket
        self.count = count
    }

    public var bucketDate: Date? {
        ImmichDateParser.parse(timeBucket)
    }

    public var sectionTitle: String {
        guard let date = bucketDate else { return timeBucket }
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: Date())
        var style = Date.FormatStyle().month(.wide)
        if year != currentYear { style = style.year() }
        style.timeZone = .gmt
        return style.format(date)
    }

    public var shortScrubberLabel: String {
        guard let date = bucketDate else { return timeBucket }
        return Self.monthAndYear.format(date)
    }

    public static let monthAndYear: Date.FormatStyle = {
        var style = Date.FormatStyle().month(.abbreviated).year()
        style.timeZone = .gmt
        return style
    }()

    public var year: Int? {
        Int(timeBucket.prefix(4))
    }
}

/// Columnar (Struct-of-Arrays) payload returned by `GET /api/timeline/bucket`.
/// Keeping data columnar avoids inflating tens of thousands of full `Asset` objects.
public struct TimeBucketPayload: Codable, Sendable, Equatable {
    public private(set) var id: [String]
    public private(set) var fileCreatedAt: [String]
    public private(set) var isFavorite: [Bool]
    public private(set) var isImage: [Bool]
    public private(set) var isTrashed: [Bool]
    public private(set) var duration: [AssetDuration?]
    public private(set) var thumbhash: [String?]
    public private(set) var ratio: [Double]
    public private(set) var livePhotoVideoId: [String?]
    public private(set) var city: [String?]?
    public private(set) var country: [String?]?
    public private(set) var stack: [[String]?]?
    public private(set) var visibility: [AssetVisibility]?
    public private(set) var localOffsetHours: [Double]?
    public private(set) var ownerId: [String]?

    public var count: Int { id.count }

    public init(
        id: [String],
        fileCreatedAt: [String],
        isFavorite: [Bool],
        isImage: [Bool],
        isTrashed: [Bool],
        duration: [AssetDuration?],
        thumbhash: [String?],
        ratio: [Double],
        livePhotoVideoId: [String?],
        city: [String?]? = nil,
        country: [String?]? = nil,
        stack: [[String]?]? = nil,
        visibility: [AssetVisibility]? = nil,
        localOffsetHours: [Double]? = nil,
        ownerId: [String]? = nil
    ) {
        self.ownerId = ownerId
        self.id = id
        self.fileCreatedAt = fileCreatedAt
        self.isFavorite = isFavorite
        self.isImage = isImage
        self.isTrashed = isTrashed
        self.duration = duration
        self.thumbhash = thumbhash
        self.ratio = ratio
        self.livePhotoVideoId = livePhotoVideoId
        self.city = city
        self.country = country
        self.stack = stack
        self.visibility = visibility
        self.localOffsetHours = localOffsetHours
    }

    /// Lightweight value-type projection for a single visible cell.
    public func item(at index: Int) -> TimelineItem? {
        guard index >= 0 && index < id.count else { return nil }
        let stackList = stack?[safe: index] ?? nil
        // `[stackId, assetCount]`, not a list of members.
        let stackCount = stackList?[safe: 1].flatMap { Int($0) } ?? 0
        let durationVal = duration[safe: index] ?? nil
        let isImg = isImage[safe: index] ?? true
        return TimelineItem(
            id: id[index],
            fileCreatedAt: fileCreatedAt[safe: index] ?? "",
            isFavorite: isFavorite[safe: index] ?? false,
            isVideo: !isImg,
            isTrashed: isTrashed[safe: index] ?? false,
            duration: durationVal,
            thumbhash: thumbhash[safe: index] ?? nil,
            aspectRatio: ratio[safe: index] ?? 1.0,
            livePhotoVideoId: livePhotoVideoId[safe: index] ?? nil,
            city: city?[safe: index] ?? nil,
            country: country?[safe: index] ?? nil,
            stackCount: stackCount,
            stackID: stackCount > 1 ? stackList?.first : nil,
            visibility: visibility?[safe: index] ?? .timeline,
            localOffsetHours: localOffsetHours?[safe: index] ?? 0,
            ownerID: ownerId?[safe: index]
        )
    }

    /// Returns a copy without the given assets.
    public func removing(_ ids: Set<String>) -> TimeBucketPayload {
        let keep = id.indices.filter { !ids.contains(id[$0]) }
        guard keep.count != id.count else { return self }
        func pick<T>(_ values: [T]) -> [T] { keep.compactMap { values[safe: $0] } }
        var copy = self
        copy.id = pick(id)
        copy.fileCreatedAt = pick(fileCreatedAt)
        copy.isFavorite = pick(isFavorite)
        copy.isImage = pick(isImage)
        copy.isTrashed = pick(isTrashed)
        copy.duration = pick(duration)
        copy.thumbhash = pick(thumbhash)
        copy.ratio = pick(ratio)
        copy.livePhotoVideoId = pick(livePhotoVideoId)
        copy.city = city.map(pick)
        copy.country = country.map(pick)
        copy.stack = stack.map(pick)
        copy.visibility = visibility.map(pick)
        copy.localOffsetHours = localOffsetHours.map(pick)
        copy.ownerId = ownerId.map(pick)
        return copy
    }

    /// Returns a copy with updated favorite status for matching IDs (for optimistic UI updates).
    public func updatingFavorite(_ isFav: Bool, for ids: Set<String>) -> TimeBucketPayload {
        updatingFavorites(Dictionary(ids.map { ($0, isFav) }, uniquingKeysWith: { $1 }))
    }

    public func updatingFavorites(_ states: [String: Bool]) -> TimeBucketPayload {
        var copy = self
        for (index, assetID) in id.enumerated() where index < isFavorite.count {
            if let state = states[assetID] { copy.isFavorite[index] = state }
        }
        return copy
    }
}

/// Compact cell view-model projected on demand from a columnar `TimeBucketPayload` or an `Asset`.
public struct TimelineItem: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let fileCreatedAt: String
    public var isFavorite: Bool
    public let isVideo: Bool
    public var isTrashed: Bool
    public let duration: AssetDuration?
    /// Changes with every edit, so it also tells image versions apart.
    public var thumbhash: String?
    public let aspectRatio: Double
    public let livePhotoVideoId: String?
    public let city: String?
    public let country: String?
    public var stackCount: Int
    public var stackID: String?
    public var visibility: AssetVisibility
    public let localOffsetHours: Double
    /// Unknown for map markers until their details are loaded.
    public var ownerID: String?

    public var isLivePhoto: Bool { livePhotoVideoId != nil }

    /// Wall-clock time where the photo was taken, encoded as UTC (see `Date.wallClockFormatted`).
    public var captureDate: Date? {
        ImmichDateParser.parse(fileCreatedAt)?.addingTimeInterval(localOffsetHours * 3600)
    }

    public init(
        id: String,
        fileCreatedAt: String,
        isFavorite: Bool,
        isVideo: Bool,
        isTrashed: Bool = false,
        duration: AssetDuration? = nil,
        thumbhash: String? = nil,
        aspectRatio: Double = 1.0,
        livePhotoVideoId: String? = nil,
        city: String? = nil,
        country: String? = nil,
        stackCount: Int = 0,
        stackID: String? = nil,
        visibility: AssetVisibility = .timeline,
        localOffsetHours: Double = 0,
        ownerID: String? = nil
    ) {
        self.stackID = stackID
        self.ownerID = ownerID
        self.id = id
        self.fileCreatedAt = fileCreatedAt
        self.isFavorite = isFavorite
        self.isVideo = isVideo
        self.isTrashed = isTrashed
        self.duration = duration
        self.thumbhash = thumbhash
        self.aspectRatio = aspectRatio
        self.livePhotoVideoId = livePhotoVideoId
        self.city = city
        self.country = country
        self.stackCount = stackCount
        self.visibility = visibility
        self.localOffsetHours = localOffsetHours
    }

    public init(asset: Asset) {
        self.id = asset.id
        self.fileCreatedAt = asset.localDateTime ?? asset.fileCreatedAt
        self.isFavorite = asset.isFavorite
        self.isVideo = asset.isVideo
        self.isTrashed = asset.isTrashed ?? false
        self.duration = asset.duration
        self.thumbhash = asset.thumbhash
        self.aspectRatio = asset.aspectRatio
        self.livePhotoVideoId = asset.livePhotoVideoId
        self.city = asset.exifInfo?.city
        self.country = asset.exifInfo?.country
        self.stackCount = asset.stack?.assetCount ?? 0
        self.visibility = asset.effectiveVisibility
        self.localOffsetHours = 0
        self.stackID = asset.stack?.id
        self.ownerID = asset.ownerId
    }
}

/// Filter describing which slice of the Immich timeline to load.
public enum TimelineFilter: Sendable, Equatable, Hashable {
    case timeline
    case timelineWithPartners
    case album(id: String, order: AssetOrder = .desc)
    case favorites
    case person(id: String)
    case archive
    case locked
    case trash
    case tag(id: String)

    /// The locked folder must leave no trace on disk.
    public var isCacheable: Bool { self != .locked }

    public var cacheKey: String {
        switch self {
        case .timeline: return "timeline"
        case .timelineWithPartners: return "timeline:partners"
        case .album(let id, let order): return order == .asc ? "album:\(id):asc" : "album:\(id)"
        case .favorites: return "favorites"
        case .person(let id): return "person:\(id)"
        case .archive: return "archive"
        case .locked: return "locked"
        case .trash: return "trash"
        case .tag(let id): return "tag:\(id)"
        }
    }

    public var queryItems: [URLQueryItem] {
        switch self {
        case .timeline:
            return [
                URLQueryItem(name: "visibility", value: "timeline"),
                URLQueryItem(name: "withStacked", value: "true"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .timelineWithPartners:
            return [
                URLQueryItem(name: "visibility", value: "timeline"),
                URLQueryItem(name: "withStacked", value: "true"),
                URLQueryItem(name: "withPartners", value: "true"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .album(let id, let order):
            return [
                URLQueryItem(name: "albumId", value: id),
                URLQueryItem(name: "order", value: order.rawValue),
            ]
        // Without a visibility the server returns timeline and archive, like Immich's own favorites and tags.
        case .favorites:
            return [
                URLQueryItem(name: "isFavorite", value: "true"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .person(let id):
            return [
                URLQueryItem(name: "personId", value: id),
                URLQueryItem(name: "visibility", value: "timeline"),
                URLQueryItem(name: "withPartners", value: "true"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .archive:
            return [
                URLQueryItem(name: "visibility", value: "archive"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .locked:
            return [
                URLQueryItem(name: "visibility", value: "locked"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .trash:
            return [
                URLQueryItem(name: "isTrashed", value: "true"),
                URLQueryItem(name: "order", value: "desc"),
            ]
        case .tag(let id):
            return [
                URLQueryItem(name: "tagId", value: id),
                URLQueryItem(name: "order", value: "desc"),
            ]
        }
    }
}

/// Pure-math layout index over `TimeBucketSummary` list so UIKit/SwiftUI grids
/// and the right-edge scrubber know exact offsets before buckets finish loading.
public struct TimelineLayoutIndex: Sendable, Equatable {
    public let buckets: [TimeBucketSummary]
    public let sectionStartOffsets: [Int]
    public let totalAssets: Int

    public init(buckets: [TimeBucketSummary]) {
        self.buckets = buckets
        var offsets: [Int] = []
        offsets.reserveCapacity(buckets.count)
        var running = 0
        for b in buckets {
            offsets.append(running)
            running += b.count
        }
        self.sectionStartOffsets = offsets
        self.totalAssets = running
    }

    public func globalIndex(section: Int, item: Int) -> Int? {
        guard section >= 0 && section < buckets.count else { return nil }
        guard item >= 0 && item < buckets[section].count else { return nil }
        return sectionStartOffsets[section] + item
    }

    public func indexPath(forGlobalIndex global: Int) -> (section: Int, item: Int)? {
        guard global >= 0 && global < totalAssets else { return nil }
        // Binary search on sectionStartOffsets
        var low = 0
        var high = sectionStartOffsets.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let start = sectionStartOffsets[mid]
            let end = start + buckets[mid].count
            if global < start {
                high = mid - 1
            } else if global >= end {
                low = mid + 1
            } else {
                return (mid, global - start)
            }
        }
        return nil
    }

    /// Maps a normalized scrubber position `[0, 1]` to a bucket section index.
    public func section(forScrubberProgress progress: Double) -> Int? {
        guard !buckets.isEmpty else { return nil }
        let clamped = min(max(progress, 0.0), 1.0)
        let targetAsset = min(Int((clamped * Double(max(totalAssets - 1, 0))).rounded()), max(totalAssets - 1, 0))
        return indexPath(forGlobalIndex: targetAsset)?.section ?? 0
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
