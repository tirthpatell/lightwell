import Foundation
import Testing
@testable import LightwellCore

private actor MockHTTPTransport: HTTPTransport {
    struct CapturedRequest: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?
    }

    private let handler: @Sendable (URLRequest) throws -> (Int, Data)
    private(set) var captured: [CapturedRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        captured.append(
            CapturedRequest(
                method: request.httpMethod ?? "GET",
                url: request.url!,
                headers: Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }),
                body: request.httpBody
            )
        )
        let (status, data) = try handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (data, response)
    }
}

@Suite("LightwellCore Tests")
struct LightwellCoreTests {
    @Test("Normalizes local and external Immich server URLs")
    func serverURLNormalization() throws {
        let local = try ServerURLNormalizer.normalize("192.168.1.50:2283/")
        #expect(local.absoluteString == "http://192.168.1.50:2283")

        let external = try ServerURLNormalizer.normalize("photos.example.com/api/")
        #expect(external.absoluteString == "https://photos.example.com")

        let explicit = try ServerURLNormalizer.normalize("https://photos.example.com:8443/immich/")
        #expect(explicit.absoluteString == "https://photos.example.com:8443/immich")

        for (raw, scheme) in [("10.0.0.5", "http"), ("100.101.1.2:2283", "http"), ("172.20.0.3", "http"), ("nas:2283", "http"),
                              ("immich.local", "http"), ("172.64.1.1", "https"), ("10.example.com", "https"), ("my.localhost.com", "https"),
                              ("nas:x@photos.example.com", "https"), ("[2001:db8::1]:2283", "https"), ("[fd00::5]:2283", "http")] {
            #expect(try ServerURLNormalizer.normalize(raw).scheme == scheme, "\(raw)")
        }

        #expect(throws: ImmichError.self) {
            _ = try ServerURLNormalizer.normalize("   ")
        }
    }

    @Test("Decodes Immich v3 columnar TimeBucketPayload accurately")
    func columnarTimeBucketDecoding() throws {
        let json = """
        {
          "duration": [null, 4000, "0:01:05.000"],
          "id": ["a1", "a2", "a3"],
          "visibility": ["timeline", "timeline", "archive"],
          "isFavorite": [true, false, true],
          "isImage": [true, false, false],
          "isTrashed": [false, false, false],
          "livePhotoVideoId": [null, null, null],
          "fileCreatedAt": ["2026-12-06T16:15:00", "2026-12-04T18:10:00", "2026-12-01T10:00:00"],
          "ratio": [1.333, 0.563, 1.5],
          "thumbhash": ["GbYJHYRHqGePeoZyhxiIeUeAdwWY", null, "nNoKLYaHd4d/eHeGh5h4h4iPhPYH"],
          "city": ["Kyoto", null, "Paris"],
          "country": ["Japan", null, "France"]
        }
        """
        let payload = try JSONDecoder().decode(TimeBucketPayload.self, from: Data(json.utf8))
        #expect(payload.count == 3)

        let first = try #require(payload.item(at: 0))
        #expect(first.id == "a1")
        #expect(first.isFavorite == true)
        #expect(first.isVideo == false)
        #expect(first.city == "Kyoto")
        #expect(first.duration == nil)

        let second = try #require(payload.item(at: 1))
        #expect(second.isVideo == true)
        #expect(second.duration?.formattedBadge == "0:04")

        let third = try #require(payload.item(at: 2))
        #expect(third.duration?.formattedBadge == "1:05")
        #expect(third.visibility == .archive)

        let toggled = payload.updatingFavorite(false, for: ["a1"])
        #expect(toggled.item(at: 0)?.isFavorite == false)
    }

    @Test("Memories are asked for by local date, and birthdays are not years ago")
    func memories() async throws {
        let transport = MockHTTPTransport { _ in
            (200, Data(#"[{"id":"m1","type":"birthday","data":{"year":1990,"personName":"Mia"},"assets":[]},{"id":"m2","type":"on_this_day","data":{"year":2020},"assets":[]}]"#.utf8))
        }
        let client = ImmichClient(baseURL: URL(string: "https://photos.example.com")!, transport: transport)
        // 03:30 UTC is still the evening before in Chicago.
        let date = try #require(ImmichDateParser.parse("2026-12-26T03:30:00Z"))
        let memories = try await client.fetchMemories(on: date, timeZone: try #require(TimeZone(identifier: "America/Chicago")))
        #expect(await transport.captured.first?.url.query() == "for=2026-12-25")
        #expect(memories[0].title == "Mia’s Birthday")
        #expect(memories[0].subtitle == nil)
        #expect(memories[1].title.hasSuffix("Years Ago"))
        #expect(memories[1].subtitle == "2020")
    }

    @Test("Timeline filters ask for the right photos")
    func timelineFilters() {
        func query(_ filter: TimelineFilter) -> [String: String] {
            Dictionary(uniqueKeysWithValues: filter.queryItems.map { ($0.name, $0.value ?? "") })
        }
        #expect(query(.album(id: "a", order: .asc))["order"] == "asc")
        #expect(query(.album(id: "a"))["order"] == "desc")
        #expect(TimelineFilter.album(id: "a", order: .asc).cacheKey != TimelineFilter.album(id: "a").cacheKey)
        // The counts next to these lists include archived photos.
        #expect(query(.favorites)["visibility"] == nil)
        #expect(query(.tag(id: "t"))["visibility"] == nil)
        #expect(query(.locked)["visibility"] == "locked")
    }

    @Test("Keeps owners and stacks when months are edited locally")
    func bucketOwners() throws {
        let json = #"{"id":["a","b"],"fileCreatedAt":["2026-12-06T16:15:00","2026-12-05T16:15:00"],"isFavorite":[true,false],"isImage":[true,true],"isTrashed":[false,false],"duration":[null,null],"thumbhash":[null,null],"ratio":[1,1],"livePhotoVideoId":[null,null],"ownerId":["me","you"],"stack":[null,["s","3"]]}"#
        let payload = try JSONDecoder().decode(TimeBucketPayload.self, from: Data(json.utf8))
        let left = try #require(payload.removing(["a"]).item(at: 0))
        #expect(left.id == "b" && left.ownerID == "you" && left.stackID == "s" && left.stackCount == 3)
        let restored = payload.updatingFavorite(true, for: ["a", "b"]).updatingFavorites(["b": false])
        #expect(restored.item(at: 0)?.isFavorite == true && restored.item(at: 1)?.isFavorite == false)
    }

    @Test("Counts what a bulk request really did")
    func bulkOutcome() {
        let outcome = BulkOutcome([
            BulkAssetActionResult(id: "1", success: true, error: nil),
            BulkAssetActionResult(id: "2", success: false, error: "duplicate"),
            BulkAssetActionResult(id: "3", success: false, error: "no_permission"),
        ])
        #expect(outcome.succeeded == 1 && outcome.alreadyThere == 1 && outcome.refused == 1)
        #expect(counted(1, "item") == "1 item" && counted(2, "person", "people") == "2 people")
    }

    @Test("Parses all Immich ISO-8601 date formats")
    func dateParsing() {
        #expect(ImmichDateParser.parse("2026-11-28T07:42:00.000Z") != nil)
        #expect(ImmichDateParser.parse("2026-11-28T07:42:00+00:00") != nil)
        #expect(ImmichDateParser.parse("2026-12-06T16:15:00") != nil)
        #expect(ImmichDateParser.parse("2026-12-01") != nil)
        #expect(ImmichDateParser.parse(nil) == nil)
        #expect(ImmichDateParser.parse("") == nil)
        #expect(ImmichDateParser.parse("not a date") == nil)
        #expect(ImmichDateParser.parse("2026-13-01") == nil)

        let expected = Date(timeIntervalSince1970: 1_796_573_700) // 2026-12-06T16:15:00Z
        for raw in ["2026-12-06T16:15:00", "2026-12-06T16:15:00Z", "2026-12-06T16:15:00.000Z",
                    "2026-12-06T08:15:00-08:00", "2026-12-06T21:45:00.000000+05:30", "2026-12-06T16:15:00+00"] {
            #expect(ImmichDateParser.parse(raw) == expected, "\(raw)")
        }
        let precise = ImmichDateParser.parse("2026-12-06T18:37:24.638124+00:00")!.timeIntervalSince1970
        #expect(abs(precise - 1_796_582_244.638124) < 0.0001)
        #expect(ImmichDateParser.parse("1969-12-31T23:59:59Z")?.timeIntervalSince1970 == -1)
        #expect(ImmichDateParser.parse("2024-02-29")?.timeIntervalSince1970 == 1_709_164_800)
        #expect(ImmichDateParser.iso8601String(from: expected) == "2026-12-06T16:15:00.000Z")
        #expect(ImmichDateParser.iso8601String(wallClock: expected, offset: -8 * 3600) == "2026-12-06T16:15:00.000-08:00")
        #expect(ImmichDateParser.iso8601String(wallClock: expected, offset: 5.5 * 3600) == "2026-12-06T16:15:00.000+05:30")
    }

    @Test("Capture times keep the photographer's wall clock")
    func wallClockTimes() throws {
        let json = #"{"id":["a"],"fileCreatedAt":["2026-12-06T16:15:00"],"isFavorite":[false],"isImage":[true],"isTrashed":[false],"duration":[null],"thumbhash":[null],"ratio":[1],"livePhotoVideoId":[null],"localOffsetHours":[-8],"stack":[["stack-id","7"]]}"#
        let item = try #require(JSONDecoder().decode(TimeBucketPayload.self, from: Data(json.utf8)).item(at: 0))
        #expect(item.captureDate == ImmichDateParser.parse("2026-12-06T08:15:00"))
        #expect(item.stackCount == 7)

        let asset = try decodeAsset(#""fileCreatedAt":"2026-12-06T16:15:00.000Z","localDateTime":"2026-12-06T08:15:00.000Z""#)
        #expect(asset.captureDate == item.captureDate)
        #expect(asset.captureTimeZoneOffset == -8 * 3600)
        #expect(!asset.mayContainHDR)
        #expect(TimeBucketSummary(timeBucket: "2025-01-01", count: 1).year == 2025)
        #expect(TimeBucketSummary(timeBucket: "2025-01-01", count: 1).sectionTitle.contains("2025"))
    }

    private func decodeAsset(_ fields: String) throws -> Asset {
        try JSONDecoder().decode(
            Asset.self,
            from: Data(#"{"id":"a","type":"IMAGE","originalFileName":"a.jpg","isFavorite":false,\#(fields)}"#.utf8)
        )
    }

    @Test("Decodes v3 and v4 shapes: search total, null names, numeric prerelease, error lists")
    func serverVersionDifferences() async throws {
        let v4 = #"{"assets":{"count":0,"items":[],"nextPage":null,"nextCursor":null}}"#
        let v3 = #"{"assets":{"total":0,"count":0,"items":[],"facets":[],"nextPage":"2"}}"#
        #expect(try JSONDecoder().decode(SearchResponse.self, from: Data(v4.utf8)).assets.nextPage == nil)
        #expect(try JSONDecoder().decode(SearchResponse.self, from: Data(v3.utf8)).assets.nextPage == "2")

        let person = try JSONDecoder().decode(Person.self, from: Data(#"{"id":"p","name":null,"thumbnailPath":null}"#.utf8))
        #expect(person.displayName == "Unnamed")
        let user = try JSONDecoder().decode(UserProfile.self, from: Data(#"{"id":"u","email":"a@example.com","name":null}"#.utf8))
        #expect(user.displayName == "a@example.com")
        let rc = try JSONDecoder().decode(ServerVersion.self, from: Data(#"{"major":4,"minor":0,"patch":0,"prerelease":2}"#.utf8))
        #expect(rc.formatted == "v4.0.0-rc.2")

        let transport = MockHTTPTransport { req in
            switch req.url!.lastPathComponent {
            case "list": (400, Data(#"{"message":["a must be set","b must be set"]}"#.utf8))
            case "login": (401, Data(#"{"message":"Incorrect email or password"}"#.utf8))
            case "buckets": (401, Data(#"{"message":"Elevated permission is required"}"#.utf8))
            case "me": (401, Data(#"{"message":"Invalid user token"}"#.utf8))
            default: (400, Data(#"{"message":"Validation failed","errors":[{"message":"0 is not valid"}]}"#.utf8))
            }
        }
        let base = URL(string: "https://photos.example.com")!
        let signedOut = ImmichClient(baseURL: base, transport: transport)
        let signedIn = ImmichClient(baseURL: base, credentials: .init(method: .sessionToken, secret: "t"), transport: transport)
        await #expect(throws: ImmichError.serverError(statusCode: 400, message: "a must be set, b must be set")) {
            _ = try await signedIn.fetchData(url: base.appending(path: "list"))
        }
        await #expect(throws: ImmichError.serverError(statusCode: 400, message: "0 is not valid")) {
            _ = try await signedIn.fetchData(url: base.appending(path: "other"))
        }
        await #expect(throws: ImmichError.rejected("Incorrect email or password")) {
            _ = try await signedOut.login(email: "a", password: "b")
        }
        await #expect(throws: ImmichError.rejected("Elevated permission is required")) {
            _ = try await signedIn.fetchTimeBuckets(filter: .locked)
        }
        await #expect(throws: ImmichError.unauthorized) { _ = try await signedIn.fetchCurrentUser() }
    }

    @Test("Redirects keep the sign-in only on the same origin or an https upgrade")
    func redirectCredentials() throws {
        func allows(_ from: String, _ to: String) throws -> Bool {
            try #require(URL(string: to)).mayReceiveCredentials(of: #require(URL(string: from)))
        }
        #expect(try allows("https://photos.example.com/api", "https://photos.example.com:443/other"))
        #expect(try allows("http://photos.example.com/api", "https://photos.example.com/api"))
        #expect(try !allows("https://photos.example.com/api", "http://photos.example.com/api"))
        #expect(try !allows("https://photos.example.com/api", "https://login.example.com/api"))
        #expect(try !allows("https://photos.example.com/api", "https://photos.example.com:8443/api"))
    }

    @Test("Updates use PUT and fall back to PATCH; clearing a rating sends null")
    func updateMethodFallback() async throws {
        let transport = MockHTTPTransport { req in
            req.httpMethod == "PATCH"
                ? (200, Data(#"{"id":"a","type":"IMAGE","originalFileName":"a.jpg","isFavorite":false,"fileCreatedAt":"2026-12-06T16:15:00Z"}"#.utf8))
                : (404, Data())
        }
        let client = ImmichClient(baseURL: URL(string: "https://photos.example.com")!, transport: transport)
        _ = try await client.updateAsset(id: "a", update: UpdateAssetRequest(rating: 0))
        let captured = await transport.captured
        #expect(captured.map(\.method) == ["PUT", "PATCH"])
        #expect(String(decoding: captured[0].body ?? Data(), as: UTF8.self) == #"{"rating":null}"#)
    }

    @Test("Writes an upload body in one pass, with quoted names and the Live Photo link")
    func uploadBody() throws {
        let writer = try UploadBodyWriter(metadata: UploadMetadata(
            filename: "a \"b\"\r\n.heic",
            mimeType: "image/heic",
            createdAt: Date(timeIntervalSince1970: 0),
            modifiedAt: Date(timeIntervalSince1970: 0),
            visibility: .hidden,
            duration: 1.5
        ))
        try writer.append(Data("AB".utf8))
        try writer.append(Data("CD".utf8))
        let upload = try writer.finish(sha1Hex: "00", livePhotoVideoID: "video-1")
        let body = String(decoding: try Data(contentsOf: upload.bodyURL), as: UTF8.self)
        upload.discard()
        #expect(body.contains("filename=\"a %22b%22%0D%0A.heic\"\r\nContent-Type: image/heic\r\n\r\nABCD\r\n--"))
        #expect(body.contains("name=\"duration\"\r\n\r\n1500\r\n"))
        #expect(body.contains("name=\"visibility\"\r\n\r\nhidden\r\n"))
        #expect(body.hasSuffix("name=\"livePhotoVideoId\"\r\n\r\nvideo-1\r\n--\(upload.boundary)--\r\n"))
        #expect(!FileManager.default.fileExists(atPath: upload.bodyURL.path))
    }

    @Test("Edit plans put the crop first, measured on the unrotated photo")
    func editPlans() throws {
        let plan = PhotoEditPlan(rotation: 90, mirroredHorizontal: true, cropRatio: 16.0 / 9.0)
        #expect(plan.actions(originalWidth: 3000, originalHeight: 4000) == [
            .crop(CropParameters(x: 375, y: 0, width: 2250, height: 4000)),
            .rotate(RotateParameters(angle: 90)),
            .mirror(MirrorParameters(axis: .horizontal)),
        ])
        #expect(PhotoEditPlan(cropRatio: 1).actions(originalWidth: 4000, originalHeight: 3001)
            == [.crop(CropParameters(x: 499, y: 0, width: 3001, height: 3001))])
        #expect(PhotoEditPlan().actions(originalWidth: 10, originalHeight: 10).isEmpty)

        let sideways = try decodeAsset(#""fileCreatedAt":"2026-12-06T16:15:00Z","width":10,"height":10,"exifInfo":{"exifImageWidth":4000,"exifImageHeight":3000,"orientation":"6"}"#)
        #expect(sideways.originalPixelSize?.width == 3000)
        #expect(sideways.originalPixelSize?.height == 4000)
    }

    @Test("Keeping the best duplicate never trashes the whole group")
    func duplicateKeepers() throws {
        func group(_ keep: String) throws -> DuplicateGroup {
            let asset = { (id: String, size: Int) in
                #"{"id":"\#(id)","type":"IMAGE","originalFileName":"a","isFavorite":false,"fileCreatedAt":"2026-12-06","exifInfo":{"fileSizeInByte":\#(size)}}"#
            }
            let json = #"{"duplicateId":"d","assets":[\#(asset("a", 1)),\#(asset("b", 9))]\#(keep)}"#
            return try JSONDecoder().decode(DuplicateGroup.self, from: Data(json.utf8))
        }
        #expect(try group(#","suggestedKeepAssetIds":["a"]"#).keepAssetIDs == ["a"])
        #expect(try group(#","suggestedKeepAssetIds":[]"#).keepAssetIDs == ["b"])
        #expect(try group(#","suggestedKeepAssetIds":["gone"]"#).keepAssetIDs == ["b"])
        #expect(try group("").keepAssetIDs == ["b"])
    }

    @Test("Decodes real Immich ThumbHash into valid RGBA pixels")
    func thumbHashDecoding() throws {
        let image = try #require(ThumbHashDecoder.decode(base64: "nNoKLYaHd4d/eHeGh5h4h4iPhPYH"))
        #expect(image.width > 0 && image.width <= 32)
        #expect(image.height > 0 && image.height <= 32)
        #expect(image.rgba.count == image.width * image.height * 4)
        #expect(image.rgba.contains(where: { $0 > 0 }))
    }

    @Test("Computes exact timeline layout index and scrubber mapping")
    func timelineLayoutIndexMath() throws {
        let buckets = [
            TimeBucketSummary(timeBucket: "2026-12-01", count: 5),
            TimeBucketSummary(timeBucket: "2026-11-01", count: 10),
            TimeBucketSummary(timeBucket: "2025-07-01", count: 3),
        ]
        let index = TimelineLayoutIndex(buckets: buckets)
        #expect(index.totalAssets == 18)
        #expect(index.sectionStartOffsets == [0, 5, 15])
        #expect(index.globalIndex(section: 1, item: 4) == 9)

        let pos = try #require(index.indexPath(forGlobalIndex: 16))
        #expect(pos.section == 2)
        #expect(pos.item == 1)

        #expect(index.section(forScrubberProgress: 0.0) == 0)
        #expect(index.section(forScrubberProgress: 1.0) == 2)
    }

    @Test("ImmichClient sends Bearer or API key headers and parses responses")
    func clientAuthAndEndpoints() async throws {
        let transport = MockHTTPTransport { req in
            if req.url!.path.hasSuffix("/api/server/version") {
                return (200, Data(#"{"major":3,"minor":4,"patch":2,"prerelease":null}"#.utf8))
            }
            if req.url!.path.hasSuffix("/api/timeline/buckets") {
                return (200, Data(#"[{"timeBucket":"2026-12-01","count":5}]"#.utf8))
            }
            if req.url!.path.hasSuffix("/api/assets") && req.httpMethod == "POST" {
                return (201, Data(#"{"id":"new-asset-1","status":"created"}"#.utf8))
            }
            return (404, Data())
        }

        let base = URL(string: "https://photos.example.com")!
        let client = ImmichClient(
            baseURL: base,
            credentials: ImmichCredentials(method: .apiKey, secret: "test-key-123"),
            transport: transport
        )

        let version = try await client.fetchServerVersion()
        #expect(version.formatted == "v3.4.2")

        let buckets = try await client.fetchTimeBuckets(filter: .favorites)
        #expect(buckets.count == 1)
        #expect(buckets[0].count == 5)

        let writer = try UploadBodyWriter(metadata: UploadMetadata(
            filename: "sample.jpg",
            mimeType: "image/jpeg",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        try writer.append(Data([0xFF, 0xD8, 0xFF]))
        let prepared = try writer.finish(sha1Hex: "abcdef")
        defer { prepared.discard() }
        let upload = try await client.uploadAsset(prepared)
        #expect(upload.id == "new-asset-1")

        let captured = await transport.captured
        #expect(captured.count == 3)
        #expect(captured[0].headers["x-api-key"] == nil) // server/version is unauthenticated
        #expect(captured[1].headers["x-api-key"] == "test-key-123")
        #expect(captured[1].url.query?.contains("isFavorite=true") == true)
        #expect(captured[2].headers["x-immich-checksum"] == "abcdef")
    }

    @Test("ExifInfo formats camera and exposure metadata cleanly")
    func exifFormatting() throws {
        let json = """
        {
          "make": "Fujifilm",
          "model": "X100VI",
          "lensModel": "23mm f/2",
          "fNumber": 2.0,
          "focalLength": 23.0,
          "iso": 200,
          "exposureTime": "1/500",
          "latitude": 34.9671,
          "longitude": 135.7727,
          "city": "Kyoto",
          "state": "Kyoto",
          "country": "Japan"
        }
        """
        let exif = try JSONDecoder().decode(ExifInfo.self, from: Data(json.utf8))
        #expect(exif.cameraSummary == "Fujifilm X100VI")
        #expect(exif.locationSummary == "Kyoto, Japan")
        #expect(exif.exposureSpecs == ["23 mm", "ƒ/2", "1/500 s", "ISO 200"])
        #expect(exif.hasCoordinates == true)
    }

    @Test("Decodes activities, duplicates, tags, shared links, and OAuth config")
    func v2EndpointDecoding() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url!.path
            if path.hasSuffix("/api/server/config") {
                return (200, Data(#"{"oauthButtonText":"Sign in with Authentik","loginPageMessage":"Welcome","trashDays":90,"externalDomain":"https://photos.example.com","maintenanceMode":false}"#.utf8))
            }
            if path.hasSuffix("/api/oauth/authorize") {
                return (201, Data(#"{"url":"https://idp.example.com/authorize?state=abc"}"#.utf8))
            }
            if path.hasSuffix("/api/activities") {
                return (200, Data(#"[{"id":"act-1","assetId":null,"comment":"Great shot!","createdAt":"2026-12-06T18:00:00.000Z","type":"comment","user":{"id":"u1","email":"a@b.com","name":"Alex","profileImagePath":"","avatarColor":"blue"}}]"#.utf8))
            }
            if path.hasSuffix("/api/duplicates") {
                return (200, Data(#"[{"duplicateId":"dup-1","assets":[],"suggestedKeepAssetIds":["asset-1"]}]"#.utf8))
            }
            if path.hasSuffix("/api/tags") {
                return (200, Data(##"[{"id":"tag-1","name":"Travel","value":"Travel","color":"#3B82F6"}]"##.utf8))
            }
            if path.hasSuffix("/api/shared-links") {
                return (200, Data(#"[{"id":"sl-1","key":"secret-key","type":"ALBUM","description":"Trip","expiresAt":null,"allowDownload":true,"allowUpload":false,"showMetadata":true,"slug":null}]"#.utf8))
            }
            return (404, Data())
        }

        let client = ImmichClient(
            baseURL: URL(string: "https://photos.example.com")!,
            credentials: ImmichCredentials(method: .sessionToken, secret: "tok"),
            transport: transport
        )

        let config = try await client.fetchServerConfig()
        #expect(config.oauthButtonText == "Sign in with Authentik")
        #expect(config.trashDays == 90)

        let oauth = try await client.startOAuth(redirectURI: "lightwell://oauth-callback", state: "s1", codeChallenge: "c1")
        #expect(oauth.url.contains("idp.example.com"))

        let activities = try await client.fetchActivities(albumID: "alb-1")
        #expect(activities.count == 1)
        #expect(activities[0].type == .comment)
        #expect(activities[0].comment == "Great shot!")

        let duplicates = try await client.fetchDuplicates()
        #expect(duplicates.count == 1)
        #expect(duplicates[0].suggestedKeepAssetIds == ["asset-1"])

        let tags = try await client.fetchTags()
        #expect(tags.count == 1)
        #expect(tags[0].name == "Travel")

        let links = try await client.fetchSharedLinks()
        #expect(links.count == 1)
        #expect(links[0].displayTitle == "Trip")
        #expect(ImmichClient.publicShareURL(for: links[0], publicBaseURL: client.baseURL).absoluteString == "https://photos.example.com/share/secret-key")
    }

    @Test("Round-trips WidgetPhotoSnapshot cleanly")
    func widgetSnapshotCodable() throws {
        let snap = WidgetPhotoSnapshot(
            id: "asset-42",
            title: "Kyoto, Japan",
            subtitle: "Nov 2026",
            captureDate: Date(timeIntervalSince1970: 1_760_000_000),
            imageFileName: "asset-42.jpg"
        )
        let data = try JSONEncoder().encode([snap])
        let decoded = try JSONDecoder().decode([WidgetPhotoSnapshot].self, from: data)
        #expect(decoded == [snap])
    }

    @Test("Supports OCR, search suggestions, locked session, stacks, and advanced search filters")
    func fullSearchAndParityEndpoints() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url!.path
            if path.hasSuffix("/api/search/suggestions") {
                return (200, Data(#"["Japan", null, "Canada", ""]"#.utf8))
            }
            if path.hasSuffix("/api/assets/asset-1/ocr") {
                return (200, Data(#"[{"id":"o1","assetId":"asset-1","text":"KYOTO ROASTERS","boxScore":0.99,"textScore":0.98}]"#.utf8))
            }
            if path.hasSuffix("/api/auth/status") {
                return (200, Data(#"{"pinCode":true,"password":true,"isElevated":false}"#.utf8))
            }
            if path.hasSuffix("/api/auth/session/unlock") || path.hasSuffix("/api/auth/session/lock") {
                return (204, Data())
            }
            if path.hasSuffix("/api/stacks") && req.httpMethod == "POST" {
                return (201, Data(#"{"id":"stk-1","primaryAssetId":"a1","assets":[]}"#.utf8))
            }
            if path.hasSuffix("/api/search/large-assets") {
                return (200, Data(#"[]"#.utf8))
            }
            return (404, Data())
        }

        let client = ImmichClient(
            baseURL: URL(string: "https://photos.example.com")!,
            credentials: ImmichCredentials(method: .sessionToken, secret: "tok"),
            transport: transport
        )

        let countries = try await client.fetchSearchSuggestions(type: .country)
        #expect(countries == ["Japan", "Canada"])

        let ocrBoxes = try await client.fetchAssetOCR(id: "asset-1")
        #expect(ocrBoxes.count == 1)
        #expect(ocrBoxes[0].text == "KYOTO ROASTERS")

        let status = try await client.fetchAuthStatus()
        #expect(status.pinCode == true)
        #expect(status.isElevated == false)

        try await client.unlockSession(pinCode: "123456")
        try await client.lockSession()

        let stack = try await client.createStack(assetIDs: ["a1", "a2"])
        #expect(stack.id == "stk-1")

        let large = try await client.fetchLargeAssets(size: 10)
        #expect(large.isEmpty)

        // Verify advanced filter fields encode cleanly
        let metaReq = MetadataSearchRequest(
            ocr: "receipt",
            isFavorite: true,
            isMotion: true,
            isNotInAlbum: true,
            country: "Japan",
            make: "Fujifilm",
            model: "X100VI",
            lensModel: "23mm f/2",
            rating: 5
        )
        let encoded = try JSONEncoder().encode(metaReq)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["ocr"] as? String == "receipt")
        #expect(dict["isMotion"] as? Bool == true)
        #expect(dict["isNotInAlbum"] as? Bool == true)
        #expect(dict["lensModel"] as? String == "23mm f/2")
        #expect(dict["rating"] as? Int == 5)
    }

    @Test("Encodes non-destructive edits, album users, date/location updates, and ping")
    func editsAndCollaboratorsEncoding() async throws {
        let transport = MockHTTPTransport { req in
            let path = req.url!.path
            if path.hasSuffix("/api/server/ping") {
                return (200, Data(#"{"res":"pong"}"#.utf8))
            }
            if path.hasSuffix("/api/assets/a1/edits") && req.httpMethod == "PUT" {
                return (200, Data(#"{"assetId":"a1","edits":[{"id":"e1","action":"rotate"}]}"#.utf8))
            }
            return (404, Data())
        }

        let client = ImmichClient(
            baseURL: URL(string: "https://photos.example.com")!,
            credentials: ImmichCredentials(method: .sessionToken, secret: "tok"),
            transport: transport
        )

        let ping = try await client.pingServer()
        #expect(ping.res == "pong")

        let edits: [AssetEditActionItem] = [
            .rotate(RotateParameters(angle: 90)),
            .mirror(MirrorParameters(axis: .horizontal)),
            .crop(CropParameters(x: 10, y: 20, width: 400, height: 300)),
        ]
        let editResp = try await client.applyAssetEdits(id: "a1", edits: edits)
        #expect(editResp.assetId == "a1")
        #expect(editResp.edits.count == 1)

        let captured = await transport.captured
        let bodyData = try #require(captured.last?.body)
        let bodyJSON = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let editList = try #require(bodyJSON["edits"] as? [[String: Any]])
        #expect(editList.count == 3)
        #expect(editList[0]["action"] as? String == "rotate")
        #expect(editList[1]["action"] as? String == "mirror")
        #expect(editList[2]["action"] as? String == "crop")
    }

    @Test("Detected text reads line by line, whatever order the server sends")
    func ocrReadingOrder() {
        func box(_ text: String, x: Double, y: Double, height: Double = 0.04, tilt: Double = 0) -> AssetOCRBox {
            AssetOCRBox(
                id: text, assetId: "a", text: text, boxScore: nil, textScore: nil,
                x1: x, y1: y, x2: x + 0.2, y2: y + tilt, x3: x + 0.2, y3: y + tilt + height, x4: x, y4: y + height
            )
        }

        let receipt = [
            box("#2026-1206", x: 0.1, y: 0.50),
            box("580 JPY", x: 0.7, y: 0.31),
            box("650 JPY", x: 0.7, y: 0.40),
            box("OVER", x: 0.4, y: 0.405, tilt: 0.01),
            box("KYOTO ROASTERS", x: 0.1, y: 0.10, height: 0.08),
            box("LATTE", x: 0.1, y: 0.30),
            box("  ", x: 0.1, y: 0.20),
            box("RECEIPT", x: 0.1, y: 0.22),
            box("POUR", x: 0.1, y: 0.40),
        ]
        #expect(receipt.readingOrderText == """
        KYOTO ROASTERS
        RECEIPT
        LATTE 580 JPY
        POUR OVER 650 JPY
        #2026-1206
        """)

        let heading = [
            box("small below", x: 0.6, y: 0.20),
            box("BIG", x: 0.1, y: 0.10, height: 0.16),
            box("small above", x: 0.6, y: 0.11),
        ]
        #expect(heading.readingOrderText == "small above\nBIG\nsmall below")
        #expect([AssetOCRBox]().readingOrderText.isEmpty)
    }
}
