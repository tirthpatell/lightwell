import Foundation

public struct AlbumUser: Codable, Sendable, Equatable, Hashable {
    public let user: UserProfile
    public let role: String
}

public struct Album: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public var albumName: String
    public var description: String?
    public var albumThumbnailAssetId: String?
    public let createdAt: String?
    public let updatedAt: String?
    public let startDate: String?
    public let endDate: String?
    public var assetCount: Int
    public let shared: Bool?
    public let hasSharedLink: Bool?
    public let order: AssetOrder?
    public let albumUsers: [AlbumUser]?

    public var dateRangeFormatted: String? {
        guard let start = ImmichDateParser.parse(startDate) else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM yyyy"
        let startStr = fmt.string(from: start)
        if let end = ImmichDateParser.parse(endDate) {
            let endStr = fmt.string(from: end)
            if endStr != startStr {
                return "\(startStr) – \(endStr)"
            }
        }
        return startStr
    }
}

public struct CreateAlbumRequest: Codable, Sendable {
    public let albumName: String
    public let description: String?
    public let assetIds: [String]?

    public init(albumName: String, description: String? = nil, assetIds: [String]? = nil) {
        self.albumName = albumName
        self.description = description
        self.assetIds = assetIds
    }
}

public struct UpdateAlbumRequest: Codable, Sendable {
    public let albumName: String?
    public let description: String?
    public let albumThumbnailAssetId: String?

    public init(albumName: String? = nil, description: String? = nil, albumThumbnailAssetId: String? = nil) {
        self.albumName = albumName
        self.description = description
        self.albumThumbnailAssetId = albumThumbnailAssetId
    }
}

public struct BulkIDsRequest: Codable, Sendable {
    public let ids: [String]
    public init(ids: [String]) { self.ids = ids }
}

public struct BulkAssetActionResult: Codable, Sendable, Equatable {
    public let id: String
    public let success: Bool
    public let error: String?
}

public struct BulkUpdateAssetsRequest: Codable, Sendable {
    public let ids: [String]
    public let isFavorite: Bool?
    public let visibility: AssetVisibility?
    public let description: String?
    public let rating: Int?

    public init(
        ids: [String],
        isFavorite: Bool? = nil,
        visibility: AssetVisibility? = nil,
        description: String? = nil,
        rating: Int? = nil
    ) {
        self.ids = ids
        self.isFavorite = isFavorite
        self.visibility = visibility
        self.description = description
        self.rating = rating
    }
}

public struct BulkDeleteAssetsRequest: Codable, Sendable {
    public let ids: [String]
    public let force: Bool

    public init(ids: [String], force: Bool = false) {
        self.ids = ids
        self.force = force
    }
}

public struct UpdateAssetRequest: Codable, Sendable {
    public let isFavorite: Bool?
    public let description: String?
    public let visibility: AssetVisibility?
    public let rating: Int?

    public init(
        isFavorite: Bool? = nil,
        description: String? = nil,
        visibility: AssetVisibility? = nil,
        rating: Int? = nil
    ) {
        self.isFavorite = isFavorite
        self.description = description
        self.visibility = visibility
        self.rating = rating
    }
}

public struct MemoryData: Codable, Sendable, Equatable, Hashable {
    public let year: Int?
}

public struct Memory: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let type: String
    public let memoryAt: String?
    public let data: MemoryData?
    public let assets: [Asset]
    public let isSaved: Bool?

    public var title: String {
        if let year = data?.year {
            let yearsAgo = max(1, Calendar.current.component(.year, from: Date()) - year)
            return yearsAgo == 1 ? "1 Year Ago" : "\(yearsAgo) Years Ago"
        }
        return "On This Day"
    }

    public var subtitle: String? {
        if let year = data?.year {
            return "\(year)"
        }
        return nil
    }
}

public struct MapMarker: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let lat: Double
    public let lon: Double
    public let city: String?
    public let state: String?
    public let country: String?
}

public struct SmartSearchRequest: Codable, Sendable {
    public let query: String?
    public let queryAssetId: String?
    public let ocr: String?
    public let type: AssetType?
    public let isFavorite: Bool?
    public let isMotion: Bool?
    public let isNotInAlbum: Bool?
    public let visibility: AssetVisibility?
    public let country: String?
    public let state: String?
    public let city: String?
    public let make: String?
    public let model: String?
    public let lensModel: String?
    public let personIds: [String]?
    public let albumIds: [String]?
    public let tagIds: [String]?
    public let takenAfter: String?
    public let takenBefore: String?
    public let rating: Int?
    public let page: Int?
    public let size: Int?
    public let withExif: Bool?

    public init(
        query: String? = nil,
        queryAssetId: String? = nil,
        ocr: String? = nil,
        type: AssetType? = nil,
        isFavorite: Bool? = nil,
        isMotion: Bool? = nil,
        isNotInAlbum: Bool? = nil,
        visibility: AssetVisibility? = nil,
        country: String? = nil,
        state: String? = nil,
        city: String? = nil,
        make: String? = nil,
        model: String? = nil,
        lensModel: String? = nil,
        personIds: [String]? = nil,
        albumIds: [String]? = nil,
        tagIds: [String]? = nil,
        takenAfter: String? = nil,
        takenBefore: String? = nil,
        rating: Int? = nil,
        page: Int? = 1,
        size: Int? = 60,
        withExif: Bool? = true
    ) {
        self.query = query
        self.queryAssetId = queryAssetId
        self.ocr = ocr
        self.type = type
        self.isFavorite = isFavorite
        self.isMotion = isMotion
        self.isNotInAlbum = isNotInAlbum
        self.visibility = visibility
        self.country = country
        self.state = state
        self.city = city
        self.make = make
        self.model = model
        self.lensModel = lensModel
        self.personIds = personIds
        self.albumIds = albumIds
        self.tagIds = tagIds
        self.takenAfter = takenAfter
        self.takenBefore = takenBefore
        self.rating = rating
        self.page = page
        self.size = size
        self.withExif = withExif
    }
}

public struct MetadataSearchRequest: Codable, Sendable {
    public let ocr: String?
    public let description: String?
    public let originalFileName: String?
    public let type: AssetType?
    public let isFavorite: Bool?
    public let isMotion: Bool?
    public let isNotInAlbum: Bool?
    public let visibility: AssetVisibility?
    public let country: String?
    public let state: String?
    public let city: String?
    public let make: String?
    public let model: String?
    public let lensModel: String?
    public let personIds: [String]?
    public let albumIds: [String]?
    public let tagIds: [String]?
    public let takenAfter: String?
    public let takenBefore: String?
    public let rating: Int?
    public let order: AssetOrder?
    public let page: Int?
    public let size: Int?
    public let withExif: Bool?

    public init(
        ocr: String? = nil,
        description: String? = nil,
        originalFileName: String? = nil,
        type: AssetType? = nil,
        isFavorite: Bool? = nil,
        isMotion: Bool? = nil,
        isNotInAlbum: Bool? = nil,
        visibility: AssetVisibility? = .timeline,
        country: String? = nil,
        state: String? = nil,
        city: String? = nil,
        make: String? = nil,
        model: String? = nil,
        lensModel: String? = nil,
        personIds: [String]? = nil,
        albumIds: [String]? = nil,
        tagIds: [String]? = nil,
        takenAfter: String? = nil,
        takenBefore: String? = nil,
        rating: Int? = nil,
        order: AssetOrder? = .desc,
        page: Int? = 1,
        size: Int? = 60,
        withExif: Bool? = true
    ) {
        self.ocr = ocr
        self.description = description
        self.originalFileName = originalFileName
        self.type = type
        self.isFavorite = isFavorite
        self.isMotion = isMotion
        self.isNotInAlbum = isNotInAlbum
        self.visibility = visibility
        self.country = country
        self.state = state
        self.city = city
        self.make = make
        self.model = model
        self.lensModel = lensModel
        self.personIds = personIds
        self.albumIds = albumIds
        self.tagIds = tagIds
        self.takenAfter = takenAfter
        self.takenBefore = takenBefore
        self.rating = rating
        self.order = order
        self.page = page
        self.size = size
        self.withExif = withExif
    }
}

public enum SearchSuggestionType: String, Sendable, CaseIterable {
    case country
    case state
    case city
    case cameraMake = "camera-make"
    case cameraModel = "camera-model"
    case cameraLensModel = "camera-lens-model"
}

public struct AssetOCRBox: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let assetId: String
    public let text: String
    public let boxScore: Double?
    public let textScore: Double?
    public let x1: Double?
    public let y1: Double?
    public let x2: Double?
    public let y2: Double?
    public let x3: Double?
    public let y3: Double?
    public let x4: Double?
    public let y4: Double?
}

public struct AuthStatus: Codable, Sendable, Equatable {
    public let pinCode: Bool
    public let password: Bool
    public let isElevated: Bool
    public let expiresAt: String?
    public let pinExpiresAt: String?
}

public struct SessionUnlockRequest: Codable, Sendable {
    public let pinCode: String?
    public let password: String?

    public init(pinCode: String? = nil, password: String? = nil) {
        self.pinCode = pinCode
        self.password = password
    }
}

public struct PhotoStack: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let primaryAssetId: String
    public let assets: [Asset]
}

public struct CreateStackRequest: Codable, Sendable {
    public let assetIds: [String]
    public init(assetIds: [String]) { self.assetIds = assetIds }
}

public struct SearchAssetPage: Codable, Sendable, Equatable {
    public let total: Int
    public let count: Int
    public let items: [Asset]
    public let nextPage: String?
}

public struct SearchResponse: Codable, Sendable, Equatable {
    public let assets: SearchAssetPage
}

public struct SearchExploreItem: Codable, Sendable, Equatable, Hashable {
    public let value: String
    public let data: Asset
}

public struct SearchExploreGroup: Codable, Sendable, Equatable {
    public let fieldName: String
    public let items: [SearchExploreItem]
}

public struct SharedLink: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let key: String
    public let type: String
    public let description: String?
    public let expiresAt: String?
    public let allowDownload: Bool
    public let allowUpload: Bool
    public let showMetadata: Bool
    public let slug: String?
    public let album: Album?
    public let assets: [Asset]?

    public var displayTitle: String {
        if let desc = description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            return desc
        }
        if let albumName = album?.albumName, !albumName.isEmpty {
            return albumName
        }
        return type == "ALBUM" ? "Shared Album" : "Shared Photos"
    }

    public var coverAssetID: String? {
        album?.albumThumbnailAssetId ?? assets?.first?.id
    }
}

public struct CreateSharedLinkRequest: Codable, Sendable {
    public let type: String
    public let assetIds: [String]?
    public let albumId: String?
    public let description: String?
    public let allowDownload: Bool
    public let allowUpload: Bool
    public let showMetadata: Bool

    public init(
        type: String,
        assetIds: [String]? = nil,
        albumId: String? = nil,
        description: String? = nil,
        allowDownload: Bool = true,
        allowUpload: Bool = false,
        showMetadata: Bool = true
    ) {
        self.type = type
        self.assetIds = assetIds
        self.albumId = albumId
        self.description = description
        self.allowDownload = allowDownload
        self.allowUpload = allowUpload
        self.showMetadata = showMetadata
    }
}

public struct UploadAssetResponse: Codable, Sendable, Equatable {
    public let id: String
    public let status: String
}

public struct BulkUploadCheckItem: Codable, Sendable {
    public let id: String
    public let checksum: String

    public init(id: String, checksum: String) {
        self.id = id
        self.checksum = checksum
    }
}

public struct BulkUploadCheckRequest: Codable, Sendable {
    public let assets: [BulkUploadCheckItem]
    public init(assets: [BulkUploadCheckItem]) { self.assets = assets }
}

public struct BulkUploadCheckResult: Codable, Sendable, Equatable {
    public let id: String
    public let action: String
    public let assetId: String?
    public let reason: String?
}

public struct BulkUploadCheckResponse: Codable, Sendable, Equatable {
    public let results: [BulkUploadCheckResult]
}

public struct TrashResponse: Codable, Sendable, Equatable {
    public let count: Int
}

// MARK: - Album Activities & Comments

public enum ActivityType: String, Codable, Sendable, Hashable {
    case comment
    case like
}

public struct AlbumActivity: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let assetId: String?
    public let comment: String?
    public let createdAt: String
    public let type: ActivityType
    public let user: UserProfile

    public var createdDate: Date? {
        ImmichDateParser.parse(createdAt)
    }
}

public struct CreateActivityRequest: Codable, Sendable {
    public let albumId: String
    public let assetId: String?
    public let type: ActivityType
    public let comment: String?

    public init(albumId: String, assetId: String? = nil, type: ActivityType, comment: String? = nil) {
        self.albumId = albumId
        self.assetId = assetId
        self.type = type
        self.comment = comment
    }
}

public struct ActivityStatistics: Codable, Sendable, Equatable {
    public let comments: Int
    public let likes: Int

    public init(comments: Int = 0, likes: Int = 0) {
        self.comments = comments
        self.likes = likes
    }
}

// MARK: - Duplicates, Partners, Tags, People Updates

public struct DuplicateGroup: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let duplicateId: String
    public let assets: [Asset]
    public let suggestedKeepAssetIds: [String]?

    public var id: String { duplicateId }
}

public enum PartnerDirection: String, Sendable {
    case sharedBy = "shared-by"
    case sharedWith = "shared-with"
}

public struct Partner: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let email: String
    public let name: String
    public let inTimeline: Bool?
    public let avatarColor: String?
    public let profileImagePath: String?
}

public struct CreateTagRequest: Codable, Sendable {
    public let name: String
    public let color: String?

    public init(name: String, color: String? = nil) {
        self.name = name
        self.color = color
    }
}

public struct UpdatePersonRequest: Codable, Sendable {
    public let name: String?
    public let isFavorite: Bool?
    public let isHidden: Bool?

    public init(name: String? = nil, isFavorite: Bool? = nil, isHidden: Bool? = nil) {
        self.name = name
        self.isFavorite = isFavorite
        self.isHidden = isHidden
    }
}

public struct RandomSearchRequest: Codable, Sendable {
    public let size: Int
    public let type: AssetType?

    public init(size: Int = 12, type: AssetType? = .image) {
        self.size = size
        self.type = type
    }
}

/// Persisted snapshot shared between the Lightwell app and its WidgetKit extension.
public struct WidgetPhotoSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let captureDate: Date?
    public let imageFileName: String

    public init(
        id: String,
        title: String,
        subtitle: String?,
        captureDate: Date?,
        imageFileName: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.captureDate = captureDate
        self.imageFileName = imageFileName
    }
}
