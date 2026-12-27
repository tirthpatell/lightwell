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
    /// Set by "Pause Backup". It ends by itself, so that a forgotten pause does not leave photos without a backup.
    public internal(set) var pausedUntil: Date?
    /// The user asked for the edited versions of items that 1.1 or earlier backed up without them.
    var includesEarlierEdits: Bool?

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

/// Where the selected items are. Nothing is counted as backed up or missing without knowing it.
public struct BackupScanSummary: Sendable, Equatable {
    public let totalOnDevice: Int
    public let onServer: Int
    /// Part of `onServer`.
    public let inTrash: Int
    /// Their files are only in iCloud or could not be read, so there was nothing to compare.
    public let notChecked: Int
    /// Part of `onServer`: only their untouched originals are there.
    public let withoutEdits: Int
    /// The last comparison with the server. Nil: counted from this phone's records of earlier uploads.
    public let checkedAt: Date?

    public var missing: Int { totalOnDevice - onServer - notChecked }
}

/// Backs up the camera roll: skips what the server already has (by SHA-1), uploads the rest one item at a time, and
/// can stop and resume at any point.
@MainActor
@Observable
public final class PhotoLibraryBackupService {
    public static let backgroundTaskIdentifier = "app.lightwell.ios.backup"

    public private(set) var authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    public private(set) var configuration = BackupConfiguration()
    public private(set) var availableAlbums: [LocalPhotoAlbum] = []
    /// Selected albums that Photos no longer has.
    public private(set) var missingAlbumIdentifiers: [String] = []
    /// Nil until the current selection has been counted.
    public private(set) var summary: BackupScanSummary?

    public private(set) var isScanning = false
    public private(set) var isBackingUp = false
    public private(set) var currentFileName: String?
    public private(set) var processedCount = 0
    public private(set) var totalQueuedCount = 0
    public private(set) var uploadedCount = 0
    public private(set) var failedCount = 0
    public private(set) var statusMessage: String?
    /// Wi-Fi that is neither a hotspot nor in Low Data Mode.
    public private(set) var allowsLargeDownloads = false

    /// Called when a backup that stopped for lack of Wi-Fi can go on.
    @ObservationIgnored public var onWiFiReturned: (@MainActor () -> Void)?

    @ObservationIgnored private var activeAccountID: UUID?
    @ObservationIgnored private var backupTask: Task<Int, Never>?
    @ObservationIgnored private var scanTask: Task<Bool, Never>?
    @ObservationIgnored private var isOnWiFi = true
    @ObservationIgnored private var runTrustsLedger = false
    @ObservationIgnored private var runningAccountID: UUID?
    /// A backup was cut off by the background or a missing Wi-Fi: whether it trusted the ledger.
    @ObservationIgnored private var unfinishedRun: Bool?
    @ObservationIgnored private var lastComparison: Date?
    @ObservationIgnored private var lastKnownTrash: Set<String> = []
    /// Not kept in the ledger: there may be room again the next time the app runs.
    @ObservationIgnored private var tooLarge: Set<String> = []
    /// Nil for accounts without a quota.
    @ObservationIgnored private var quotaLeft: Int64?
    @ObservationIgnored private let ledger = BackupLedger.shared
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    private static let checkBatchSize = 500
    private static let parallelLookups = 8
    private static let maxFailuresInARow = 3
    private static let pauseLength: TimeInterval = 8 * 3600

    /// Refuses mobile data by itself: the Wi-Fi can go away in the middle of a long video.
    private static let wifiTransport: URLSessionTransport = {
        let configuration = URLSessionTransport.sharedSession.configuration
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        return URLSessionTransport(session: URLSession(configuration: configuration))
    }()

    private struct NoWiFiError: Error {}

    private struct TooLargeError: LocalizedError {
        var errorDescription: String? { "Larger than the storage you have left on the server." }
    }

    /// What is known about the selected items; the rest is missing on the server.
    private struct Presence {
        var onServer: Set<String> = []
        var trashed: Set<String> = []
        var unknown: Set<String> = []
        /// Backed up, but not yet stacked with the version from before an edit.
        var unstacked: Set<String> = []
        var refused: Set<String> = []
        var withoutEdits: Set<String> = []
    }

    public init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            // Someone else's phone as a hotspot is mobile data, too.
            let isFree = wifi && !path.isExpensive
            let isUnlimited = isFree && !path.isConstrained
            Task { @MainActor in
                self?.networkChanged(isFree: isFree, isUnlimited: isUnlimited)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.lightwell.backup.network"))
    }

    deinit {
        pathMonitor.cancel()
    }

    private func networkChanged(isFree: Bool, isUnlimited: Bool) {
        let cameBack = isFree && !isOnWiFi
        isOnWiFi = isFree
        allowsLargeDownloads = isUnlimited
        if cameBack, unfinishedRun != nil { onWiFiReturned?() }
    }

    public var progress: Double {
        guard totalQueuedCount > 0 else { return 0 }
        return min(max(Double(processedCount) / Double(totalQueuedCount), 0), 1)
    }

    public var hasLibraryAccess: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    /// The user lets Lightwell see only some photos.
    public var hasLimitedAccess: Bool { authorizationStatus == .limited }

    /// Every item of the whole selection was found on the server.
    public var isEverythingBackedUp: Bool {
        guard let summary, !hasLimitedAccess, missingAlbumIdentifiers.isEmpty else { return false }
        return summary.checkedAt != nil && summary.onServer == summary.totalOnDevice && summary.inTrash == 0
            && summary.withoutEdits == 0
    }

    public var pausedUntil: Date? {
        configuration.pausedUntil.flatMap { $0 > Date() ? $0 : nil }
    }

    // MARK: - Configuration

    public func bind(accountID: UUID?) {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard activeAccountID != accountID else { return }
        backupTask?.cancel()
        scanTask?.cancel()
        unfinishedRun = nil
        activeAccountID = accountID
        tooLarge = []
        clearResult()
        missingAlbumIdentifiers = []
        currentFileName = nil
        processedCount = 0
        totalQueuedCount = 0
        uploadedCount = 0
        failedCount = 0
        configuration = accountID
            .flatMap { UserDefaults.standard.data(forKey: configKey(for: $0)) }
            .flatMap { try? JSONDecoder().decode(BackupConfiguration.self, from: $0) }
            ?? BackupConfiguration()
    }

    public func forgetAccount(_ accountID: UUID) async {
        UserDefaults.standard.removeObject(forKey: configKey(for: accountID))
        await ledger.forget(account: accountID)
    }

    public func updateConfiguration(_ change: (inout BackupConfiguration) -> Void) {
        let old = configuration
        var new = old
        change(&new)
        if new.isEnabled != old.isEnabled {
            new.pausedUntil = nil
            if !isBackingUp, !isScanning { statusMessage = nil }
        }
        if !new.isEnabled, unfinishedRun == true { unfinishedRun = nil }
        configuration = new
        if new.selectedAlbumIdentifiers != old.selectedAlbumIdentifiers || new.includeVideos != old.includeVideos {
            clearResult()
            missingAlbumIdentifiers.removeAll { !new.selectedAlbumIdentifiers.contains($0) }
        }
        guard let accountID = activeAccountID, let data = try? JSONEncoder().encode(new) else { return }
        UserDefaults.standard.set(data, forKey: configKey(for: accountID))
    }

    public func toggleAlbumSelection(_ albumID: String) {
        updateConfiguration {
            if let index = $0.selectedAlbumIdentifiers.firstIndex(of: albumID) {
                $0.selectedAlbumIdentifiers.remove(at: index)
            } else {
                $0.selectedAlbumIdentifiers.append(albumID)
            }
        }
    }

    public func requestLibraryAccess() async {
        authorizationStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await reloadLibrary()
    }

    /// Reads the albums again and drops a result that no longer fits the library.
    public func reloadLibrary() async {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard hasLibraryAccess else { return }
        let selected = configuration.selectedAlbumIdentifiers
        availableAlbums = await Task.detached(priority: .userInitiated) {
            PhotoAssetExporter.albums(selected: selected)
        }.value
        let count = await loadCandidates().count
        if let summary, summary.totalOnDevice != count, !isBackingUp, !isScanning {
            // Why a backup stopped or failed is still true.
            let message = unfinishedRun != nil || failedCount > 0 ? statusMessage : nil
            clearResult()
            statusMessage = message
        }
    }

    private func clearResult() {
        summary = nil
        statusMessage = nil
        lastComparison = nil
        lastKnownTrash = []
    }

    // MARK: - Check

    /// Compares with the server without uploading. Files that are only in iCloud are not downloaded for it.
    /// Returns whether the check was completed.
    @discardableResult
    public func scanLibrary(using client: ImmichClient) async -> Bool {
        guard hasLibraryAccess, !isScanning, !isBackingUp, let account = activeAccountID else { return false }
        isScanning = true
        statusMessage = "Checking your library…"
        let task = Task { await scan(account: account, client: client) }
        scanTask = task
        let isComplete = await task.value
        scanTask = nil
        isScanning = false
        return isComplete
    }

    private func scan(account: UUID, client: ImmichClient) async -> Bool {
        let candidates = await loadCandidates()
        guard !Task.isCancelled else { return false }
        guard !candidates.isEmpty else {
            clearResult()
            statusMessage = emptySelectionMessage
            return false
        }
        // Reading the edited version of older uploads here would queue them for the next backup.
        let known = await ledger.survey(candidates, account: account).checksums
        for (index, item) in candidates.enumerated() {
            if Task.isCancelled { return false }
            if index % 25 == 0 { statusMessage = "Checking \(index.formatted()) of \(candidates.count.formatted())…" }
            guard known[item.localIdentifier] == nil,
                  let parts = try? await PhotoAssetExporter.parts(of: item.localIdentifier)
            else { continue }
            var sha1 = await ledger.sha1(for: item, isEdited: parts.isEdited)
            if sha1 == nil { sha1 = try? await PhotoAssetExporter.sha1Hex(of: parts.primary, allowsNetwork: false) }
            if let sha1 { await ledger.record(sha1: sha1, for: item) }
        }
        guard !Task.isCancelled else { return false }
        statusMessage = "Comparing with the server…"
        do {
            let presence = try await compareWithServer(candidates, account: account, client: client)
            await ledger.save()
            guard !Task.isCancelled else { return false }
            rememberComparison(presence)
            showSummary(presence, total: candidates.count)
            statusMessage = resultMessage
            return true
        } catch {
            await ledger.save()
            if !Task.isCancelled { statusMessage = error.localizedDescription }
            return false
        }
    }

    // MARK: - Backup

    /// Runs when the app becomes active or iOS grants background time. New items only: what this phone already
    /// confirmed on the server is not asked about again (a manual backup does ask).
    @discardableResult
    public func startAutomaticBackup(using client: ImmichClient) async -> Int {
        // An interrupted run may only get to notice its cancellation now that the app is running again.
        let account = activeAccountID
        if backupTask?.isCancelled == true { await waitUntilIdle() }
        // `client` belongs to the account that was active before the wait.
        guard activeAccountID == account, pausedUntil == nil else { return 0 }
        guard hasLibraryAccess, configuration.isEnabled || unfinishedRun != nil else { return 0 }
        return await startBackup(using: client, trustsLedger: unfinishedRun ?? true)
    }

    /// Uploads the edited versions of items that 1.1 or earlier backed up without them.
    @discardableResult
    public func backUpEarlierEdits(using client: ImmichClient) async -> Int {
        updateConfiguration { $0.includesEarlierEdits = true }
        return await startBackup(using: client, trustsLedger: true)
    }

    @discardableResult
    public func startBackup(using client: ImmichClient, trustsLedger: Bool = false) async -> Int {
        guard hasLibraryAccess else {
            statusMessage = "Photo Library permission is required."
            return 0
        }
        guard !isBackingUp, let account = activeAccountID else { return 0 }
        if configuration.pausedUntil != nil { updateConfiguration { $0.pausedUntil = nil } }
        guard canUseNetwork else {
            waitForWiFi(trustsLedger: trustsLedger)
            return 0
        }

        // Set before the task starts, so a second call cannot start a second backup.
        isBackingUp = true
        runningAccountID = account
        runTrustsLedger = trustsLedger
        unfinishedRun = nil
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

    /// Stops until the user starts it again, at most for some hours.
    public func pauseBackup() {
        // Just after an account switch, the run still winding down is the other account's.
        guard !isBackingUp || runningAccountID == activeAccountID else { return }
        unfinishedRun = nil
        if configuration.isEnabled {
            updateConfiguration { $0.pausedUntil = Date().addingTimeInterval(Self.pauseLength) }
        }
        backupTask?.cancel()
    }

    /// iOS is about to suspend the app: stop cleanly and carry on when it is opened again.
    public func interruptBackup() {
        guard isBackingUp, backupTask?.isCancelled == false else { return }
        unfinishedRun = runTrustsLedger
        backupTask?.cancel()
    }

    private var canUseNetwork: Bool { !configuration.wifiOnly || isOnWiFi }

    private func waitForWiFi(trustsLedger: Bool) {
        unfinishedRun = trustsLedger
        statusMessage = "Waiting for Wi-Fi. Mobile data and hotspots are not used."
    }

    /// Before each transfer: an item can take long to read, and the server checks the quota only after receiving it.
    private func allowTransfer(of byteCount: Int64) throws {
        guard canUseNetwork else { throw NoWiFiError() }
        guard let left = quotaLeft else { return }
        guard left > 0 else { throw QuotaExceededError() }
        guard byteCount <= left else { throw TooLargeError() }
        quotaLeft = left - byteCount
    }

    private func run(account: UUID, client: ImmichClient, trustsLedger: Bool) async -> Int {
        processedCount = 0
        totalQueuedCount = 0
        uploadedCount = 0
        failedCount = 0
        currentFileName = nil
        quotaLeft = nil
        statusMessage = "Preparing backup…"

        let candidates = await loadCandidates()
        guard activeAccountID == account else { return 0 }
        guard !candidates.isEmpty else {
            clearResult()
            statusMessage = emptySelectionMessage
            return 0
        }

        var uploaded = 0
        var lastFailure: String?
        var stopReason: String?
        var leftOut = 0
        if !trustsLedger { tooLarge = [] }
        do {
            var presence: Presence
            if trustsLedger {
                presence = await recordedPresence(of: candidates, account: account)
            } else {
                presence = try await compareWithServer(candidates, account: account, client: client)
                try Task.checkCancellation()
                rememberComparison(presence)
            }
            let includesEarlierEdits = configuration.includesEarlierEdits == true
            let queue = candidates.filter {
                let id = $0.localIdentifier
                if trustsLedger, presence.refused.contains(id) || tooLarge.contains(id) { return false }
                return !presence.onServer.contains(id) || presence.unstacked.contains(id)
                    || (includesEarlierEdits && presence.withoutEdits.contains(id))
            }
            if trustsLedger { leftOut = presence.refused.union(tooLarge).count }
            if !queue.isEmpty, let user = try? await client.fetchCurrentUser(), let quota = user.quotaSizeInBytes {
                quotaLeft = quota - (user.quotaUsageInBytes ?? 0)
            }
            try Task.checkCancellation()
            totalQueuedCount = candidates.count
            processedCount = candidates.count - queue.count
            showSummary(presence, total: candidates.count)

            var failuresInARow = 0
            for item in queue {
                try Task.checkCancellation()
                guard canUseNetwork else { throw NoWiFiError() }
                statusMessage = "Backing up…"
                let id = item.localIdentifier
                do {
                    let parts = try await PhotoAssetExporter.parts(of: id)
                    try Task.checkCancellation()
                    currentFileName = parts.filename
                    let outcome = try await uploader(for: account, client: client, skipsDeleted: trustsLedger)
                        .upload(item, parts: parts)
                    if outcome == .uploaded { uploaded += 1 }
                    guard activeAccountID == account else { break }
                    uploadedCount = uploaded
                    failuresInARow = 0
                    presence.onServer.insert(id)
                    presence.unknown.remove(id)
                    presence.withoutEdits.remove(id)
                    if outcome == .inTrash { presence.trashed.insert(id) }
                } catch {
                    try Task.checkCancellation()
                    if error as? ImmichError == .unauthorized || error is QuotaExceededError { throw error }
                    guard canUseNetwork else { throw NoWiFiError() }
                    failedCount += 1
                    failuresInARow += 1
                    lastFailure = error.localizedDescription
                    if error is TooLargeError {
                        tooLarge.insert(id)
                    } else if Self.isRefusal(error) {
                        await ledger.setRefused(id, account: account)
                    }
                    if await ledger.sha1(for: item) != nil { presence.unknown.remove(id) }
                    if failuresInARow >= Self.maxFailuresInARow, case .networkError = error as? ImmichError {
                        throw error
                    }
                }
                processedCount += 1
                showSummary(presence, total: candidates.count)
            }
        } catch is NoWiFiError {
            if activeAccountID == account { waitForWiFi(trustsLedger: trustsLedger) }
            stopReason = statusMessage
        } catch {
            stopReason = Task.isCancelled ? pausedMessage : error.localizedDescription
        }
        await ledger.save()
        // `bind` has already reset the display for the account switched to.
        guard activeAccountID == account else { return uploaded }

        if let stopReason {
            statusMessage = stopReason
        } else if failedCount > 0 {
            statusMessage = "\(counted(failedCount, "item")) couldn’t be backed up: \(lastFailure ?? "unknown error")"
        } else if leftOut > 0 {
            statusMessage = (uploaded > 0 ? "Backed up \(counted(uploaded, "new item")). " : "")
                + "The server did not take \(counted(leftOut, "item")) before. Back Up Now tries again."
        } else if uploaded > 0 {
            statusMessage = "Backed up \(counted(uploaded, "new item"))." + trashNote
        } else {
            statusMessage = resultMessage
        }
        return uploaded
    }

    /// Sending the same file again would get the same answer.
    private static func isRefusal(_ error: any Error) -> Bool {
        guard case .serverError(let status, let message) = error as? ImmichError else { return false }
        return [400, 413, 415, 422].contains(status) && message?.localizedCaseInsensitiveContains("quota") != true
    }

    private func uploader(for account: UUID, client: ImmichClient, skipsDeleted: Bool) -> LibraryItemUploader {
        LibraryItemUploader(
            client: configuration.wifiOnly
                ? ImmichClient(baseURL: client.baseURL, credentials: client.credentials, transport: Self.wifiTransport)
                : client,
            account: account,
            restoresTrashed: false,
            skipsDeleted: skipsDeleted,
            willSend: { [weak self] byteCount in try await self?.allowTransfer(of: byteCount) }
        )
    }

    // MARK: - Texts

    private func showSummary(_ presence: Presence, total: Int) {
        summary = BackupScanSummary(
            totalOnDevice: total,
            onServer: presence.onServer.count,
            inTrash: presence.trashed.count,
            notChecked: presence.unknown.count,
            withoutEdits: presence.withoutEdits.count,
            checkedAt: lastComparison
        )
    }

    private var emptySelectionMessage: String {
        missingAlbumIdentifiers.isEmpty
            ? "The selection contains no items."
            : "Nothing is backed up: the selected album no longer exists. Change the selection below."
    }

    private var pausedMessage: String {
        if unfinishedRun != nil { return "Interrupted. The backup continues when you open Lightwell." }
        guard let pausedUntil else { return "Backup paused." }
        return "Paused. Automatic Backup continues after \(pausedUntil.formatted(date: .omitted, time: .shortened))."
    }

    private var resultMessage: String {
        guard let summary else { return emptySelectionMessage }
        let unchecked = summary.notChecked == 0 ? "" : " \(counted(summary.notChecked, "item")) couldn’t be checked,"
            + " for example because the originals are only in iCloud. Back Up Now loads and compares them."
        if summary.missing > 0 {
            return "\(counted(summary.missing, "item")) ready to back up." + unchecked
        }
        if summary.notChecked > 0 { return String(unchecked.dropFirst()) }
        if isEverythingBackedUp { return "Everything is backed up." }
        if summary.checkedAt == nil { return "No new items to back up." }
        if summary.withoutEdits > 0 { return "The selected items are on the server, some without their edits." + trashNote }
        return (hasLimitedAccess ? "The photos Lightwell can see are backed up." : "The selected items are on the server.")
            + trashNote
    }

    private var trashNote: String {
        guard let count = summary?.inTrash, count > 0 else { return "" }
        return " \(counted(count, "item")) \(count == 1 ? "is" : "are") in the server’s trash and will be deleted there."
    }

    // MARK: - Helpers

    private func loadCandidates() async -> [BackupCandidate] {
        let config = configuration
        let (candidates, missingAlbums) = await Task.detached(priority: .userInitiated) {
            (
                PhotoAssetExporter.candidates(
                    albumIdentifiers: config.selectedAlbumIdentifiers,
                    includeVideos: config.includeVideos
                ),
                PhotoAssetExporter.missingAlbums(among: config.selectedAlbumIdentifiers)
            )
        }.value
        if config.selectedAlbumIdentifiers == configuration.selectedAlbumIdentifiers {
            missingAlbumIdentifiers = missingAlbums
        }
        return candidates
    }

    private func rememberComparison(_ presence: Presence) {
        lastComparison = Date()
        lastKnownTrash = presence.trashed
    }

    private func recordedPresence(of candidates: [BackupCandidate], account: UUID) async -> Presence {
        let survey = await ledger.survey(candidates, account: account)
        return Presence(
            onServer: survey.confirmed,
            trashed: lastKnownTrash.intersection(survey.confirmed),
            unknown: Set(candidates.map(\.localIdentifier)).subtracting(survey.checksums.keys),
            unstacked: survey.unstacked,
            refused: survey.refused,
            withoutEdits: survey.withoutEdits
        )
    }

    /// Asks the server about every item whose checksum is known.
    private func compareWithServer(
        _ candidates: [BackupCandidate],
        account: UUID,
        client: ImmichClient
    ) async throws -> Presence {
        let survey = await ledger.survey(candidates, account: account)
        let livePhotos = Set(candidates.lazy.filter(\.isLivePhoto).map(\.localIdentifier))
        let known = candidates.compactMap { item in
            survey.checksums[item.localIdentifier].map { BulkUploadCheckItem(id: item.localIdentifier, checksum: $0) }
        }
        var presence = Presence(
            unknown: Set(candidates.map(\.localIdentifier)).subtracting(survey.checksums.keys),
            unstacked: survey.unstacked,
            withoutEdits: survey.withoutEdits
        )
        for start in stride(from: 0, to: known.count, by: Self.checkBatchSize) {
            try Task.checkCancellation()
            let batch = Array(known[start..<min(start + Self.checkBatchSize, known.count)])
            let results = try await client.checkBulkUpload(items: batch).results
            var found: [String] = []
            var stillsToCheck: [(id: String, assetID: String)] = []
            for result in results where result.isDuplicate {
                if result.isTrashed == true { presence.trashed.insert(result.id) }
                if result.isTrashed != true, livePhotos.contains(result.id), !survey.confirmed.contains(result.id),
                   let assetID = result.assetId
                {
                    stillsToCheck.append((result.id, assetID))
                } else {
                    found.append(result.id)
                }
            }
            found += try await withMotion(stillsToCheck, client: client)

            let absent = results.filter { !$0.isDuplicate }.map(\.id)
            presence.withoutEdits.subtract(absent)
            await ledger.setBackedUp(false, localIdentifiers: absent, account: account)
            let trashedBeforeEdit = try await trashedBeforeEdit(among: absent, client: client)
            presence.trashed.formUnion(trashedBeforeEdit)
            found += trashedBeforeEdit

            presence.onServer.formUnion(found)
            await ledger.setBackedUp(true, localIdentifiers: found, account: account)
        }
        return presence
    }

    /// Live Photos this phone has not confirmed yet may have been uploaded as a still only.
    private func withMotion(_ stills: [(id: String, assetID: String)], client: ImmichClient) async throws -> [String] {
        var complete: [String] = []
        for start in stride(from: 0, to: stills.count, by: Self.parallelLookups) {
            complete += try await withThrowingTaskGroup(of: String?.self) { group in
                for (id, assetID) in stills[start..<min(start + Self.parallelLookups, stills.count)] {
                    group.addTask {
                        try await LibraryItemUploader.lacksMotion(assetID, client: client) ? nil : id
                    }
                }
                var ids: [String] = []
                for try await id in group {
                    if let id { ids.append(id) }
                }
                return ids
            }
        }
        return complete
    }

    /// Edited items whose earlier version was deleted on the server: the edit is not wanted there either.
    private func trashedBeforeEdit(among ids: [String], client: ImmichClient) async throws -> [String] {
        var checks: [BulkUploadCheckItem] = []
        for id in ids {
            if let sha1 = await ledger.earlierSHA1(for: id) { checks.append(BulkUploadCheckItem(id: id, checksum: sha1)) }
        }
        guard !checks.isEmpty else { return [] }
        return try await client.checkBulkUpload(items: checks).results
            .filter { $0.isDuplicate && $0.isTrashed == true }
            .map(\.id)
    }

    private func configKey(for accountID: UUID) -> String {
        "lightwell.backupConfig.\(accountID.uuidString)"
    }
}
#endif
