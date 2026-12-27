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
/// - ISO-8601 with or without fractional seconds, `Z` or an offset
/// - ISO-8601 without timezone (`2026-12-06T16:15:00`, emitted by `/timeline/bucket`), read as UTC
/// - Bucket date (`2026-12-01`)
///
/// Hand-written because it runs for every header and scroll step; creating formatters there is slow.
public enum ImmichDateParser {
    public static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        var bytes = Array(raw.utf8)[...]

        func number(_ digits: Int) -> Int? {
            guard bytes.count >= digits else { return nil }
            var value = 0
            for byte in bytes.prefix(digits) {
                guard (48...57).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            bytes = bytes.dropFirst(digits)
            return value
        }
        func skip(_ character: Character) -> Bool {
            guard bytes.first == character.asciiValue else { return false }
            bytes = bytes.dropFirst()
            return true
        }

        guard let year = number(4), skip("-"), let month = number(2), skip("-"), let day = number(2),
              (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var seconds = Double(daysSinceEpoch(year: year, month: month, day: day)) * 86_400
        if bytes.isEmpty { return Date(timeIntervalSince1970: seconds) }

        guard skip("T") || skip(" "), let hour = number(2), skip(":"), let minute = number(2) else { return nil }
        seconds += Double(hour * 3600 + minute * 60)
        if skip(":") {
            guard let second = number(2) else { return nil }
            seconds += Double(second)
        }
        if skip(".") {
            var scale = 0.1
            while let digit = number(1) {
                seconds += Double(digit) * scale
                scale /= 10
            }
        }
        if bytes.isEmpty || skip("Z") {
            return bytes.isEmpty ? Date(timeIntervalSince1970: seconds) : nil
        }
        let sign: Int
        if skip("+") { sign = 1 } else if skip("-") { sign = -1 } else { return nil }
        guard let offsetHours = number(2) else { return nil }
        _ = skip(":")
        let offsetMinutes = number(2) ?? 0
        guard bytes.isEmpty else { return nil }
        return Date(timeIntervalSince1970: seconds - Double(sign * (offsetHours * 3600 + offsetMinutes * 60)))
    }

    /// Days from 1970-01-01 in the proleptic Gregorian calendar (Howard Hinnant's `days_from_civil`).
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    public static func iso8601String(from date: Date) -> String {
        date.formatted(.iso8601.year().month().day().timeZone(separator: .omitted)
            .time(includingFractionalSeconds: true).timeSeparator(.colon))
    }

    /// Writes a wall-clock time (a date whose UTC reading is the local time) with its real offset,
    /// e.g. `2026-12-06T16:15:00.000-08:00`.
    public static func iso8601String(wallClock: Date, offset: TimeInterval) -> String {
        let minutes = Int((offset / 60).rounded())
        let suffix = String(format: "%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
        return iso8601String(from: wallClock).replacingOccurrences(of: "Z", with: suffix)
    }
}

extension Date {
    /// Immich hands out capture times as wall-clock time marked UTC. Formatting them in the phone's own
    /// time zone would shift them, so they are always shown in GMT.
    public func wallClockFormatted(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        var style = Date.FormatStyle(date: date, time: time)
        style.timeZone = .gmt
        return style.format(self)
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
    public let projectionType: String?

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

    /// The full path of a nested tag: "Trips/2024" and "Work/2024" are both named "2024".
    public var displayName: String { value.isEmpty ? name : value.replacingOccurrences(of: "/", with: " / ") }
}

public struct Person: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let birthDate: String?
    public let thumbnailPath: String?
    public let isHidden: Bool?
    public let isFavorite: Bool?
    /// Changes when another face picture is chosen.
    public let updatedAt: String?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        birthDate = try c.decodeIfPresent(String.self, forKey: .birthDate)
        thumbnailPath = try c.decodeIfPresent(String.self, forKey: .thumbnailPath)
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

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
    public let isEdited: Bool?

    public var isVideo: Bool { type == .video }

    /// The server refuses to edit these.
    public var isEditable: Bool {
        let name = originalFileName.lowercased()
        return !isVideo && !isLivePhoto && !name.hasSuffix(".gif") && !name.hasSuffix(".svg")
            && exifInfo?.projectionType != "EQUIRECTANGULAR"
    }
    public var isLivePhoto: Bool { livePhotoVideoId != nil }

    /// Wall-clock time where the photo was taken, encoded as UTC (see `Date.wallClockFormatted`).
    public var captureDate: Date? {
        ImmichDateParser.parse(localDateTime)
            ?? ImmichDateParser.parse(exifInfo?.dateTimeOriginal)
            ?? ImmichDateParser.parse(fileCreatedAt)
    }

    /// Offset from UTC where the photo was taken.
    public var captureTimeZoneOffset: TimeInterval {
        guard let local = ImmichDateParser.parse(localDateTime),
              let instant = ImmichDateParser.parse(fileCreatedAt)
        else { return 0 }
        let minutes = (local.timeIntervalSince(instant) / 60).rounded()
        return abs(minutes) <= 14 * 60 ? minutes * 60 : 0
    }

    /// Camera photos can hold HDR, which the server's previews leave out. Raw files and panoramas over 20 MB
    /// are not worth downloading for it.
    public var mayContainHDR: Bool {
        guard exifInfo?.make?.isEmpty == false, (exifInfo?.fileSizeInByte ?? .max) <= 20_000_000 else { return false }
        return ["heic", "heif", "jpg", "jpeg", "avif"].contains { originalFileName.lowercased().hasSuffix("." + $0) }
    }

    /// Upright pixel size of the untouched file; crop coordinates refer to this.
    public var originalPixelSize: (width: Int, height: Int)? {
        guard let w = exifInfo?.exifImageWidth, let h = exifInfo?.exifImageHeight, w > 0, h > 0 else {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return (width, height)
        }
        // EXIF orientations 5-8 are stored on their side.
        let isSideways = ["5", "6", "7", "8", "-90", "90"].contains(exifInfo?.orientation ?? "")
        return isSideways ? (h, w) : (w, h)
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
