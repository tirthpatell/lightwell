#if canImport(Photos)
import Foundation
import LightwellCore
import Photos

/// Brings one item of the photo library to the server: the version Photos shows, with its Live Photo motion, and
/// stacked on the version from before an edit when the server has that one. Never sends what is already there.
struct LibraryItemUploader: Sendable {
    let client: ImmichClient
    let account: UUID
    /// Hand-picked photos are taken out of the server's trash; the backup leaves them there.
    let restoresTrashed: Bool
    /// Automatic backups do not bring back what was deleted on the server, not even as a newer version.
    var skipsDeleted = false
    /// Called with the size before each transfer; throws to prevent it.
    var willSend: @Sendable (Int64) async throws -> Void = { _ in }

    private var ledger: BackupLedger { .shared }

    func upload(_ item: BackupCandidate, parts: PhotoAssetExporter.Parts) async throws -> UploadOutcome {
        let id = item.localIdentifier
        // A known checksum saves reading the file, or downloading it from iCloud, again.
        if let known = await ledger.sha1(for: item, isEdited: parts.isEdited),
           let existing = try await MediaFileUploader.existing(sha1Hex: known, using: client)
        {
            await ledger.record(sha1: known, for: item)
            return try await complete(existing, item: item, parts: parts)
        }

        var metadata = PhotoAssetExporter.metadata(for: parts.primary, filename: parts.filename, item: item)
        metadata.duration = parts.duration
        let writer = try UploadBodyWriter(metadata: metadata)
        defer { writer.discard() }
        let sha1 = try await PhotoAssetExporter.write(parts.primary, to: writer)
        await ledger.record(sha1: sha1, for: item)
        if let existing = try await MediaFileUploader.existing(sha1Hex: sha1, using: client) {
            return try await complete(existing, item: item, parts: parts)
        }

        var visibility: AssetVisibility?
        let wasBackedUp = await ledger.needsStack(id, account: account)
        let earlier = try await earlierVersion(of: item, parts: parts)
        if earlier == nil, wasBackedUp, skipsDeleted {
            await ledger.setNeedsStack(false, for: id, account: account)
            await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
            return .duplicate
        }
        if let earlier, let earlierID = earlier.assetId {
            if earlier.isTrashed == true {
                await ledger.setNeedsStack(false, for: id, account: account)
                // Whoever deleted the photo there does not want it back because it was once edited here.
                if !restoresTrashed {
                    await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
                    return .inTrash
                }
            } else {
                // An edit of an archived or locked photo must not show up in the timeline.
                visibility = try await currentVisibility(of: earlierID)
                await ledger.setNeedsStack(true, for: id, account: account)
            }
        }

        let motionID = try await uploadMotion(of: parts, item: item)
        let response = try await send(
            writer.finish(sha1Hex: sha1, livePhotoVideoID: motionID, visibility: visibility)
        )
        await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
        await stackIfNeeded(response.id, item: item)
        return response.status == "duplicate" ? .duplicate : .uploaded
    }

    /// True for a still that an earlier version or another tool uploaded without its motion.
    static func lacksMotion(_ assetID: String, client: ImmichClient) async throws -> Bool {
        do {
            return try await client.fetchAsset(id: assetID).livePhotoVideoId == nil
        } catch ImmichError.serverError(400, _), ImmichError.forbidden, ImmichError.notFound {
            // In the Locked Folder: the server does not show it, so it cannot be completed either.
            return false
        }
    }

    /// The server has the file. What may be missing is the motion, the stack, or its place outside the trash.
    private func complete(
        _ existing: BulkUploadCheckResult,
        item: BackupCandidate,
        parts: PhotoAssetExporter.Parts
    ) async throws -> UploadOutcome {
        let id = item.localIdentifier
        var outcome = UploadOutcome.duplicate
        if let assetID = existing.assetId {
            if existing.isTrashed == true {
                guard restoresTrashed else {
                    await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
                    return .inTrash
                }
                _ = try await client.restoreAssets(ids: [assetID])
                outcome = .restored(assetID: assetID)
            }
            if parts.motion != nil, try await Self.lacksMotion(assetID, client: client),
               let motionID = try await uploadMotion(of: parts, item: item)
            {
                _ = try await client.updateAsset(id: assetID, update: UpdateAssetRequest(livePhotoVideoId: motionID))
                if outcome == .duplicate { outcome = .uploaded }
            }
            await stackIfNeeded(assetID, item: item)
        }
        await ledger.setBackedUp(true, localIdentifiers: [id], account: account)
        return outcome
    }

    /// Hidden, so an interrupted pair does not leave a stray clip in the timeline.
    private func uploadMotion(of parts: PhotoAssetExporter.Parts, item: BackupCandidate) async throws -> String? {
        guard let motion = parts.motion else { return nil }
        let filename = PhotoAssetExporter.filename(of: motion, namedAfter: parts.filename)
        var metadata = PhotoAssetExporter.metadata(for: motion, filename: filename, item: item)
        metadata.isFavorite = false
        metadata.visibility = .hidden
        let writer = try UploadBodyWriter(metadata: metadata)
        defer { writer.discard() }
        let sha1 = try await PhotoAssetExporter.write(motion, to: writer)
        return try await send(writer.finish(sha1Hex: sha1)).id
    }

    private func send(_ upload: PreparedUpload) async throws -> UploadAssetResponse {
        let size = (try? upload.bodyURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        try await willSend(Int64(size))
        return try await client.send(upload)
    }

    // MARK: - Versions before an edit

    /// The server's copy of the version before the last edit. Without a record of it, the untouched original is
    /// looked up: another phone or app may have uploaded that.
    private func earlierVersion(
        of item: BackupCandidate,
        parts: PhotoAssetExporter.Parts
    ) async throws -> BulkUploadCheckResult? {
        let id = item.localIdentifier
        if let sha1 = await ledger.earlierSHA1(for: id) {
            if let found = try await MediaFileUploader.existing(sha1Hex: sha1, using: client) { return found }
            // This account had it, so there is no need to read the original once more.
            if await ledger.needsStack(id, account: account) { return nil }
        }
        // Looking up a video is not worth downloading its original from iCloud.
        guard let original = parts.original,
              let sha1 = try? await PhotoAssetExporter.sha1Hex(of: original, allowsNetwork: original.type == .photo),
              let found = try await MediaFileUploader.existing(sha1Hex: sha1, using: client)
        else { return nil }
        await ledger.recordEarlier(sha1: sha1, for: id)
        return found
    }

    private func currentVisibility(of assetID: String) async throws -> AssetVisibility? {
        do {
            return try await client.fetchAsset(id: assetID).effectiveVisibility
        } catch ImmichError.serverError(400, _) {
            // The server denies knowing photos in the Locked Folder.
            return .locked
        } catch ImmichError.forbidden, ImmichError.notFound {
            return nil
        }
    }

    /// The files are safe by now: a failure only leaves the two versions side by side.
    private func stackIfNeeded(_ currentID: String, item: BackupCandidate) async {
        let id = item.localIdentifier
        guard await ledger.needsStack(id, account: account), let sha1 = await ledger.earlierSHA1(for: id) else { return }
        do {
            if let earlier = try await MediaFileUploader.existing(sha1Hex: sha1, using: client),
               earlier.isTrashed != true, let earlierID = earlier.assetId, earlierID != currentID
            {
                try await stack(currentID, on: earlierID)
            }
        } catch ImmichError.networkError {
            return // Tried again by the next run.
        } catch is CancellationError {
            return
        } catch {}
        await ledger.setNeedsStack(false, for: id, account: account)
    }

    private func stack(_ currentID: String, on earlierID: String) async throws {
        let current = try await client.fetchAsset(id: currentID)
        let earlier = try await client.fetchAsset(id: earlierID)
        guard current.effectiveVisibility != .locked, earlier.effectiveVisibility != .locked else { return }
        // Already arranged, by another app or by hand.
        if let stack = current.stack, stack.primaryAssetId == currentID || stack.id != earlier.stack?.id { return }
        var members = [currentID, earlierID]
        if let stack = earlier.stack {
            let others = try await client.fetchStack(id: stack.id).assets.map(\.id).filter { !members.contains($0) }
            // In a stack arranged by hand, its cover stays on top.
            members = stack.primaryAssetId == earlierID ? members + others : [stack.primaryAssetId] + members
                + others.filter { $0 != stack.primaryAssetId }
        }
        _ = try await client.createStack(assetIDs: members)
        // The heart moves to the version on top, or Favorites would show both.
        if earlier.isFavorite, members.first == currentID {
            if !current.isFavorite {
                _ = try await client.updateAsset(id: currentID, update: UpdateAssetRequest(isFavorite: true))
            }
            _ = try await client.updateAsset(id: earlierID, update: UpdateAssetRequest(isFavorite: false))
        }
    }
}
#endif
