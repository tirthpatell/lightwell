import Foundation
import LightwellCore
import Observation

public struct UploadQueueItem: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case waiting
        case uploading
        case uploaded
        case duplicate
        case restored
        case failed(String)
    }

    public let id: UUID
    public var filename: String
    /// Unknown until the file has been read.
    public var byteCount: Int64
    public var state: State

    public init(id: UUID = UUID(), filename: String, byteCount: Int64 = 0, state: State = .waiting) {
        self.id = id
        self.filename = filename
        self.byteCount = byteCount
        self.state = state
    }

    var hasFailed: Bool {
        if case .failed = state { true } else { false }
    }
}

/// A picked file waiting in a temporary location; the upload service deletes it when done.
public struct PickedMediaFile: Sendable {
    public let url: URL
    public let metadata: UploadMetadata

    public init(url: URL, metadata: UploadMetadata) {
        self.url = url
        self.metadata = metadata
    }
}

public enum UploadSource: Sendable {
    /// Sent exactly like the backup does it, so that both recognize each other's uploads.
    case library(localIdentifier: String)
    /// Fetches the file; runs only when it is that item's turn.
    case file(@Sendable () async throws -> PickedMediaFile)

    /// Nil when the photo is not in the library or Lightwell may not see it.
    public static func library(ifAvailable localIdentifier: String) -> UploadSource? {
        PhotoAssetExporter.candidate(for: localIdentifier) == nil ? nil : .library(localIdentifier: localIdentifier)
    }
}

/// Uploads hand-picked photos and videos one at a time, so only one of them is on disk twice.
@MainActor
@Observable
public final class PhotoUploadService {
    public private(set) var items: [UploadQueueItem] = []
    public private(set) var isUploading: Bool = false

    /// Kept until the item has arrived, for another try.
    @ObservationIgnored private var sources: [UUID: UploadSource] = [:]
    @ObservationIgnored private var task: Task<[UploadOutcome], Never>?
    /// Changes with the account: a run of the previous one no longer touches anything here.
    @ObservationIgnored private var generation = 0

    public init() {}

    public var completedCount: Int {
        items.count { [.uploaded, .duplicate, .restored].contains($0.state) }
    }

    public var failedCount: Int { items.count(where: \.hasFailed) }

    public var progress: Double {
        guard !items.isEmpty else { return 0 }
        return Double(completedCount + failedCount) / Double(items.count)
    }

    public func clearFinished() {
        guard !isUploading else { return }
        items.removeAll()
        sources.removeAll()
    }

    /// Another account took over: stops, and forgets the list.
    public func reset() {
        generation += 1
        task?.cancel()
        task = nil
        isUploading = false
        items.removeAll()
        sources.removeAll()
    }

    /// iOS is about to suspend the app. The unfinished items wait for `uploadWaiting`.
    public func interrupt() {
        task?.cancel()
    }

    public func waitUntilIdle() async {
        _ = await task?.value
    }

    public func upload(
        _ newSources: [UploadSource],
        account: UUID,
        using client: ImmichClient
    ) async -> [UploadOutcome] {
        let added = newSources.indices.map { UploadQueueItem(filename: "Item \($0 + 1)") }
        for (item, source) in zip(added, newSources) { sources[item.id] = source }
        items.insert(contentsOf: added, at: 0)
        return await uploadWaiting(account: account, using: client)
    }

    public func retryFailed(account: UUID, using client: ImmichClient) async -> [UploadOutcome] {
        for index in items.indices where items[index].hasFailed { items[index].state = .waiting }
        return await uploadWaiting(account: account, using: client)
    }

    /// Continues what an interruption left behind.
    public func uploadWaiting(account: UUID, using client: ImmichClient) async -> [UploadOutcome] {
        let generation = self.generation
        // An interrupted run may only get to notice its cancellation now that the app is running again.
        if let previous = task, previous.isCancelled { _ = await previous.value }
        guard generation == self.generation, !isUploading, items.contains(where: { $0.state == .waiting }) else { return [] }
        isUploading = true
        let current = Task { await run(account: account, client: client, generation: generation) }
        task = current
        return await current.value
    }

    private func run(account: UUID, client: ImmichClient, generation: Int) async -> [UploadOutcome] {
        var outcomes: [UploadOutcome] = []
        while !Task.isCancelled, let id = items.first(where: { $0.state == .waiting })?.id, let source = sources[id] {
            update(id) { $0.state = .uploading }
            do {
                let outcome = try await upload(source, id: id, account: account, client: client)
                outcomes.append(outcome)
                sources[id] = nil
                update(id) {
                    $0.state = switch outcome {
                    case .uploaded: .uploaded
                    case .duplicate, .inTrash: .duplicate
                    case .restored: .restored
                    }
                }
            } catch {
                let isInterrupted = Task.isCancelled
                update(id) { $0.state = isInterrupted ? .waiting : .failed(error.localizedDescription) }
                if error is QuotaExceededError, generation == self.generation {
                    for index in items.indices where items[index].state == .waiting {
                        items[index].state = .failed(error.localizedDescription)
                    }
                }
            }
        }
        guard generation == self.generation else { return [] }
        isUploading = false
        task = nil
        return outcomes
    }

    private func upload(
        _ source: UploadSource,
        id: UUID,
        account: UUID,
        client: ImmichClient
    ) async throws -> UploadOutcome {
        switch source {
        case .library(let localIdentifier):
            guard let item = PhotoAssetExporter.candidate(for: localIdentifier) else { throw ImmichError.notFound }
            let parts = try await PhotoAssetExporter.parts(of: localIdentifier)
            update(id) { $0.filename = parts.filename }
            let uploader = LibraryItemUploader(
                client: client,
                account: account,
                restoresTrashed: true,
                willSend: { [weak self] size in await self?.setByteCount(size, of: id) }
            )
            let outcome = try await uploader.upload(item, parts: parts)
            await BackupLedger.shared.save()
            return outcome
        case .file(let load):
            let file = try await load()
            defer { try? FileManager.default.removeItem(at: file.url) }
            let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            update(id) {
                $0.filename = file.metadata.filename
                $0.byteCount = Int64(size)
            }
            return try await MediaFileUploader.upload(fileURL: file.url, metadata: file.metadata, using: client)
        }
    }

    /// The motion of a Live Photo is sent separately and is the smaller part.
    private func setByteCount(_ byteCount: Int64, of id: UUID) {
        update(id) { $0.byteCount = max($0.byteCount, byteCount) }
    }

    private func update(_ id: UUID, _ change: (inout UploadQueueItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
