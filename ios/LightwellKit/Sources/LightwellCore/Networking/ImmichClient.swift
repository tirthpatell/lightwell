import Foundation

public enum ImmichError: Error, LocalizedError, Sendable, Equatable {
    case invalidServerURL(String)
    case invalidResponse
    case unauthorized
    case forbidden
    case notFound
    case serverError(statusCode: Int, message: String?)
    case decodingFailed(String)
    case networkError(String)
    /// The server refused the request and explained why in words meant for people (wrong password, wrong PIN).
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL(let raw):
            return "Invalid server address: \(raw)"
        case .invalidResponse:
            return "Unexpected response from server."
        case .unauthorized:
            return "Session expired or credentials are invalid. Please sign in again."
        case .forbidden:
            return "You do not have permission to perform this action."
        case .notFound:
            return "The requested item could not be found."
        case .serverError(let code, let message):
            if let message, !message.isEmpty {
                return "Server error (\(code)): \(message)"
            }
            return "Server returned status code \(code)."
        case .decodingFailed(let detail):
            return "Could not read server data: \(detail)"
        case .networkError(let detail):
            return "Network error: \(detail)"
        case .rejected(let message):
            return message
        }
    }
}

/// Credential bundle passed to `ImmichClient`.
public struct ImmichCredentials: Sendable, Equatable {
    public let method: AuthMethod
    public let secret: String

    public init(method: AuthMethod, secret: String) {
        self.method = method
        self.secret = secret
    }

    public func apply(to request: inout URLRequest) {
        switch method {
        case .sessionToken:
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        case .apiKey:
            request.setValue(secret, forHTTPHeaderField: "x-api-key")
        }
    }
}

/// Abstract HTTP transport so `ImmichClient` is unit-testable without live network calls.
public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Sends the file as the request body without loading it into memory.
    func upload(for request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse)
    /// Downloads the response body into a temporary file the caller must move or delete.
    func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse)
}

extension HTTPTransport {
    public func upload(for request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        var req = request
        req.httpBody = try Data(contentsOf: fileURL)
        return try await data(for: req)
    }

    public func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        let url = FileManager.default.temporaryDirectory.appending(path: "download-\(UUID().uuidString)")
        try data.write(to: url)
        return (url, response)
    }
}

public struct URLSessionTransport: HTTPTransport {
    /// No cookies: Immich's login cookie would otherwise override the API key or token of a second account
    /// on the same host. No URL cache: `ImagePipeline` has its own, and a stale entry would hide saved edits.
    public static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        // Without any answer for this long the connection is dead; the default of 60 s leaves screens hanging.
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private let session: URLSession

    public init(session: URLSession = URLSessionTransport.sharedSession) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await perform {
            #if canImport(FoundationNetworking)
            try await session.data(for: request)
            #else
            try await session.data(for: request, delegate: RedirectAuthorizer(request))
            #endif
        }
    }

    public func upload(for request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await perform {
            #if canImport(FoundationNetworking)
            try await session.upload(for: request, fromFile: fileURL)
            #else
            try await session.upload(for: request, fromFile: fileURL, delegate: RedirectAuthorizer(request))
            #endif
        }
    }

    public func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        try await perform {
            #if canImport(FoundationNetworking)
            try await session.download(for: request)
            #else
            try await session.download(for: request, delegate: RedirectAuthorizer(request))
            #endif
        }
    }

    private func perform<Body>(_ work: () async throws -> (Body, URLResponse)) async throws -> (Body, HTTPURLResponse) {
        do {
            let (body, response) = try await work()
            guard let http = response as? HTTPURLResponse else {
                throw ImmichError.invalidResponse
            }
            return (body, http)
        } catch let err as ImmichError {
            throw err
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw ImmichError.networkError(error.localizedDescription)
        }
    }
}

#if !canImport(FoundationNetworking)
/// Decides which redirects keep the sign-in. URLSession always drops `Authorization` and always forwards
/// `x-api-key`, even to another server.
private final class RedirectAuthorizer: NSObject, URLSessionTaskDelegate, Sendable {
    private let original: URLRequest

    init(_ request: URLRequest) {
        original = request
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        var next = request
        let isTrusted = original.url.flatMap { from in request.url?.mayReceiveCredentials(of: from) } ?? false
        for header in ["Authorization", "x-api-key"] {
            next.setValue(isTrusted ? original.value(forHTTPHeaderField: header) : nil, forHTTPHeaderField: header)
        }
        return next
    }
}
#endif

extension URL {
    /// Same origin, or the same host upgraded from http to https.
    func mayReceiveCredentials(of original: URL) -> Bool {
        guard let host = host()?.lowercased(), host == original.host()?.lowercased() else { return false }
        let (scheme, oldScheme) = (scheme?.lowercased(), original.scheme?.lowercased())
        if scheme == "https", oldScheme == "http" { return true }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return scheme == oldScheme && port(self) == port(original)
    }
}

/// Immich sends `message` as text or as a list, and v4 adds validation details in `errors`.
private struct ServerErrorEnvelope: Decodable {
    let message: String?

    private struct Detail: Decodable { let message: String? }
    private enum CodingKeys: String, CodingKey { case message, errors }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var parts: [String] = []
        if let text = try? c.decode(String.self, forKey: .message) {
            parts = [text]
        } else if let list = try? c.decode([String].self, forKey: .message) {
            parts = list
        }
        if let details = try? c.decode([Detail].self, forKey: .errors) {
            let messages = details.compactMap(\.message)
            if !messages.isEmpty { parts = messages }
        }
        message = parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Strict Swift 6 actor encapsulating the Immich REST API.
public actor ImmichClient {
    nonisolated public let baseURL: URL
    nonisolated public let credentials: ImmichCredentials?
    private let transport: any HTTPTransport
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        baseURL: URL,
        credentials: ImmichCredentials? = nil,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.transport = transport
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    // MARK: - URL Construction

    nonisolated public func apiURL(path: String, queryItems: [URLQueryItem] = []) -> URL {
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let base = baseURL.appending(path: "api").appending(path: cleanPath)
        guard !queryItems.isEmpty,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else {
            return base
        }
        components.queryItems = queryItems
        return components.url ?? base
    }

    nonisolated public func thumbnailURL(
        assetID: String,
        size: AssetMediaSize = .thumbnail,
        edited: Bool = true
    ) -> URL {
        apiURL(
            path: "assets/\(assetID)/thumbnail",
            queryItems: [
                URLQueryItem(name: "size", value: size.rawValue),
                URLQueryItem(name: "edited", value: edited ? "true" : "false"),
            ]
        )
    }

    /// `edited` returns the cropped or rotated version when the asset has edits (the server default is the untouched file).
    nonisolated public func originalURL(assetID: String, edited: Bool = false) -> URL {
        apiURL(
            path: "assets/\(assetID)/original",
            queryItems: edited ? [URLQueryItem(name: "edited", value: "true")] : []
        )
    }

    nonisolated public func videoPlaybackURL(assetID: String) -> URL {
        apiURL(path: "assets/\(assetID)/video/playback")
    }

    nonisolated public func personThumbnailURL(personID: String) -> URL {
        apiURL(path: "people/\(personID)/thumbnail")
    }

    nonisolated public func userProfileImageURL(userID: String) -> URL {
        apiURL(path: "users/\(userID)/profile-image")
    }

    nonisolated public func authorizedRequest(for url: URL, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        credentials?.apply(to: &req)
        return req
    }

    /// Creates an `HTTPCookie` matching Immich's session cookie (`immich_access_token`),
    /// suitable for authenticating `AVURLAsset` via `AVURLAssetHTTPCookiesKey`.
    nonisolated public func videoSessionCookies() -> [HTTPCookie] {
        guard let credentials, credentials.method == .sessionToken,
              let host = baseURL.host()
        else {
            return []
        }
        var props: [HTTPCookiePropertyKey: Any] = [
            .domain: host,
            .path: "/",
            .name: "immich_access_token",
            .value: credentials.secret,
            .version: "0",
        ]
        if baseURL.scheme?.lowercased() == "https" {
            props[.secure] = "TRUE"
        }
        if let cookie = HTTPCookie(properties: props) {
            return [cookie]
        }
        return []
    }

    // MARK: - Server & Authentication

    public func fetchServerVersion() async throws -> ServerVersion {
        try await request("GET", path: "server/version", authenticated: false)
    }

    public func pingServer() async throws -> ServerPingResponse {
        try await request("GET", path: "server/ping", authenticated: false)
    }

    public func fetchServerAbout() async throws -> ServerAbout {
        try await request("GET", path: "server/about")
    }

    public func fetchServerFeatures() async throws -> ServerFeatures {
        try await request("GET", path: "server/features", authenticated: false)
    }

    public func fetchServerConfig() async throws -> ServerConfig {
        try await request("GET", path: "server/config", authenticated: false)
    }

    public func fetchServerStorage() async throws -> ServerStorage {
        try await request("GET", path: "server/storage")
    }

    public func startOAuth(
        redirectURI: String,
        state: String,
        codeChallenge: String
    ) async throws -> OAuthAuthorizeResponse {
        try await request(
            "POST",
            path: "oauth/authorize",
            body: OAuthAuthorizeRequest(
                redirectUri: redirectURI,
                state: state,
                codeChallenge: codeChallenge
            ),
            authenticated: false
        )
    }

    public func finishOAuth(
        callbackURL: String,
        state: String,
        codeVerifier: String
    ) async throws -> LoginResponse {
        try await request(
            "POST",
            path: "oauth/callback",
            body: OAuthCallbackRequest(
                url: callbackURL,
                state: state,
                codeVerifier: codeVerifier
            ),
            authenticated: false
        )
    }

    public func login(email: String, password: String) async throws -> LoginResponse {
        try await request(
            "POST",
            path: "auth/login",
            body: LoginRequest(email: email, password: password),
            authenticated: false
        )
    }

    public func logout() async throws {
        try await requestVoid("POST", path: "auth/logout")
    }

    public func fetchCurrentUser() async throws -> UserProfile {
        try await request("GET", path: "users/me")
    }

    public func fetchUsers() async throws -> [UserProfile] {
        try await request("GET", path: "users")
    }

    public func fetchAssetStatistics(
        isFavorite: Bool? = nil,
        isTrashed: Bool? = nil,
        visibility: AssetVisibility? = nil
    ) async throws -> AssetStatistics {
        var items: [URLQueryItem] = []
        if let isFavorite {
            items.append(URLQueryItem(name: "isFavorite", value: isFavorite ? "true" : "false"))
        }
        if let isTrashed {
            items.append(URLQueryItem(name: "isTrashed", value: isTrashed ? "true" : "false"))
        }
        if let visibility {
            items.append(URLQueryItem(name: "visibility", value: visibility.rawValue))
        }
        return try await request("GET", path: "assets/statistics", queryItems: items)
    }

    // MARK: - Timeline

    public func fetchTimeBuckets(filter: TimelineFilter = .timeline) async throws -> [TimeBucketSummary] {
        try await request("GET", path: "timeline/buckets", queryItems: filter.queryItems)
    }

    public func fetchTimeBucket(timeBucket: String, filter: TimelineFilter = .timeline) async throws -> TimeBucketPayload {
        var items = filter.queryItems
        items.append(URLQueryItem(name: "timeBucket", value: timeBucket))
        return try await request("GET", path: "timeline/bucket", queryItems: items)
    }

    // MARK: - Assets

    public func fetchAsset(id: String) async throws -> Asset {
        try await request("GET", path: "assets/\(id)")
    }

    public func updateAsset(id: String, update: UpdateAssetRequest) async throws -> Asset {
        try await withUpdateMethod { try await request($0, path: "assets/\(id)", body: update) }
    }

    public func updateAssets(_ update: BulkUpdateAssetsRequest) async throws {
        try await withUpdateMethod { try await requestVoid($0, path: "assets", body: update) }
    }

    public func resolveDuplicates(_ payload: ResolveDuplicatesRequest) async throws -> [BulkAssetActionResult] {
        try await request("POST", path: "duplicates/resolve", body: payload)
    }

    /// Immich v3 updates assets and people with `PUT`; v4 documents `PATCH` and only keeps `PUT` as an alias.
    private func withUpdateMethod<T>(_ send: (String) async throws -> T) async throws -> T {
        do {
            return try await send("PUT")
        } catch ImmichError.notFound {
            return try await send("PATCH")
        }
    }

    public func deleteAssets(ids: [String], force: Bool = false) async throws {
        try await requestVoid("DELETE", path: "assets", body: BulkDeleteAssetsRequest(ids: ids, force: force))
    }

    public func restoreAssets(ids: [String]) async throws -> TrashResponse {
        try await request("POST", path: "trash/restore/assets", body: BulkIDsRequest(ids: ids))
    }

    public func emptyTrash() async throws -> TrashResponse {
        try await request("POST", path: "trash/empty")
    }

    public func fetchData(url: URL) async throws -> Data {
        let req = authorizedRequest(for: url)
        let (data, response) = try await transport.data(for: req)
        try validateStatus(response, data: data)
        return data
    }

    /// Streams a file to disk instead of memory (originals and videos can be several gigabytes).
    public func downloadFile(url: URL, to destination: URL) async throws {
        let (temporary, response) = try await transport.download(for: authorizedRequest(for: url))
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (200..<300).contains(response.statusCode) else {
            try validateStatus(response, data: (try? Data(contentsOf: temporary)) ?? Data())
            return
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    // MARK: - Upload & Deduplication

    public func checkBulkUpload(items: [BulkUploadCheckItem]) async throws -> BulkUploadCheckResponse {
        try await request("POST", path: "assets/bulk-upload-check", body: BulkUploadCheckRequest(assets: items))
    }

    /// Uploads a multipart body prepared by `UploadBodyWriter`.
    public func uploadAsset(_ upload: PreparedUpload) async throws -> UploadAssetResponse {
        var req = authorizedRequest(for: apiURL(path: "assets"), method: "POST")
        req.timeoutInterval = 300
        req.setValue("multipart/form-data; boundary=\(upload.boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(upload.sha1Hex, forHTTPHeaderField: "x-immich-checksum")

        let (respData, response) = try await transport.upload(for: req, fromFile: upload.bodyURL)
        try validateStatus(response, data: respData)
        do {
            return try decoder.decode(UploadAssetResponse.self, from: respData)
        } catch {
            throw ImmichError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - Albums

    public func fetchAlbums(shared: Bool? = nil) async throws -> [Album] {
        var items: [URLQueryItem] = []
        if let shared {
            items.append(URLQueryItem(name: "shared", value: shared ? "true" : "false"))
        }
        return try await request("GET", path: "albums", queryItems: items)
    }

    public func fetchAlbum(id: String) async throws -> Album {
        try await request("GET", path: "albums/\(id)")
    }

    public func createAlbum(_ payload: CreateAlbumRequest) async throws -> Album {
        try await request("POST", path: "albums", body: payload)
    }

    public func updateAlbum(id: String, payload: UpdateAlbumRequest) async throws -> Album {
        try await request("PATCH", path: "albums/\(id)", body: payload)
    }

    public func deleteAlbum(id: String) async throws {
        try await requestVoid("DELETE", path: "albums/\(id)")
    }

    public func addAssetsToAlbum(albumID: String, assetIDs: [String]) async throws -> [BulkAssetActionResult] {
        try await request("PUT", path: "albums/\(albumID)/assets", body: BulkIDsRequest(ids: assetIDs))
    }

    public func removeAssetsFromAlbum(albumID: String, assetIDs: [String]) async throws -> [BulkAssetActionResult] {
        try await request("DELETE", path: "albums/\(albumID)/assets", body: BulkIDsRequest(ids: assetIDs))
    }

    public func addUsersToAlbum(albumID: String, users: [AddAlbumUserItem]) async throws -> Album {
        try await request("PUT", path: "albums/\(albumID)/users", body: AddAlbumUsersRequest(albumUsers: users))
    }

    public func updateAlbumUserRole(albumID: String, userID: String, role: AlbumUserRole) async throws {
        try await requestVoid("PUT", path: "albums/\(albumID)/user/\(userID)", body: UpdateAlbumUserRoleRequest(role: role))
    }

    public func removeUserFromAlbum(albumID: String, userID: String) async throws {
        try await requestVoid("DELETE", path: "albums/\(albumID)/user/\(userID)")
    }

    // MARK: - Non-Destructive Asset Edits

    public func fetchAssetEdits(id: String) async throws -> AssetEditsResponse {
        try await request("GET", path: "assets/\(id)/edits")
    }

    public func applyAssetEdits(id: String, edits: [AssetEditActionItem]) async throws -> AssetEditsResponse {
        try await request("PUT", path: "assets/\(id)/edits", body: AssetEditsRequest(edits: edits))
    }

    public func removeAssetEdits(id: String) async throws {
        try await requestVoid("DELETE", path: "assets/\(id)/edits")
    }

    // MARK: - Search, Explore, People, Memories, Map

    public func smartSearch(_ payload: SmartSearchRequest) async throws -> SearchResponse {
        try await request("POST", path: "search/smart", body: payload)
    }

    public func metadataSearch(_ payload: MetadataSearchRequest) async throws -> SearchResponse {
        try await request("POST", path: "search/metadata", body: payload)
    }

    public func fetchExploreData() async throws -> [SearchExploreGroup] {
        try await request("GET", path: "search/explore")
    }

    public func fetchSearchSuggestions(
        type: SearchSuggestionType,
        country: String? = nil,
        state: String? = nil,
        make: String? = nil,
        model: String? = nil
    ) async throws -> [String] {
        var items = [URLQueryItem(name: "type", value: type.rawValue)]
        if let country, !country.isEmpty { items.append(URLQueryItem(name: "country", value: country)) }
        if let state, !state.isEmpty { items.append(URLQueryItem(name: "state", value: state)) }
        if let make, !make.isEmpty { items.append(URLQueryItem(name: "make", value: make)) }
        if let model, !model.isEmpty { items.append(URLQueryItem(name: "model", value: model)) }
        let raw: [String?] = try await request("GET", path: "search/suggestions", queryItems: items)
        return raw.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func fetchAssetOCR(id: String) async throws -> [AssetOCRBox] {
        try await request("GET", path: "assets/\(id)/ocr")
    }

    /// Includes archived files, but never those of the Locked Folder, which the server adds while it is unlocked.
    public func fetchLargeAssets(size: Int = 50, minFileSize: Int64? = nil) async throws -> [Asset] {
        var items = [
            URLQueryItem(name: "size", value: "\(size)"),
        ]
        if let minFileSize {
            items.append(URLQueryItem(name: "minFileSize", value: "\(minFileSize)"))
        }
        let assets: [Asset] = try await request("POST", path: "search/large-assets", queryItems: items)
        return assets.filter { $0.effectiveVisibility != .locked }
    }

    // MARK: - Locked Folder / Elevated Session

    public func fetchAuthStatus() async throws -> AuthStatus {
        try await request("GET", path: "auth/status")
    }

    public func unlockSession(pinCode: String? = nil, password: String? = nil) async throws {
        try await requestVoid(
            "POST",
            path: "auth/session/unlock",
            body: SessionUnlockRequest(pinCode: pinCode, password: password)
        )
    }

    public func createPinCode(_ pinCode: String) async throws {
        try await requestVoid("POST", path: "auth/pin-code", body: CreatePinCodeRequest(pinCode: pinCode))
    }

    public func lockSession() async throws {
        try await requestVoid("POST", path: "auth/session/lock")
    }

    // MARK: - Stacks

    public func fetchStacks(primaryAssetID: String? = nil) async throws -> [PhotoStack] {
        let items = primaryAssetID.map { [URLQueryItem(name: "primaryAssetId", value: $0)] } ?? []
        return try await request("GET", path: "stacks", queryItems: items)
    }

    public func fetchStack(id: String) async throws -> PhotoStack {
        try await request("GET", path: "stacks/\(id)")
    }

    public func createStack(assetIDs: [String]) async throws -> PhotoStack {
        try await request("POST", path: "stacks", body: CreateStackRequest(assetIds: assetIDs))
    }

    /// The primary photo is the one the timeline shows.
    public func updateStack(id: String, primaryAssetID: String) async throws -> PhotoStack {
        try await request("PUT", path: "stacks/\(id)", body: UpdateStackRequest(primaryAssetId: primaryAssetID))
    }

    public func deleteStack(id: String) async throws {
        try await requestVoid("DELETE", path: "stacks/\(id)")
    }

    public func fetchPeople(page: Int = 1, size: Int = 100) async throws -> PeopleResponse {
        try await request(
            "GET",
            path: "people",
            queryItems: [
                URLQueryItem(name: "page", value: "\(page)"),
                URLQueryItem(name: "size", value: "\(size)"),
            ]
        )
    }

    public func fetchAllPeople() async throws -> [Person] {
        var people: [Person] = []
        for page in 1...40 {
            let response = try await fetchPeople(page: page, size: 500)
            people += response.people
            if response.hasNextPage != true || response.people.isEmpty { break }
        }
        return people
    }

    /// The server accepts only a plain date here, the phone's local one.
    public func fetchMemories(on date: Date = Date(), timeZone: TimeZone = .current) async throws -> [Memory] {
        let wallClock = date.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: date)))
        let day = String(ImmichDateParser.iso8601String(from: wallClock).prefix(10))
        return try await request("GET", path: "memories", queryItems: [URLQueryItem(name: "for", value: day)])
    }

    public func fetchMapMarkers(isFavorite: Bool? = nil) async throws -> [MapMarker] {
        var items: [URLQueryItem] = []
        if let isFavorite {
            items.append(URLQueryItem(name: "isFavorite", value: isFavorite ? "true" : "false"))
        }
        return try await request("GET", path: "map/markers", queryItems: items)
    }

    // MARK: - Shared Links

    public func fetchSharedLinks() async throws -> [SharedLink] {
        try await request("GET", path: "shared-links")
    }

    public func createSharedLink(_ payload: CreateSharedLinkRequest) async throws -> SharedLink {
        try await request("POST", path: "shared-links", body: payload)
    }

    public func deleteSharedLink(id: String) async throws {
        try await requestVoid("DELETE", path: "shared-links/\(id)")
    }

    /// `publicBaseURL` must be an address other people can reach, never the local-network one.
    public static func publicShareURL(for link: SharedLink, publicBaseURL: URL) -> URL {
        if let slug = link.slug, !slug.isEmpty {
            return publicBaseURL.appending(path: "s").appending(path: slug)
        }
        return publicBaseURL.appending(path: "share").appending(path: link.key)
    }

    // MARK: - Album Activities & Comments

    public func fetchActivities(albumID: String, assetID: String? = nil) async throws -> [AlbumActivity] {
        var items = [URLQueryItem(name: "albumId", value: albumID)]
        if let assetID {
            items.append(URLQueryItem(name: "assetId", value: assetID))
        }
        return try await request("GET", path: "activities", queryItems: items)
    }

    public func fetchActivityStatistics(albumID: String, assetID: String? = nil) async throws -> ActivityStatistics {
        var items = [URLQueryItem(name: "albumId", value: albumID)]
        if let assetID {
            items.append(URLQueryItem(name: "assetId", value: assetID))
        }
        return try await request("GET", path: "activities/statistics", queryItems: items)
    }

    public func createActivity(_ payload: CreateActivityRequest) async throws -> AlbumActivity {
        try await request("POST", path: "activities", body: payload)
    }

    public func deleteActivity(id: String) async throws {
        try await requestVoid("DELETE", path: "activities/\(id)")
    }

    // MARK: - Duplicates, Partners, Tags, People & Random

    public func fetchDuplicates() async throws -> [DuplicateGroup] {
        try await request("GET", path: "duplicates")
    }

    public func fetchPartners(direction: PartnerDirection = .sharedBy) async throws -> [Partner] {
        try await request(
            "GET",
            path: "partners",
            queryItems: [URLQueryItem(name: "direction", value: direction.rawValue)]
        )
    }

    public func updatePartner(id: String, inTimeline: Bool) async throws -> Partner {
        try await request("PUT", path: "partners/\(id)", body: UpdatePartnerRequest(inTimeline: inTimeline))
    }

    /// Creates missing tags; "Trips/Paris" also creates its parent.
    public func upsertTags(_ values: [String]) async throws -> [Tag] {
        try await request("PUT", path: "tags", body: UpsertTagsRequest(tags: values))
    }

    public func fetchTags() async throws -> [Tag] {
        try await request("GET", path: "tags")
    }

    public func tagAssets(tagID: String, assetIDs: [String]) async throws -> [BulkAssetActionResult] {
        try await request("PUT", path: "tags/\(tagID)/assets", body: BulkIDsRequest(ids: assetIDs))
    }

    public func untagAssets(tagID: String, assetIDs: [String]) async throws -> [BulkAssetActionResult] {
        try await request("DELETE", path: "tags/\(tagID)/assets", body: BulkIDsRequest(ids: assetIDs))
    }

    public func updatePerson(id: String, payload: UpdatePersonRequest) async throws -> Person {
        try await withUpdateMethod { try await request($0, path: "people/\(id)", body: payload) }
    }

    public func fetchRandomAssets(size: Int = 8) async throws -> [Asset] {
        try await request("POST", path: "search/random", body: RandomSearchRequest(size: size, type: .image))
    }

    // MARK: - Internal Request Execution

    private func request<T: Decodable>(
        _ method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        authenticated: Bool = true
    ) async throws -> T {
        var req = URLRequest(url: apiURL(path: path, queryItems: queryItems))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            credentials?.apply(to: &req)
        }
        let (data, response) = try await transport.data(for: req)
        try validateStatus(response, data: data)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ImmichError.decodingFailed("\(path): \(error.localizedDescription)")
        }
    }

    private func request<Body: Encodable, T: Decodable>(
        _ method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        authenticated: Bool = true
    ) async throws -> T {
        var req = URLRequest(url: apiURL(path: path, queryItems: queryItems))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(body)
        if authenticated {
            credentials?.apply(to: &req)
        }
        let (data, response) = try await transport.data(for: req)
        try validateStatus(response, data: data)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ImmichError.decodingFailed("\(path): \(error.localizedDescription)")
        }
    }

    private func requestVoid(
        _ method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        authenticated: Bool = true
    ) async throws {
        var req = URLRequest(url: apiURL(path: path, queryItems: queryItems))
        req.httpMethod = method
        if authenticated {
            credentials?.apply(to: &req)
        }
        let (data, response) = try await transport.data(for: req)
        try validateStatus(response, data: data)
    }

    private func requestVoid<Body: Encodable>(
        _ method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        authenticated: Bool = true
    ) async throws {
        var req = URLRequest(url: apiURL(path: path, queryItems: queryItems))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(body)
        if authenticated {
            credentials?.apply(to: &req)
        }
        let (data, response) = try await transport.data(for: req)
        try validateStatus(response, data: data)
    }

    private func validateStatus(_ response: HTTPURLResponse, data: Data) throws {
        switch response.statusCode {
        case 200..<300:
            return
        case 401:
            let message = (try? decoder.decode(ServerErrorEnvelope.self, from: data))?.message
            if let message, credentials == nil || message.localizedCaseInsensitiveContains("elevated") {
                throw ImmichError.rejected(message)
            }
            throw ImmichError.unauthorized
        case 403:
            throw ImmichError.forbidden
        case 404:
            throw ImmichError.notFound
        default:
            let msg = (try? decoder.decode(ServerErrorEnvelope.self, from: data))?.message
            throw ImmichError.serverError(statusCode: response.statusCode, message: msg)
        }
    }
}
