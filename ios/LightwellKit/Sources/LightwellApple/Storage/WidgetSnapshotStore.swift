import Foundation
import LightwellCore
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Persists a small set of featured photo snapshots and preview images so the
/// Lightwell WidgetKit extension renders instantly offline without network calls.
public actor WidgetSnapshotStore {
    /// Returns the configured App Group identifier from `Info.plist` (`LightwellAppGroup`),
    /// or `nil` when not present (for example, in unit test bundles).
    public static var configuredAppGroupIdentifier: String? {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "LightwellAppGroup") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("$(") {
                return trimmed
            }
        }
        return nil
    }

    public static var appGroupIdentifier: String {
        configuredAppGroupIdentifier ?? "group.app.lightwell.ios"
    }

    /// Returns the shared App Group container directory when the App Group entitlement is active.
    public static func sharedGroupContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    private let rootDirectory: URL
    /// Changes whenever the photos on the Home Screen must go, so an update already under way stops.
    public private(set) var generation = 0
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL? = nil) {
        let base = directory ?? Self.resolveContainerURL()
        self.rootDirectory = base.appending(path: "WidgetSnapshots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    public static func resolveContainerURL() -> URL {
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return group
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: "Lightwell", directoryHint: .isDirectory)
    }

    public func updateSnapshots(from assets: [Asset], client: ImmichClient, generation expected: Int) async {
        let candidates = assets.filter { !$0.isVideo }.prefix(6)
        guard !candidates.isEmpty else { return }

        var snapshots: [WidgetPhotoSnapshot] = []
        for asset in candidates {
            let fileName = "\(asset.id).jpg"
            let destURL = rootDirectory.appending(path: fileName)
            if !FileManager.default.fileExists(atPath: destURL.path) {
                let url = client.thumbnailURL(assetID: asset.id, size: .preview)
                let data = try? await client.fetchData(url: url)
                guard generation == expected else { return }
                guard let data else { continue }
                try? data.write(to: destURL, options: .atomic)
            }

            let location = asset.exifInfo?.locationSummary
            let dateStr = asset.captureDate.map { TimeBucketSummary.monthAndYear.format($0) }
            let title = location ?? dateStr ?? "Featured Photo"
            let subtitle = location != nil ? dateStr : nil

            snapshots.append(
                WidgetPhotoSnapshot(
                    id: asset.id,
                    title: title,
                    subtitle: subtitle,
                    captureDate: asset.captureDate,
                    imageFileName: fileName
                )
            )
        }

        guard generation == expected, !snapshots.isEmpty, let data = try? encoder.encode(snapshots) else { return }
        try? data.write(to: rootDirectory.appending(path: "snapshots.json"), options: .atomic)
        removeImages(except: Set(snapshots.map(\.imageFileName)))
        reloadWidgets()
    }

    /// True when the featured photos are due for a change. iOS limits how often widgets may reload.
    public func needsUpdate(maxAge: TimeInterval = 6 * 3600) -> Bool {
        let manifest = rootDirectory.appending(path: "snapshots.json")
        guard let written = (try? manifest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        else { return true }
        return Date().timeIntervalSince(written) > maxAge
    }

    /// Removes the photos from the Home Screen (sign-out, account switch, photo moved to the Locked Folder).
    public func clear() {
        generation += 1
        try? FileManager.default.removeItem(at: rootDirectory.appending(path: "snapshots.json"))
        removeImages(except: [])
        reloadWidgets()
    }

    /// Takes single photos off the Home Screen; true when none are left.
    @discardableResult
    public func remove(_ assetIDs: Set<String>) -> Bool {
        generation += 1
        let manifest = rootDirectory.appending(path: "snapshots.json")
        guard let data = try? Data(contentsOf: manifest),
              let current = try? decoder.decode([WidgetPhotoSnapshot].self, from: data)
        else { return true }
        let kept = current.filter { !assetIDs.contains($0.id) }
        guard kept.count != current.count else { return kept.isEmpty }
        guard !kept.isEmpty, let encoded = try? encoder.encode(kept) else {
            clear()
            return true
        }
        let written = (try? manifest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        try? encoded.write(to: manifest, options: .atomic)
        // Keeps the date, so the next regular change is not put off.
        if let written { try? FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: manifest.path) }
        removeImages(except: Set(kept.map(\.imageFileName)))
        reloadWidgets()
        return false
    }

    private func removeImages(except keep: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "jpg" && !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func reloadWidgets() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    public nonisolated static func loadSnapshots() -> [(snapshot: WidgetPhotoSnapshot, imageURL: URL)] {
        let dir = resolveContainerURL().appending(path: "WidgetSnapshots", directoryHint: .isDirectory)
        let manifestURL = dir.appending(path: "snapshots.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([WidgetPhotoSnapshot].self, from: data)
        else {
            return []
        }
        return items.compactMap { snap in
            let url = dir.appending(path: snap.imageFileName)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (snap, url)
        }
    }
}
