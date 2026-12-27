import Foundation

/// Remembers the checksum of every library item and which accounts already have it, so a backup does not
/// read (or download from iCloud) the whole library again each time.
actor BackupLedger {
    static let shared = BackupLedger()

    private struct Entry: Codable {
        var modifiedAt: Double
        var sha1: String
        var accounts: Set<UUID>
        /// Nil in entries up to 1.1: their checksum is that of the original, even for edited items.
        var isCurrentVersion: Bool?
        /// The version before the last edit, and the accounts where it still has to be stacked with the current one.
        var earlierSHA1: String?
        var unstacked: Set<UUID>?
        /// Accounts whose server did not take the file. Automatic backups leave it out.
        var refused: Set<UUID>?
    }

    /// What is known about some items without asking the server.
    struct Survey: Sendable {
        var checksums: [String: String] = [:]
        var confirmed: Set<String> = []
        var unstacked: Set<String> = []
        var refused: Set<String> = []
        /// Backed up by 1.1 or earlier, which sent the untouched original of an edited item.
        var withoutEdits: Set<String> = []
    }

    private let fileURL: URL
    private var entries: [String: Entry]
    private var unsavedChanges = 0

    init(fileURL: URL = BackupLedger.defaultFileURL) {
        self.fileURL = fileURL
        entries = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    static var defaultFileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "backup-ledger.json")
    }

    /// The checksum of the current version, unless the item was modified since it was computed.
    /// `isEdited` is for callers that have looked at the files; Photos also reports slow motion as adjusted.
    func sha1(for item: BackupCandidate, isEdited: Bool? = nil) -> String? {
        guard let entry = entries[item.localIdentifier],
              abs(entry.modifiedAt - item.modifiedAt.timeIntervalSince1970) < 0.001,
              entry.isCurrentVersion == true || !(isEdited ?? item.hasAdjustments)
        else { return nil }
        return entry.sha1
    }

    func survey(_ items: [BackupCandidate], account: UUID) -> Survey {
        var result = Survey()
        for item in items {
            let id = item.localIdentifier
            if let entry = entries[id], entry.isCurrentVersion != true {
                if !item.hasAdjustments {
                    // From now on a new edit can be told from one that was there before.
                    entries[id]?.isCurrentVersion = true
                    unsavedChanges += 1
                } else if entry.accounts.contains(account) {
                    result.checksums[id] = entry.sha1
                    result.confirmed.insert(id)
                    result.withoutEdits.insert(id)
                    continue
                }
            }
            guard let sha1 = sha1(for: item) else { continue }
            result.checksums[id] = sha1
            if entries[id]?.refused?.contains(account) == true { result.refused.insert(id) }
            if entries[id]?.accounts.contains(account) == true { result.confirmed.insert(id) }
            if needsStack(id, account: account) { result.unstacked.insert(id) }
        }
        return result
    }

    func record(sha1: String, for item: BackupCandidate) {
        var entry = Entry(
            modifiedAt: item.modifiedAt.timeIntervalSince1970,
            sha1: sha1,
            accounts: [],
            isCurrentVersion: true
        )
        if let old = entries[item.localIdentifier] {
            if old.sha1 == sha1 {
                // A favorite toggle changes the modification date but not the file.
                entry.accounts = old.accounts
                entry.refused = old.refused
                entry.earlierSHA1 = old.earlierSHA1
                entry.unstacked = old.unstacked
            } else if !old.accounts.isEmpty || old.earlierSHA1 == nil {
                entry.earlierSHA1 = old.sha1
                entry.unstacked = old.accounts
            } else if old.earlierSHA1 == sha1 {
                // Reverted before the edit was uploaded.
                entry.accounts = old.unstacked ?? []
            } else {
                // Edited again before the last edit was uploaded.
                entry.earlierSHA1 = old.earlierSHA1
                entry.unstacked = old.unstacked
            }
        }
        entries[item.localIdentifier] = entry
        didChange()
    }

    func setBackedUp(_ isBackedUp: Bool, localIdentifiers: [String], account: UUID) {
        for id in localIdentifiers {
            if isBackedUp {
                entries[id]?.accounts.insert(account)
                entries[id]?.refused?.remove(account)
            } else {
                entries[id]?.accounts.remove(account)
            }
        }
        didChange()
    }

    func setRefused(_ localIdentifier: String, account: UUID) {
        let refused = (entries[localIdentifier]?.refused ?? []).union([account])
        entries[localIdentifier]?.refused = refused
        didChange()
    }

    // MARK: - Versions before an edit

    func earlierSHA1(for localIdentifier: String) -> String? {
        entries[localIdentifier]?.earlierSHA1
    }

    func recordEarlier(sha1: String, for localIdentifier: String) {
        entries[localIdentifier]?.earlierSHA1 = sha1
        didChange()
    }

    func needsStack(_ localIdentifier: String, account: UUID) -> Bool {
        entries[localIdentifier]?.unstacked?.contains(account) == true
    }

    func setNeedsStack(_ needsStack: Bool, for localIdentifier: String, account: UUID) {
        guard var entry = entries[localIdentifier] else { return }
        var unstacked = entry.unstacked ?? []
        if needsStack { unstacked.insert(account) } else { unstacked.remove(account) }
        entry.unstacked = unstacked.isEmpty ? nil : unstacked
        entries[localIdentifier] = entry
        didChange()
    }

    func forget(account: UUID) {
        for id in entries.keys {
            entries[id]?.accounts.remove(account)
            entries[id]?.unstacked?.remove(account)
            entries[id]?.refused?.remove(account)
        }
        save()
    }

    func save() {
        unsavedChanges = 0
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    private func didChange() {
        unsavedChanges += 1
        if unsavedChanges >= 200 { save() }
    }
}
