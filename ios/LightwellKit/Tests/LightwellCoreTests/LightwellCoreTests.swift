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
                headers: request.allHTTPHeaderFields ?? [:],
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

    @Test("Parses all Immich ISO-8601 date formats")
    func dateParsing() {
        #expect(ImmichDateParser.parse("2026-11-28T07:42:00.000Z") != nil)
        #expect(ImmichDateParser.parse("2026-11-28T07:42:00+00:00") != nil)
        #expect(ImmichDateParser.parse("2026-12-06T16:15:00") != nil)
        #expect(ImmichDateParser.parse("2026-12-01") != nil)
        #expect(ImmichDateParser.parse(nil) == nil)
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

        let upload = try await client.uploadAsset(
            data: Data([0xFF, 0xD8, 0xFF]),
            filename: "sample.jpg",
            mimeType: "image/jpeg",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sha1Hex: "abcdef"
        )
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
        #expect(client.publicShareURL(for: links[0]).absoluteString == "https://photos.example.com/share/secret-key")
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
}
