import Foundation

/// Authentication mechanism for a self-hosted Immich server.
public enum AuthMethod: String, Codable, Sendable, Hashable {
    case sessionToken
    case apiKey
}

/// Persisted metadata for a connected Immich server account.
/// Credentials (access token or API key) are stored separately in Keychain,
/// namespaced by `id`.
public struct ServerAccount: Codable, Sendable, Identifiable, Hashable {
    public private(set) var id: UUID
    public var serverURL: URL
    public var localServerURL: URL?
    public var preferLocalURL: Bool
    public var autoSwitchLocalURL: Bool
    public var userID: String
    public var email: String
    public var displayName: String
    public var isAdmin: Bool
    public var authMethod: AuthMethod
    public var serverVersion: String?
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        serverURL: URL,
        localServerURL: URL? = nil,
        preferLocalURL: Bool = false,
        autoSwitchLocalURL: Bool = true,
        userID: String,
        email: String,
        displayName: String,
        isAdmin: Bool = false,
        authMethod: AuthMethod = .sessionToken,
        serverVersion: String? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.serverURL = serverURL
        self.localServerURL = localServerURL
        self.preferLocalURL = preferLocalURL
        self.autoSwitchLocalURL = autoSwitchLocalURL
        self.userID = userID
        self.email = email
        self.displayName = displayName
        self.isAdmin = isAdmin
        self.authMethod = authMethod
        self.serverVersion = serverVersion
        self.addedAt = addedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        serverURL = try c.decode(URL.self, forKey: .serverURL)
        localServerURL = try c.decodeIfPresent(URL.self, forKey: .localServerURL)
        preferLocalURL = try c.decodeIfPresent(Bool.self, forKey: .preferLocalURL) ?? false
        autoSwitchLocalURL = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchLocalURL) ?? true
        userID = try c.decode(String.self, forKey: .userID)
        email = try c.decode(String.self, forKey: .email)
        displayName = try c.decode(String.self, forKey: .displayName)
        isAdmin = try c.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .sessionToken
        serverVersion = try c.decodeIfPresent(String.self, forKey: .serverVersion)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// Signing in again must keep the old identity: backup settings, offline albums and caches are stored under it.
    public func adoptingID(_ id: UUID) -> ServerAccount {
        var copy = self
        copy.id = id
        return copy
    }

    /// Active endpoint URL respecting the user's local-network preference.
    public var activeServerURL: URL {
        if preferLocalURL, let localServerURL {
            return localServerURL
        }
        return serverURL
    }

    public var hostDisplayName: String {
        activeServerURL.host() ?? activeServerURL.absoluteString
    }

    public var initials: String {
        let parts = displayName
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
            .compactMap { $0.first }
        if !parts.isEmpty {
            return String(parts).uppercased()
        }
        return String(email.prefix(2)).uppercased()
    }
}

/// Normalizes user-entered Immich server URLs consistently.
public enum ServerURLNormalizer {
    public static func normalize(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ImmichError.invalidServerURL(raw)
        }

        var candidate = trimmed
        if !candidate.contains("://") {
            candidate = (isLikelyLocal(candidate) ? "http://" : "https://") + candidate
        }

        // Trim trailing slashes and accidental `/api` suffix
        while candidate.hasSuffix("/") {
            candidate.removeLast()
        }
        if candidate.lowercased().hasSuffix("/api") {
            candidate.removeLast(4)
            while candidate.hasSuffix("/") {
                candidate.removeLast()
            }
        }

        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host,
              !host.isEmpty,
              let url = components.url
        else {
            throw ImmichError.invalidServerURL(raw)
        }
        return url
    }

    /// Private address ranges (and Tailscale's 100.64/10), single-label names and local-only suffixes. Anything
    /// else gets https, so that a password is not sent in the clear by accident.
    private static func isLikelyLocal(_ address: String) -> Bool {
        // The same parser that later decides where requests go.
        guard let parsed = URLComponents(string: "http://" + address)?.host?.lowercased() else { return false }
        let host = parsed.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.contains(":") {
            return host == "::1" || ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains { host.hasPrefix($0) }
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        if octets.count == 4, let a = octets[0], let b = octets[1], octets[2] != nil, octets[3] != nil {
            return a == 10 || a == 127 || (a == 192 && b == 168)
                || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
        }
        return !host.contains(".")
            || [".local", ".lan", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
    }
}

public struct ServerVersion: Codable, Sendable, Equatable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// A number in current servers (`rc.2` -> `2`), text in older ones.
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        major = try c.decode(Int.self, forKey: .major)
        minor = try c.decode(Int.self, forKey: .minor)
        patch = try c.decode(Int.self, forKey: .patch)
        if let number = try? c.decode(Int.self, forKey: .prerelease) {
            prerelease = "rc.\(number)"
        } else {
            prerelease = try? c.decode(String.self, forKey: .prerelease)
        }
    }

    public var formatted: String {
        if let prerelease, !prerelease.isEmpty {
            return "v\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "v\(major).\(minor).\(patch)"
    }
}

public struct ServerAbout: Codable, Sendable, Equatable {
    public let version: String
    public let versionUrl: String?
    public let licensed: Bool?
    public let nodejs: String?
    public let exiftool: String?
    public let ffmpeg: String?
    public let libvips: String?
    public let imagemagick: String?
}

public struct ServerFeatures: Codable, Sendable, Equatable {
    public let smartSearch: Bool
    public let facialRecognition: Bool
    public let duplicateDetection: Bool
    public let map: Bool
    public let reverseGeocoding: Bool
    public let search: Bool
    public let trash: Bool
    public let oauth: Bool
    public let ocr: Bool
    public let passwordLogin: Bool

    public init(
        smartSearch: Bool = false,
        facialRecognition: Bool = false,
        duplicateDetection: Bool = false,
        map: Bool = false,
        reverseGeocoding: Bool = false,
        search: Bool = true,
        trash: Bool = true,
        oauth: Bool = false,
        ocr: Bool = false,
        passwordLogin: Bool = true
    ) {
        self.smartSearch = smartSearch
        self.facialRecognition = facialRecognition
        self.duplicateDetection = duplicateDetection
        self.map = map
        self.reverseGeocoding = reverseGeocoding
        self.search = search
        self.trash = trash
        self.oauth = oauth
        self.ocr = ocr
        self.passwordLogin = passwordLogin
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        smartSearch = try c.decodeIfPresent(Bool.self, forKey: .smartSearch) ?? false
        facialRecognition = try c.decodeIfPresent(Bool.self, forKey: .facialRecognition) ?? false
        duplicateDetection = try c.decodeIfPresent(Bool.self, forKey: .duplicateDetection) ?? false
        map = try c.decodeIfPresent(Bool.self, forKey: .map) ?? false
        reverseGeocoding = try c.decodeIfPresent(Bool.self, forKey: .reverseGeocoding) ?? false
        search = try c.decodeIfPresent(Bool.self, forKey: .search) ?? true
        trash = try c.decodeIfPresent(Bool.self, forKey: .trash) ?? true
        oauth = try c.decodeIfPresent(Bool.self, forKey: .oauth) ?? false
        ocr = try c.decodeIfPresent(Bool.self, forKey: .ocr) ?? false
        passwordLogin = try c.decodeIfPresent(Bool.self, forKey: .passwordLogin) ?? true
    }
}

public struct ServerStorage: Codable, Sendable, Equatable {
    public let diskSize: String
    public let diskUse: String
    public let diskAvailable: String
    public let diskSizeRaw: Int64
    public let diskUseRaw: Int64
    public let diskAvailableRaw: Int64
    public let diskUsagePercentage: Double
}

public struct LoginRequest: Codable, Sendable {
    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }
}

public struct LoginResponse: Codable, Sendable, Equatable {
    public let accessToken: String
    public let userId: String
    public let userEmail: String
    public let name: String
    public let isAdmin: Bool
    public let profileImagePath: String?
    public let shouldChangePassword: Bool?
    public let isOnboarded: Bool?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decode(String.self, forKey: .accessToken)
        userId = try c.decode(String.self, forKey: .userId)
        userEmail = try c.decode(String.self, forKey: .userEmail)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isAdmin = try c.decode(Bool.self, forKey: .isAdmin)
        profileImagePath = try c.decodeIfPresent(String.self, forKey: .profileImagePath)
        shouldChangePassword = try c.decodeIfPresent(Bool.self, forKey: .shouldChangePassword)
        isOnboarded = try c.decodeIfPresent(Bool.self, forKey: .isOnboarded)
    }
}

public struct UserProfile: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let email: String
    public let name: String
    public let profileImagePath: String?
    public let avatarColor: String?
    public let isAdmin: Bool?
    public let quotaSizeInBytes: Int64?
    public let quotaUsageInBytes: Int64?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.decode(String.self, forKey: .email)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        profileImagePath = try c.decodeIfPresent(String.self, forKey: .profileImagePath)
        avatarColor = try c.decodeIfPresent(String.self, forKey: .avatarColor)
        isAdmin = try c.decodeIfPresent(Bool.self, forKey: .isAdmin)
        quotaSizeInBytes = try c.decodeIfPresent(Int64.self, forKey: .quotaSizeInBytes)
        quotaUsageInBytes = try c.decodeIfPresent(Int64.self, forKey: .quotaUsageInBytes)
    }

    public var displayName: String { name.isEmpty ? email : name }
}

public struct AssetStatistics: Codable, Sendable, Equatable {
    public let images: Int
    public let videos: Int
    public let total: Int

    public init(images: Int = 0, videos: Int = 0, total: Int = 0) {
        self.images = images
        self.videos = videos
        self.total = total
    }
}

public struct ServerConfig: Codable, Sendable, Equatable {
    public let oauthButtonText: String
    public let loginPageMessage: String
    public let trashDays: Int
    public let externalDomain: String
    public let maintenanceMode: Bool

    public init(
        oauthButtonText: String = "Login with OAuth",
        loginPageMessage: String = "",
        trashDays: Int = 30,
        externalDomain: String = "",
        maintenanceMode: Bool = false
    ) {
        self.oauthButtonText = oauthButtonText
        self.loginPageMessage = loginPageMessage
        self.trashDays = trashDays
        self.externalDomain = externalDomain
        self.maintenanceMode = maintenanceMode
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        oauthButtonText = try c.decodeIfPresent(String.self, forKey: .oauthButtonText) ?? "Login with OAuth"
        loginPageMessage = try c.decodeIfPresent(String.self, forKey: .loginPageMessage) ?? ""
        trashDays = try c.decodeIfPresent(Int.self, forKey: .trashDays) ?? 30
        externalDomain = try c.decodeIfPresent(String.self, forKey: .externalDomain) ?? ""
        maintenanceMode = try c.decodeIfPresent(Bool.self, forKey: .maintenanceMode) ?? false
    }
}

public struct OAuthAuthorizeRequest: Codable, Sendable {
    public let redirectUri: String
    public let state: String?
    public let codeChallenge: String?

    public init(redirectUri: String, state: String? = nil, codeChallenge: String? = nil) {
        self.redirectUri = redirectUri
        self.state = state
        self.codeChallenge = codeChallenge
    }
}

public struct OAuthAuthorizeResponse: Codable, Sendable, Equatable {
    public let url: String
}

public struct OAuthCallbackRequest: Codable, Sendable {
    public let url: String
    public let state: String?
    public let codeVerifier: String?

    public init(url: String, state: String? = nil, codeVerifier: String? = nil) {
        self.url = url
        self.state = state
        self.codeVerifier = codeVerifier
    }
}
