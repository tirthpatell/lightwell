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
    public let isActivityEnabled: Bool?

    /// Nil when the server did not say; the first user is always the owner.
    public func role(of userID: String?) -> AlbumUserRole? {
        guard let entry = albumUsers?.first(where: { $0.user.id == userID }) else { return nil }
        return AlbumUserRole(rawValue: entry.role)
    }

    public var dateRangeFormatted: String? {
        guard let start = ImmichDateParser.parse(startDate) else { return nil }
        let fmt = DateFormatter()
        fmt.timeZone = .gmt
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

/// Bulk endpoints answer 200 even when they refuse some or all items.
public struct BulkOutcome: Sendable, Equatable {
    public let succeeded: Int
    public let alreadyThere: Int
    public let refused: Int

    public init(_ results: [BulkAssetActionResult]) {
        succeeded = results.count(where: \.success)
        alreadyThere = results.count { !$0.success && $0.error == "duplicate" }
        refused = results.count - succeeded - alreadyThere
    }
}

/// "1 item", "1,204 items".
public func counted(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
    "\(count.formatted()) \(count == 1 ? singular : plural ?? singular + "s")"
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
    public let dateTimeOriginal: String?
    public let latitude: Double?
    public let longitude: Double?
    public let livePhotoVideoId: String?

    public init(
        isFavorite: Bool? = nil,
        description: String? = nil,
        visibility: AssetVisibility? = nil,
        rating: Int? = nil,
        dateTimeOriginal: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        livePhotoVideoId: String? = nil
    ) {
        self.livePhotoVideoId = livePhotoVideoId
        self.isFavorite = isFavorite
        self.description = description
        self.visibility = visibility
        self.rating = rating
        self.dateTimeOriginal = dateTimeOriginal
        self.latitude = latitude
        self.longitude = longitude
    }

    private enum CodingKeys: String, CodingKey {
        case isFavorite, description, visibility, rating, dateTimeOriginal, latitude, longitude, livePhotoVideoId
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(isFavorite, forKey: .isFavorite)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(visibility, forKey: .visibility)
        // The server clears a rating with null and rejects 0.
        if rating == 0 {
            try c.encodeNil(forKey: .rating)
        } else {
            try c.encodeIfPresent(rating, forKey: .rating)
        }
        try c.encodeIfPresent(dateTimeOriginal, forKey: .dateTimeOriginal)
        try c.encodeIfPresent(latitude, forKey: .latitude)
        try c.encodeIfPresent(longitude, forKey: .longitude)
        try c.encodeIfPresent(livePhotoVideoId, forKey: .livePhotoVideoId)
    }
}

public struct MemoryData: Codable, Sendable, Equatable, Hashable {
    /// For a birthday this is the year of birth.
    public let year: Int?
    public let personName: String?
}

public struct Memory: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let type: String
    public let memoryAt: String?
    public let data: MemoryData?
    public var assets: [Asset]
    public let isSaved: Bool?

    public var title: String {
        if type == "birthday" {
            guard let name = data?.personName, !name.isEmpty else { return "Birthday" }
            return "\(name)’s Birthday"
        }
        guard type == "on_this_day", let year = data?.year else { return "On This Day" }
        let yearsAgo = max(1, Calendar(identifier: .gregorian).component(.year, from: Date()) - year)
        return yearsAgo == 1 ? "1 Year Ago" : "\(yearsAgo) Years Ago"
    }

    public var subtitle: String? {
        type == "on_this_day" ? data?.year.map(String.init) : nil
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

/// Where a detected piece of text sits, in fractions of the photo's size.
private struct OCRPiece {
    let text: String
    let left: Double
    let middle: Double
    let height: Double

    init?(_ box: AssetOCRBox) {
        text = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let xs: [Double] = [box.x1, box.x2, box.x3, box.x4].compactMap { $0 }
        let ys: [Double] = [box.y1, box.y2, box.y3, box.y4].compactMap { $0 }
        left = xs.min() ?? 0
        if let top = ys.min(), let bottom = ys.max() {
            middle = (top + bottom) / 2
            height = bottom - top
        } else {
            middle = .infinity
            height = 0
        }
    }

    /// The smaller height decides, so a tall heading does not swallow the small lines beside it.
    func isOnLine(_ line: [OCRPiece]) -> Bool {
        let lineMiddle: Double = line.reduce(0) { $0 + $1.middle } / Double(line.count)
        let smallest: Double = line.reduce(height) { min($0, $1.height) }
        return abs(middle - lineMiddle) < smallest / 2
    }
}

extension [AssetOCRBox] {
    /// The server returns the boxes in no useful order. One line of text per line in the photo, top to bottom.
    public var readingOrderText: String {
        var lines: [[OCRPiece]] = []
        for piece in compactMap(OCRPiece.init).sorted(by: { $0.middle < $1.middle }) {
            if let line = lines.last, piece.isOnLine(line) {
                lines[lines.count - 1].append(piece)
            } else {
                lines.append([piece])
            }
        }
        let texts: [String] = lines.map { line in
            line.sorted { $0.left < $1.left }.map(\.text).joined(separator: " ")
        }
        return texts.joined(separator: "\n")
    }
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

/// Exactly six digits.
public struct CreatePinCodeRequest: Codable, Sendable {
    public let pinCode: String
    public init(pinCode: String) { self.pinCode = pinCode }
}

public struct PhotoStack: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let primaryAssetId: String
    public let assets: [Asset]
}

public struct UpdateStackRequest: Codable, Sendable {
    public let primaryAssetId: String
    public init(primaryAssetId: String) { self.primaryAssetId = primaryAssetId }
}

public struct CreateStackRequest: Codable, Sendable {
    public let assetIds: [String]
    public init(assetIds: [String]) { self.assetIds = assetIds }
}

// MARK: - Album Collaborators

public enum AlbumUserRole: String, Codable, Sendable, CaseIterable, Hashable {
    case owner
    case editor
    case viewer
}

public struct AddAlbumUserItem: Codable, Sendable, Equatable {
    public let userId: String
    public let role: AlbumUserRole

    public init(userId: String, role: AlbumUserRole = .editor) {
        self.userId = userId
        self.role = role
    }
}

public struct AddAlbumUsersRequest: Codable, Sendable {
    public let albumUsers: [AddAlbumUserItem]
    public init(albumUsers: [AddAlbumUserItem]) {
        self.albumUsers = albumUsers
    }
}

public struct UpdateAlbumUserRoleRequest: Codable, Sendable {
    public let role: AlbumUserRole
    public init(role: AlbumUserRole) {
        self.role = role
    }
}

// MARK: - Non-Destructive Asset Edits (Crop, Rotate, Mirror)

public enum MirrorAxis: String, Codable, Sendable, Equatable {
    case horizontal
    case vertical
}

public struct CropParameters: Codable, Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = max(0, x)
        self.y = max(0, y)
        self.width = max(1, width)
        self.height = max(1, height)
    }
}

public struct RotateParameters: Codable, Sendable, Equatable {
    public let angle: Int

    public init(angle: Int) {
        let normalized = ((angle % 360) + 360) % 360
        self.angle = min(270, max(0, normalized))
    }
}

public struct MirrorParameters: Codable, Sendable, Equatable {
    public let axis: MirrorAxis
    public init(axis: MirrorAxis) { self.axis = axis }
}

public enum AssetEditActionItem: Codable, Sendable, Equatable {
    case rotate(RotateParameters)
    case mirror(MirrorParameters)
    case crop(CropParameters)

    private enum CodingKeys: String, CodingKey {
        case action
        case parameters
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let action = try c.decode(String.self, forKey: .action)
        switch action {
        case "rotate":
            self = .rotate(try c.decode(RotateParameters.self, forKey: .parameters))
        case "mirror":
            self = .mirror(try c.decode(MirrorParameters.self, forKey: .parameters))
        case "crop":
            self = .crop(try c.decode(CropParameters.self, forKey: .parameters))
        default:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "Unknown edit action \(action)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .rotate(let p):
            try c.encode("rotate", forKey: .action)
            try c.encode(p, forKey: .parameters)
        case .mirror(let p):
            try c.encode("mirror", forKey: .action)
            try c.encode(p, forKey: .parameters)
        case .crop(let p):
            try c.encode("crop", forKey: .action)
            try c.encode(p, forKey: .parameters)
        }
    }
}

public struct AssetEditsRequest: Codable, Sendable, Equatable {
    public let edits: [AssetEditActionItem]
    public init(edits: [AssetEditActionItem]) { self.edits = edits }
}

public struct AssetEditRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let action: String
}

public struct AssetEditsResponse: Codable, Sendable, Equatable {
    public let assetId: String
    public let edits: [AssetEditRecord]
}

public struct ServerPingResponse: Codable, Sendable, Equatable {
    public let res: String
}

public struct SearchAssetPage: Codable, Sendable, Equatable {
    /// Removed in Immich v4.
    public let total: Int?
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
    public let password: String?
    public let album: Album?
    public let assets: [Asset]?

    public var expirationDate: Date? { ImmichDateParser.parse(expiresAt) }
    public var isExpired: Bool { expirationDate.map { $0 <= Date() } ?? false }
    public var hasPassword: Bool { password?.isEmpty == false }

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
    public let expiresAt: String?
    public let password: String?

    public init(
        type: String,
        assetIds: [String]? = nil,
        albumId: String? = nil,
        description: String? = nil,
        allowDownload: Bool = true,
        allowUpload: Bool = false,
        showMetadata: Bool = true,
        expiresAt: Date? = nil,
        password: String? = nil
    ) {
        self.expiresAt = expiresAt.map(ImmichDateParser.iso8601String)
        self.password = password.flatMap { $0.isEmpty ? nil : $0 }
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
    public let isTrashed: Bool?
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
    public var assets: [Asset]
    public let suggestedKeepAssetIds: [String]?

    public var id: String { duplicateId }

    /// The assets to keep: the server's suggestion, or the largest file when it has none.
    /// Never empty for a group with assets, so "keep best" can never trash the whole group.
    public var keepAssetIDs: Set<String> {
        let present = Set(assets.map(\.id))
        let suggested = Set(suggestedKeepAssetIds ?? []).intersection(present)
        if !suggested.isEmpty { return suggested }
        let largest = assets.max { ($0.exifInfo?.fileSizeInByte ?? 0) < ($1.exifInfo?.fileSizeInByte ?? 0) }
        return Set([largest?.id].compactMap { $0 })
    }
}

public struct ResolveDuplicatesRequest: Codable, Sendable {
    public struct Group: Codable, Sendable {
        public let duplicateId: String
        public let keepAssetIds: [String]
        public let trashAssetIds: [String]
    }

    public let groups: [Group]

    public init(duplicateID: String, keep: [String], trash: [String]) {
        groups = [Group(duplicateId: duplicateID, keepAssetIds: keep, trashAssetIds: trash)]
    }
}

public struct UpdatePartnerRequest: Codable, Sendable {
    public let inTimeline: Bool
    public init(inTimeline: Bool) { self.inTimeline = inTimeline }
}

public struct UpsertTagsRequest: Codable, Sendable {
    public let tags: [String]
    public init(tags: [String]) { self.tags = tags }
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

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.decode(String.self, forKey: .email)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        inTimeline = try c.decodeIfPresent(Bool.self, forKey: .inTimeline)
        avatarColor = try c.decodeIfPresent(String.self, forKey: .avatarColor)
        profileImagePath = try c.decodeIfPresent(String.self, forKey: .profileImagePath)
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
    public let visibility: AssetVisibility?
    public let withExif: Bool

    public init(size: Int = 12, type: AssetType? = .image, visibility: AssetVisibility? = .timeline, withExif: Bool = true) {
        self.withExif = withExif
        self.size = size
        self.type = type
        self.visibility = visibility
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
