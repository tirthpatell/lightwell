import Foundation

/// Remembers the checksum of every library item and which accounts already have it, so a backup does not
/// read (or download from iCloud) the whole library again each time.
actor BackupLedger {
    private struct Entry: Codable {
        var modifiedAt: Double
        var sha1: String
        var accounts: Set<UUID>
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

    /// The checksum, unless the item was modified since it was computed.
    func sha1(for localIdentifier: String, modifiedAt: Date) -> String? {
        guard let entry = entries[localIdentifier],
              abs(entry.modifiedAt - modifiedAt.timeIntervalSince1970) < 0.001
        else { return nil }
        return entry.sha1
    }

    func isBackedUp(_ localIdentifier: String, modifiedAt: Date, account: UUID) -> Bool {
        sha1(for: localIdentifier, modifiedAt: modifiedAt) != nil && isConfirmed(localIdentifier, account: account)
    }

    func isConfirmed(_ localIdentifier: String, account: UUID) -> Bool {
        entries[localIdentifier]?.accounts.contains(account) == true
    }

    func record(sha1: String, for localIdentifier: String, modifiedAt: Date) {
        // A favorite toggle changes the modification date but not the file.
        let accounts = entries[localIdentifier].flatMap { $0.sha1 == sha1 ? $0.accounts : nil } ?? []
        entries[localIdentifier] = Entry(
            modifiedAt: modifiedAt.timeIntervalSince1970,
            sha1: sha1,
            accounts: accounts
        )
        didChange()
    }

    func setBackedUp(_ isBackedUp: Bool, localIdentifiers: [String], account: UUID) {
        for id in localIdentifiers {
            if isBackedUp {
                entries[id]?.accounts.insert(account)
            } else {
                entries[id]?.accounts.remove(account)
            }
        }
        didChange()
    }

    func forget(account: UUID) {
        for id in entries.keys { entries[id]?.accounts.remove(account) }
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
