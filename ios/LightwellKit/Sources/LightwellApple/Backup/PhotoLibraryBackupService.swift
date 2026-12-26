#if canImport(Photos)
import Foundation
import LightwellCore
import Network
import Observation
import Photos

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

    public init(totalOnDevice: Int = 0, alreadyBackedUp: Int = 0, pendingUpload: Int = 0) {
        self.totalOnDevice = totalOnDevice
        self.alreadyBackedUp = alreadyBackedUp
        self.pendingUpload = pendingUpload
    }
}

/// Backs up the camera roll: skips what the server already has (by SHA-1), uploads the rest one item at a
/// time including the motion half of Live Photos, and can stop and resume at any point.
@MainActor
@Observable
public final class PhotoLibraryBackupService {
    public static let backgroundTaskIdentifier = "app.lightwell.ios.backup"

    public private(set) var authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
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

    @ObservationIgnored private var activeAccountID: UUID?
    @ObservationIgnored private var backupTask: Task<Int, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var isOnWiFi = true
    /// Wi-Fi that is neither a hotspot nor in Low Data Mode.
    public private(set) var allowsLargeDownloads = false
    @ObservationIgnored private var wasInterrupted = false
    /// Items the server only has in its trash. They are not uploaded again, but will disappear there.
    @ObservationIgnored private var trashedOnServer = 0
    @ObservationIgnored private let ledger = BackupLedger()
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    private static let checkBatchSize = 500
    private static let maxFailuresInARow = 3

    public init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            let unmetered = wifi && !path.isExpensive && !path.isConstrained
            Task { @MainActor in
                self?.isOnWiFi = wifi
                self?.allowsLargeDownloads = unmetered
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

    public var hasLibraryAccess: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    // MARK: - Configuration

    public func bind(accountID: UUID?) {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard activeAccountID != accountID else { return }
        cancelBackup()
        scanTask?.cancel()
        wasInterrupted = false
        activeAccountID = accountID
        summary = BackupScanSummary()
        statusMessage = nil
        configuration = accountID
            .flatMap { UserDefaults.standard.data(forKey: configKey(for: $0)) }
            .flatMap { try? JSONDecoder().decode(BackupConfiguration.self, from: $0) }
            ?? BackupConfiguration()
    }

    public func forgetAccount(_ accountID: UUID) async {
        UserDefaults.standard.removeObject(forKey: configKey(for: accountID))
        await ledger.forget(account: accountID)
    }

    public func saveConfiguration() {
        guard let accountID = activeAccountID,
              let data = try? JSONEncoder().encode(configuration)
        else { return }
        UserDefaults.standard.set(data, forKey: configKey(for: accountID))
    }

    public func requestLibraryAccess() async {
        authorizationStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await reloadLocalAlbums()
    }

    public func reloadLocalAlbums() async {
        guard hasLibraryAccess else { return }
        availableAlbums = await Task.detached(priority: .userInitiated) { PhotoAssetExporter.albums() }.value
    }

    public func toggleAlbumSelection(_ albumID: String) {
        if let idx = configuration.selectedAlbumIdentifiers.firstIndex(of: albumID) {
            configuration.selectedAlbumIdentifiers.remove(at: idx)
        } else {
            configuration.selectedAlbumIdentifiers.append(albumID)
        }
        saveConfiguration()
    }

    // MARK: - Check

    /// Counts what is missing on the server without uploading. Originals that only exist in iCloud are
    /// counted as remaining instead of being downloaded.
    public func scanLibrary(using client: ImmichClient) async {
        guard hasLibraryAccess, !isScanning, !isBackingUp, let account = activeAccountID else { return }
        isScanning = true
        statusMessage = "Checking your library…"
        let task = Task { await scan(account: account, client: client) }
        scanTask = task
        await task.value
        scanTask = nil
        isScanning = false
    }

    private func scan(account: UUID, client: ImmichClient) async {
        let candidates = await loadCandidates()
        guard !candidates.isEmpty else {
            summary = BackupScanSummary()
            statusMessage = "No local items match the selected albums."
            return
        }
        for (index, candidate) in candidates.enumerated() {
            if Task.isCancelled { return }
            if index % 25 == 0 { statusMessage = "Checking \(index) of \(candidates.count)…" }
            guard await ledger.sha1(for: candidate.localIdentifier, modifiedAt: candidate.modifiedAt) == nil,
                  let parts = try? PhotoAssetExporter.parts(of: candidate.localIdentifier),
                  let sha1 = try? await PhotoAssetExporter.sha1Hex(of: parts.primary, allowsNetwork: false)
            else { continue }
            await ledger.record(sha1: sha1, for: candidate.localIdentifier, modifiedAt: candidate.modifiedAt)
        }
        do {
            let present = try await itemsOnServer(among: candidates, account: account, client: client)
            await ledger.save()
            guard !Task.isCancelled else { return }
            let pending = candidates.count - present.count
            summary = BackupScanSummary(
                totalOnDevice: candidates.count,
                alreadyBackedUp: present.count,
                pendingUpload: pending
            )
            statusMessage = pending == 0
                ? "Everything is backed up." + trashNote
                : "\(pending) item\(pending == 1 ? "" : "s") ready to back up."
        } catch {
            if !Task.isCancelled { statusMessage = error.localizedDescription }
        }
    }

    // MARK: - Backup

    /// Runs when the app becomes active or iOS grants background time. New items only: what this phone already
    /// confirmed on the server is not asked about again (a manual backup does ask).
    @discardableResult
    public func startAutomaticBackup(using client: ImmichClient) async -> Int {
        // An interrupted run may only get to notice its cancellation now that the app is running again.
        let account = activeAccountID
        if wasInterrupted { await waitUntilIdle() }
        // `client` belongs to the account that was active before the wait.
        guard activeAccountID == account else { return 0 }
        guard hasLibraryAccess, configuration.isEnabled || wasInterrupted else { return 0 }
        return await startBackup(using: client, trustsLedger: configuration.isEnabled && !wasInterrupted)
    }

    @discardableResult
    public func startBackup(using client: ImmichClient, trustsLedger: Bool = false) async -> Int {
        guard hasLibraryAccess else {
            statusMessage = "Photo Library permission is required."
            return 0
        }
        guard !isBackingUp, let account = activeAccountID else { return 0 }
        guard canUseNetwork else {
            statusMessage = "Waiting for Wi-Fi (Wi-Fi Only is on)."
            return 0
        }

        // Set before the task starts, so a second call cannot start a second backup.
        isBackingUp = true
        wasInterrupted = false
        scanTask?.cancel()
        let task = Task {
            let uploaded = await run(account: account, client: client, trustsLedger: trustsLedger)
            // Reset here, not after the await below: whoever waits for this task must find the service idle.
            backupTask = nil
            isBackingUp = false
            currentFileName = nil
            return uploaded
        }
        backupTask = task
        // Background time can end: cancelling the caller must stop the backup.
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func waitUntilIdle() async {
        _ = await backupTask?.value
    }

    public func cancelBackup() {
        backupTask?.cancel()
    }

    /// iOS is about to suspend the app: stop cleanly and carry on when it is opened again.
    public func interruptBackup() {
        guard isBackingUp else { return }
        wasInterrupted = true
        backupTask?.cancel()
    }

    private var canUseNetwork: Bool { !configuration.wifiOnly || isOnWiFi }

    private func run(account: UUID, client: ImmichClient, trustsLedger: Bool) async -> Int {
        processedCount = 0
        totalQueuedCount = 0
        uploadedCount = 0
        skippedCount = 0
        failedCount = 0
        trashedOnServer = 0
        currentFileName = nil
        statusMessage = "Preparing backup…"

        let candidates = await loadCandidates()
        guard !candidates.isEmpty else {
            statusMessage = "No items to back up."
            return 0
        }
        totalQueuedCount = candidates.count

        var stopReason: String?
        var lastFailure: String?
        do {
            var present: Set<String> = []
            if trustsLedger {
                for candidate in candidates
                where await ledger.isBackedUp(candidate.localIdentifier, modifiedAt: candidate.modifiedAt, account: account) {
                    present.insert(candidate.localIdentifier)
                }
            } else {
                present = try await itemsOnServer(among: candidates, account: account, client: client)
            }
            skippedCount = present.count
            processedCount = present.count

            var failuresInARow = 0
            for candidate in candidates where !present.contains(candidate.localIdentifier) {
                try Task.checkCancellation()
                guard canUseNetwork else {
                    stopReason = "Paused until Wi-Fi is back."
                    break
                }
                statusMessage = "Backing up…"
                do {
                    let outcome = try await backUp(candidate, account: account, client: client)
                    if outcome == .uploaded { uploadedCount += 1 } else { skippedCount += 1 }
                    failuresInARow = 0
                } catch {
                    try Task.checkCancellation()
                    if error as? ImmichError == .unauthorized { throw error }
                    failedCount += 1
                    failuresInARow += 1
                    lastFailure = error.localizedDescription
                    if failuresInARow >= Self.maxFailuresInARow, case .networkError = error as? ImmichError {
                        throw error
                    }
                }
                processedCount += 1
            }
        } catch {
            stopReason = Task.isCancelled ? "Backup paused." : error.localizedDescription
        }
        await ledger.save()
        // `bind` has already reset the display for the account switched to.
        guard activeAccountID == account else { return uploadedCount }

        let backedUp = uploadedCount + skippedCount
        summary = BackupScanSummary(
            totalOnDevice: candidates.count,
            alreadyBackedUp: backedUp,
            pendingUpload: candidates.count - backedUp
        )
        if let stopReason {
            statusMessage = stopReason
        } else if failedCount > 0 {
            let items = failedCount == 1 ? "1 item" : "\(failedCount) items"
            statusMessage = "\(items) couldn’t be backed up: \(lastFailure ?? "unknown error")"
        } else {
            statusMessage = uploadedCount > 0
                ? "Backed up \(uploadedCount) new item\(uploadedCount == 1 ? "" : "s")."
                : "Everything is backed up." + trashNote
        }
        return uploadedCount
    }

    private func backUp(
        _ candidate: BackupCandidate,
        account: UUID,
        client: ImmichClient
    ) async throws -> UploadOutcome {
        let id = candidate.localIdentifier
        let parts = try PhotoAssetExporter.parts(of: id)
        currentFileName = parts.primary.originalFilename

        // A known checksum saves reading the original, or downloading it from iCloud, again.
        if let known = await ledger.sha1(for: id, modifiedAt: candidate.modifiedAt),
           let existing = try await MediaFileUploader.existing(sha1Hex: known, using: client)
        {
            return try await finish(existing, parts: parts, candidate: candidate, account: account, client: client)
        }

        var metadata = PhotoAssetExporter.metadata(for: parts.primary, candidate: candidate)
        metadata.duration = parts.duration
        let writer = try UploadBodyWriter(metadata: metadata)
        defer { writer.discard() }
        let sha1 = try await PhotoAssetExporter.write(parts.primary, to: writer)
        await ledger.record(sha1: sha1, for: id, modifiedAt: candidate.modifiedAt)

        if let existing = try await MediaFileUploader.existing(sha1Hex: sha1, using: client) {
            return try await finish(existing, parts: parts, candidate: candidate, account: account, client: client)
        }

        let motionID = try await uploadMotion(of: parts, candidate: candidate, client: client)
        let response = try await client.uploadAsset(writer.finish(sha1Hex: sha1, livePhotoVideoID: motionID))
        await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
        return response.status == "duplicate" ? .duplicate : .uploaded
    }

    /// The server has the still. A Live Photo is only backed up once its motion is there too, which is missing
    /// when an earlier version or another tool uploaded the still alone.
    private func finish(
        _ existing: BulkUploadCheckResult,
        parts: PhotoAssetExporter.Parts,
        candidate: BackupCandidate,
        account: UUID,
        client: ImmichClient
    ) async throws -> UploadOutcome {
        var outcome = UploadOutcome.duplicate
        if parts.motion != nil, existing.isTrashed != true, let assetID = existing.assetId,
           try await lacksMotion(assetID, client: client),
           let motionID = try await uploadMotion(of: parts, candidate: candidate, client: client)
        {
            _ = try await client.updateAsset(id: assetID, update: UpdateAssetRequest(livePhotoVideoId: motionID))
            outcome = .uploaded
        }
        await ledger.setBackedUp(true, localIdentifiers: [candidate.localIdentifier], account: account)
        return outcome
    }

    private func lacksMotion(_ assetID: String, client: ImmichClient) async throws -> Bool {
        do {
            return try await client.fetchAsset(id: assetID).livePhotoVideoId == nil
        } catch ImmichError.serverError(400, _), ImmichError.forbidden, ImmichError.notFound {
            // In the Locked Folder: the server does not show it, so it cannot be completed either.
            return false
        }
    }

    /// Hidden, so an interrupted pair does not leave a stray clip in the timeline.
    private func uploadMotion(
        of parts: PhotoAssetExporter.Parts,
        candidate: BackupCandidate,
        client: ImmichClient
    ) async throws -> String? {
        guard let motion = parts.motion else { return nil }
        var metadata = PhotoAssetExporter.metadata(for: motion, candidate: candidate)
        metadata.isFavorite = false
        metadata.visibility = .hidden
        let writer = try UploadBodyWriter(metadata: metadata)
        defer { writer.discard() }
        let sha1 = try await PhotoAssetExporter.write(motion, to: writer)
        return try await client.uploadAsset(writer.finish(sha1Hex: sha1)).id
    }

    private var trashNote: String {
        guard trashedOnServer > 0 else { return "" }
        return " \(trashedOnServer) item\(trashedOnServer == 1 ? " is" : "s are") in the server’s trash."
    }

    // MARK: - Helpers

    private func loadCandidates() async -> [BackupCandidate] {
        let config = configuration
        return await Task.detached(priority: .userInitiated) {
            PhotoAssetExporter.candidates(
                albumIdentifiers: config.selectedAlbumIdentifiers,
                includeVideos: config.includeVideos
            )
        }.value
    }

    /// Asks the server about every item whose checksum is known. A Live Photo counts only when this phone has
    /// already confirmed its motion there; `backUp` looks at the others.
    private func itemsOnServer(
        among candidates: [BackupCandidate],
        account: UUID,
        client: ImmichClient
    ) async throws -> Set<String> {
        var known: [BulkUploadCheckItem] = []
        for candidate in candidates {
            if let sha1 = await ledger.sha1(for: candidate.localIdentifier, modifiedAt: candidate.modifiedAt) {
                known.append(BulkUploadCheckItem(id: candidate.localIdentifier, checksum: sha1))
            }
        }
        let livePhotos = Set(candidates.lazy.filter(\.isLivePhoto).map(\.localIdentifier))
        var present: Set<String> = []
        trashedOnServer = 0
        for start in stride(from: 0, to: known.count, by: Self.checkBatchSize) {
            try Task.checkCancellation()
            let batch = Array(known[start..<min(start + Self.checkBatchSize, known.count)])
            let results = try await client.checkBulkUpload(items: batch).results
            var found: [String] = []
            for result in results where result.isDuplicate {
                if result.isTrashed == true { trashedOnServer += 1 }
                let isComplete = if livePhotos.contains(result.id) {
                    await ledger.isConfirmed(result.id, account: account)
                } else {
                    true
                }
                if isComplete { found.append(result.id) }
            }
            present.formUnion(found)
            await ledger.setBackedUp(true, localIdentifiers: found, account: account)
            let missing = results.filter { !$0.isDuplicate }.map(\.id)
            await ledger.setBackedUp(false, localIdentifiers: missing, account: account)
        }
        return present
    }

    private func configKey(for accountID: UUID) -> String {
        "lightwell.backupConfig.\(accountID.uuidString)"
    }
}
#endif
