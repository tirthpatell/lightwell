import Foundation
import LightwellCore

/// The last known album list of each account, so that albums (and their offline photos) can be opened
/// when the app starts without a connection.
public enum AlbumListStore {
    private static func url(for accountID: UUID) -> URL {
        URL.applicationSupportDirectory.appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "albums-\(accountID.uuidString).json")
    }

    public static func load(for accountID: UUID) -> [Album] {
        (try? Data(contentsOf: url(for: accountID))).flatMap { try? JSONDecoder().decode([Album].self, from: $0) } ?? []
    }

    public static func save(_ albums: [Album], for accountID: UUID) {
        guard let data = try? JSONEncoder().encode(albums) else { return }
        try? data.write(to: url(for: accountID), options: .atomic)
    }

    public static func remove(for accountID: UUID) {
        try? FileManager.default.removeItem(at: url(for: accountID))
    }
}
