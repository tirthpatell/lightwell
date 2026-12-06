#if canImport(Photos)
import CryptoKit
import Foundation
import LightwellCore
import Network
import Observation
import Photos
import UniformTypeIdentifiers

public struct BackupConfiguration: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var selectedAlbumIdentifiers: [String]
    public var wifiOnly: Bool
    public var includeVideos: Bool
    public var backgroundSyncEnabled: Bool

    public init(
        isEnabled: Bool = false,
        selectedAlbumIdentifiers: [String] = [],
        wifiOnly: Bool = true,
        includeVideos: Bool = true,
        backgroundSyncEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.selectedAlbumIdentifiers = selectedAlbumIdentifiers
        self.wifiOnly = wifiOnly
        self.includeVideos = includeVideos
        self.backgroundSyncEnabled = backgroundSyncEnabled
    }
}

public struct LocalPhotoAlbum: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let assetCount: Int
    public let isSmartAlbum: Bool
}

public struct BackupScanSummary: Sendable, Equatable {
    public let totalOnDevice: Int
    public let alreadyBackedUp: Int
    public let pendingUpload: Int
    public let scannedAt: Date

    public init(totalOnDevice: Int = 0, alreadyBackedUp: Int = 0, pendingUpload: Int = 0, scannedAt: Date = Date()) {
        self.totalOnDevice = totalOnDevice
        self.alreadyBackedUp = alreadyBackedUp
        self.pendingUpload = pendingUpload
        self.scannedAt = scannedAt
    }
}

/// PhotoKit-powered automatic camera-roll backup engine with SHA-1 deduplication,
/// per-account album selection, Wi-Fi-only guard, and live progress reporting.
@MainActor
@Observable
public final class PhotoLibraryBackupService {
    public static let backgroundTaskIdentifier = "app.lightwell.ios.backup"

    public var authorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    public var configuration = BackupConfiguration()
    public private(set) var availableAlbums: [LocalPhotoAlbum] = []
    public private(set) var summary = BackupScanSummary()

    public private(set) var isScanning = false
    public private(set) var isBackingUp = false
    public private(set) var currentFileName: String?
    public private(set) var processedCount = 0
    public private(set) var totalQueuedCount = 0
    public private(set) var uploadedCount = 0
    public private(set) var skippedCount = 0
    public private(set) var failedCount = 0
    public private(set) var statusMessage: String?

    private var activeAccountID: UUID?
    private var backupTask: Task<Int, Never>?
    private var isOnWiFi: Bool = true
    private let pathMonitor = NWPathMonitor()

    public init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                self?.isOnWiFi = wifi
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.lightwell.backup.network"))
    }

    deinit {
        pathMonitor.cancel()
    }

    public var progress: Double {
        guard totalQueuedCount > 0 else { return 0 }
        return min(max(Double(processedCount) / Double(totalQueuedCount), 0), 1)
    }

    public func bind(accountID: UUID?) {
        activeAccountID = accountID
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if let accountID,
           let data = UserDefaults.standard.data(forKey: configKey(for: accountID)),
           let decoded = try? JSONDecoder().decode(BackupConfiguration.self, from: data)
        {
            configuration = decoded
        } else {
            configuration = BackupConfiguration()
        }
        if authorizationStatus == .authorized || authorizationStatus == .limited {
            reloadLocalAlbums()
        }
    }

    public func saveConfiguration() {
        guard let accountID = activeAccountID,
              let data = try? JSONEncoder().encode(configuration)
        else { return }
        UserDefaults.standard.set(data, forKey: configKey(for: accountID))
    }

    public func requestLibraryAccess() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = status
        if status == .authorized || status == .limited {
            reloadLocalAlbums()
        }
    }

    public func reloadLocalAlbums() {
        var result: [LocalPhotoAlbum] = []
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let recents = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil)
        recents.enumerateObjects { collection, _, _ in
            let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            result.append(
                LocalPhotoAlbum(
                    id: collection.localIdentifier,
                    title: collection.localizedTitle ?? "Recents",
                    assetCount: assets.count,
                    isSmartAlbum: true
                )
            )
        }

        let favorites = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
        favorites.enumerateObjects { collection, _, _ in
            let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            if assets.count > 0 {
                result.append(
                    LocalPhotoAlbum(
                        id: collection.localIdentifier,
                        title: collection.localizedTitle ?? "Favorites",
                        assetCount: assets.count,
                        isSmartAlbum: true
                    )
                )
            }
        }

        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            if assets.count > 0 {
                result.append(
                    LocalPhotoAlbum(
                        id: collection.localIdentifier,
                        title: collection.localizedTitle ?? "Album",
                        assetCount: assets.count,
                        isSmartAlbum: false
                    )
                )
            }
        }

        availableAlbums = result
    }

    public func toggleAlbumSelection(_ albumID: String) {
        if let idx = configuration.selectedAlbumIdentifiers.firstIndex(of: albumID) {
            configuration.selectedAlbumIdentifiers.remove(at: idx)
        } else {
            configuration.selectedAlbumIdentifiers.append(albumID)
        }
        saveConfiguration()
    }

    public func scanLibrary(using client: ImmichClient) async {
        guard authorizationStatus == .authorized || authorizationStatus == .limited else { return }
        guard !isScanning && !isBackingUp else { return }

        isScanning = true
        statusMessage = "Scanning local photo library…"
        defer { isScanning = false }

        let assets = collectSelectedAssets()
        guard !assets.isEmpty else {
            summary = BackupScanSummary(totalOnDevice: 0, alreadyBackedUp: 0, pendingUpload: 0)
            statusMessage = "No local items match the selected albums."
            return
        }

        var checkItems: [BulkUploadCheckItem] = []
        checkItems.reserveCapacity(assets.count)

        for asset in assets {
            if let loaded = try? await Self.loadPrimaryResource(for: asset) {
                let sha1 = Self.sha1Hex(loaded.data)
                checkItems.append(BulkUploadCheckItem(id: asset.localIdentifier, checksum: sha1))
            }
        }

        var duplicates = 0
        for chunk in checkItems.chunked(into: 100) {
            if let resp = try? await client.checkBulkUpload(items: chunk) {
                duplicates += resp.results.filter { $0.action == "reject" && $0.reason == "duplicate" }.count
            }
        }

        let pending = max(0, checkItems.count - duplicates)
        summary = BackupScanSummary(
            totalOnDevice: checkItems.count,
            alreadyBackedUp: duplicates,
            pendingUpload: pending,
            scannedAt: Date()
        )
        statusMessage = pending == 0
            ? "Everything is backed up."
            : "\(pending) item\(pending == 1 ? "" : "s") ready to back up."
    }

    @discardableResult
    public func startBackup(using client: ImmichClient) async -> Int {
        guard authorizationStatus == .authorized || authorizationStatus == .limited else {
            statusMessage = "Photo Library permission is required."
            return 0
        }
        if configuration.wifiOnly && !isOnWiFi {
            statusMessage = "Waiting for Wi-Fi connection (Wi-Fi Only is enabled)."
            return 0
        }
        guard !isBackingUp else { return 0 }

        let task = Task<Int, Never> { @MainActor in
            isBackingUp = true
            processedCount = 0
            uploadedCount = 0
            skippedCount = 0
            failedCount = 0
            currentFileName = nil
            statusMessage = "Preparing backup…"
            defer {
                isBackingUp = false
                currentFileName = nil
            }

            let assets = collectSelectedAssets()
            totalQueuedCount = assets.count
            guard !assets.isEmpty else {
                statusMessage = "No items to back up."
                return 0
            }

            for asset in assets {
                if Task.isCancelled {
                    statusMessage = "Backup paused."
                    break
                }
                if configuration.wifiOnly && !isOnWiFi {
                    statusMessage = "Paused — waiting for Wi-Fi."
                    break
                }

                do {
                    let resource = try await Self.loadPrimaryResource(for: asset)
                    currentFileName = resource.filename
                    let sha1 = Self.sha1Hex(resource.data)

                    let check = try? await client.checkBulkUpload(
                        items: [BulkUploadCheckItem(id: asset.localIdentifier, checksum: sha1)]
                    )
                    let isDup = check?.results.first.map { $0.action == "reject" && $0.reason == "duplicate" } ?? false
                    if isDup {
                        skippedCount += 1
                    } else {
                        let created = asset.creationDate ?? Date()
                        let modified = asset.modificationDate ?? created
                        let resp = try await client.uploadAsset(
                            data: resource.data,
                            filename: resource.filename,
                            mimeType: resource.mimeType,
                            createdAt: created,
                            modifiedAt: modified,
                            sha1Hex: sha1,
                            isFavorite: asset.isFavorite
                        )
                        if resp.status == "duplicate" {
                            skippedCount += 1
                        } else {
                            uploadedCount += 1
                        }
                    }
                } catch {
                    failedCount += 1
                }
                processedCount += 1
            }

            summary = BackupScanSummary(
                totalOnDevice: assets.count,
                alreadyBackedUp: uploadedCount + skippedCount,
                pendingUpload: failedCount,
                scannedAt: Date()
            )
            if !Task.isCancelled {
                statusMessage = uploadedCount > 0
                    ? "Backed up \(uploadedCount) new item\(uploadedCount == 1 ? "" : "s")."
                    : "All \(skippedCount) items are already backed up."
            }
            return uploadedCount
        }

        backupTask = task
        return await task.value
    }

    public func cancelBackup() {
        backupTask?.cancel()
        backupTask = nil
    }

    // MARK: - Helpers

    private func configKey(for accountID: UUID) -> String {
        "lightwell.backupConfig.\(accountID.uuidString)"
    }

    private func collectSelectedAssets() -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if !configuration.includeVideos {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        } else {
            options.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
        }

        var seen = Set<String>()
        var collected: [PHAsset] = []

        if configuration.selectedAlbumIdentifiers.isEmpty {
            let all = PHAsset.fetchAssets(with: options)
            all.enumerateObjects { asset, _, _ in
                if seen.insert(asset.localIdentifier).inserted {
                    collected.append(asset)
                }
            }
        } else {
            let collections = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: configuration.selectedAlbumIdentifiers,
                options: nil
            )
            collections.enumerateObjects { collection, _, _ in
                let assets = PHAsset.fetchAssets(in: collection, options: options)
                assets.enumerateObjects { asset, _, _ in
                    if seen.insert(asset.localIdentifier).inserted {
                        collected.append(asset)
                    }
                }
            }
        }

        return collected
    }

    private struct LoadedAssetResource: Sendable {
        let data: Data
        let filename: String
        let mimeType: String
    }

    private static func loadPrimaryResource(for asset: PHAsset) async throws -> LoadedAssetResource {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferredType: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        guard let resource = resources.first(where: { $0.type == preferredType }) ?? resources.first else {
            throw ImmichError.notFound
        }

        let filename = resource.originalFilename
        let utType = UTType(resource.uniformTypeIdentifier)
        let mimeType = utType?.preferredMIMEType ?? (asset.mediaType == .video ? "video/mp4" : "image/jpeg")

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            var buffer = Data()
            PHAssetResourceManager.default().requestData(for: resource, options: options) { chunk in
                buffer.append(chunk)
            } completionHandler: { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: buffer)
                }
            }
        }

        return LoadedAssetResource(data: data, filename: filename, mimeType: mimeType)
    }

    private static func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
#endif
