import Foundation

public enum AssetType: String, Codable, Sendable, Hashable {
    case image = "IMAGE"
    case video = "VIDEO"
    case audio = "AUDIO"
    case other = "OTHER"

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self).uppercased()
        self = AssetType(rawValue: raw) ?? .other
    }
}

public enum AssetVisibility: String, Codable, Sendable, Hashable {
    case timeline
    case archive
    case hidden
    case locked

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self).lowercased()
        self = AssetVisibility(rawValue: raw) ?? .timeline
    }
}

public enum AssetMediaSize: String, Sendable, Hashable {
    case thumbnail
    case preview
    case fullsize
    case original
}

public enum AssetOrder: String, Codable, Sendable, Hashable {
    case asc
    case desc
}

/// Resiliently decodes Immich video durations across server versions:
/// - Immich v3+: integer milliseconds (e.g. `4000` -> 4.0s) or `null`
/// - Immich v1/v2: formatted string `"0:00:04.250"` or `"00:01:12.000"`
public struct AssetDuration: Codable, Sendable, Equatable, Hashable {
    public let seconds: TimeInterval

    public init(seconds: TimeInterval) {
        self.seconds = max(0, seconds)
    }

    public init(milliseconds: Int) {
        self.seconds = max(0, Double(milliseconds) / 1000.0)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.seconds = 0
            return
        }
        if let ms = try? container.decode(Int.self) {
            self.seconds = max(0, Double(ms) / 1000.0)
            return
        }
        if let msDouble = try? container.decode(Double.self) {
            // Treat values >= 100 as milliseconds when coming from numeric Immich fields;
            // Immich v3 always emits integer milliseconds.
            self.seconds = max(0, msDouble / 1000.0)
            return
        }
        if let str = try? container.decode(String.self) {
            self.seconds = Self.parseDurationString(str)
            return
        }
        self.seconds = 0
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Int((seconds * 1000.0).rounded()))
    }

    public static func parseDurationString(_ string: String) -> TimeInterval {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let parts = trimmed.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        case 2: return parts[0] * 60 + parts[1]
        case 1: return parts[0]
        default: return 0
        }
    }

    /// Compact Apple Photos-style duration badge (`0:04`, `1:23`, `1:02:15`).
    public var formattedBadge: String {
        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

/// Parses the date formats emitted across Immich endpoints:
/// - ISO-8601 with fractional seconds & Z (`2026-11-28T07:42:00.000Z`)
/// - ISO-8601 with offset (`2026-11-28T07:42:00+00:00`)
/// - ISO-8601 without timezone (`2026-12-06T16:15:00`, emitted by `/timeline/bucket`)
/// - Bucket date (`2026-12-01`)
public enum ImmichDateParser {
    public static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }

        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let d = standard.date(from: raw) { return d }

        // Local date-time without timezone suffix (e.g. "2026-12-06T16:15:00")
        let localFmt = DateFormatter()
        localFmt.locale = Locale(identifier: "en_US_POSIX")
        localFmt.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in [
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
            "yyyy-MM-dd'T'HH:mm:ss.SSS",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd",
        ] {
            localFmt.dateFormat = pattern
            if let d = localFmt.date(from: raw) {
                return d
            }
        }
        return nil
    }

    public static func iso8601String(from date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: date)
    }
}

public struct ExifInfo: Codable, Sendable, Equatable, Hashable {
    public let make: String?
    public let model: String?
    public let exifImageWidth: Int?
    public let exifImageHeight: Int?
    public let fileSizeInByte: Int64?
    public let orientation: String?
    public let dateTimeOriginal: String?
    public let modifyDate: String?
    public let timeZone: String?
    public let lensModel: String?
    public let fNumber: Double?
    public let focalLength: Double?
    public let iso: Int?
    public let exposureTime: String?
    public let latitude: Double?
    public let longitude: Double?
    public let city: String?
    public let state: String?
    public let country: String?
    public let description: String?
    public let rating: Int?

    public var cameraSummary: String? {
        let parts = [make, model].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 2, parts[1].localizedCaseInsensitiveContains(parts[0]) {
            return parts[1]
        }
        return parts.joined(separator: " ")
    }

    public var locationSummary: String? {
        let parts = [city, state, country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var deduped: [String] = []
        for p in parts where !deduped.contains(p) {
            deduped.append(p)
        }
        return deduped.joined(separator: ", ")
    }

    public var exposureSpecs: [String] {
        var specs: [String] = []
        if let focalLength {
            let formatted = focalLength.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(focalLength)) mm"
                : String(format: "%.1f mm", focalLength)
            specs.append(formatted)
        }
        if let fNumber {
            let formatted = fNumber.truncatingRemainder(dividingBy: 1) == 0
                ? "ƒ/\(Int(fNumber))"
                : String(format: "ƒ/%.1f", fNumber)
            specs.append(formatted)
        }
        if let exposureTime, !exposureTime.isEmpty {
            specs.append("\(exposureTime) s")
        }
        if let iso {
            specs.append("ISO \(iso)")
        }
        return specs
    }

    public var hasCoordinates: Bool {
        guard let lat = latitude, let lon = longitude else { return false }
        return lat.isFinite && lon.isFinite && !(lat == 0 && lon == 0)
    }
}

public struct AssetStack: Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let assetCount: Int
    public let primaryAssetId: String
}

public struct Tag: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let value: String
    public let color: String?
}

public struct Person: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let birthDate: String?
    public let thumbnailPath: String?
    public let isHidden: Bool?
    public let isFavorite: Bool?

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Unnamed" : trimmed
    }
}

public struct PeopleResponse: Codable, Sendable, Equatable {
    public let people: [Person]
    public let total: Int?
    public let hidden: Int?
    public let hasNextPage: Bool?
}

public struct Asset: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let ownerId: String?
    public let type: AssetType
    public let originalFileName: String
    public let originalMimeType: String?
    public let thumbhash: String?
    public let fileCreatedAt: String
    public let fileModifiedAt: String?
    public let localDateTime: String?
    public let createdAt: String?
    public let updatedAt: String?
    public var isFavorite: Bool
    public var isArchived: Bool?
    public var isTrashed: Bool?
    public var visibility: AssetVisibility?
    public let duration: AssetDuration?
    public let exifInfo: ExifInfo?
    public let livePhotoVideoId: String?
    public let people: [Person]?
    public let tags: [Tag]?
    public let stack: AssetStack?
    public let width: Int?
    public let height: Int?

    public var isVideo: Bool { type == .video }
    public var isLivePhoto: Bool { livePhotoVideoId != nil }

    public var captureDate: Date? {
        ImmichDateParser.parse(localDateTime)
            ?? ImmichDateParser.parse(exifInfo?.dateTimeOriginal)
            ?? ImmichDateParser.parse(fileCreatedAt)
    }

    public var pixelWidth: Int? {
        width ?? exifInfo?.exifImageWidth
    }

    public var pixelHeight: Int? {
        height ?? exifInfo?.exifImageHeight
    }

    public var aspectRatio: Double {
        guard let w = pixelWidth, let h = pixelHeight, h > 0 else { return 1.0 }
        return Double(w) / Double(h)
    }

    public var effectiveVisibility: AssetVisibility {
        if let visibility { return visibility }
        if isArchived == true { return .archive }
        return .timeline
    }
}
