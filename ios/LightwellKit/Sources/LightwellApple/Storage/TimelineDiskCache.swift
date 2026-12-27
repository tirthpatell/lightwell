import Foundation
import LightwellCore
import SQLite3

/// SQLite-backed local mirror of timeline bucket summaries and columnar bucket payloads.
/// Keyed by `(accountID, filterKey, timeBucket)` so multi-server accounts stay strictly isolated
/// and cold launches render instantly before network revalidation completes.
public actor TimelineDiskCache {
    private nonisolated(unsafe) var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(databaseURL: URL? = nil) {
        // Up to 1.0.1 the mirror lived in Caches.
        let legacy = URL.cachesDirectory.appending(path: "Lightwell/timeline-mirror.sqlite").path
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: legacy + suffix) }
        let url = databaseURL ?? Self.defaultDatabaseURL()
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var folder = url.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        var handle: OpaquePointer?
        if sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            self.db = handle
            Self.configureSchema(handle)
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func defaultDatabaseURL() -> URL {
        // Not in Caches: iOS may empty that, and offline albums need their photo list.
        URL.applicationSupportDirectory.appending(path: "Lightwell", directoryHint: .isDirectory)
            .appending(path: "timeline-mirror.sqlite")
    }

    private static func configureSchema(_ db: OpaquePointer?) {
        let sql = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS bucket_lists (
            account_id TEXT NOT NULL,
            filter_key TEXT NOT NULL,
            payload BLOB NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (account_id, filter_key)
        );
        CREATE TABLE IF NOT EXISTS bucket_payloads (
            account_id TEXT NOT NULL,
            filter_key TEXT NOT NULL,
            time_bucket TEXT NOT NULL,
            payload BLOB NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (account_id, filter_key, time_bucket)
        );
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    public func saveBucketList(
        _ buckets: [TimeBucketSummary],
        accountID: UUID,
        filter: TimelineFilter
    ) {
        guard filter.isCacheable, let db, let data = try? encoder.encode(buckets) else { return }
        let sql = """
        INSERT INTO bucket_lists (account_id, filter_key, payload, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(account_id, filter_key) DO UPDATE SET
            payload = excluded.payload,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filter.cacheKey)
        bindBlob(stmt, index: 3, data: data)
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadBucketList(accountID: UUID, filter: TimelineFilter) -> [TimeBucketSummary]? {
        guard let db else { return nil }
        let sql = "SELECT payload FROM bucket_lists WHERE account_id = ? AND filter_key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filter.cacheKey)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 0)
        else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(stmt, 0))
        let data = Data(bytes: bytes, count: length)
        return try? decoder.decode([TimeBucketSummary].self, from: data)
    }

    public func saveBucketPayload(
        _ payload: TimeBucketPayload,
        timeBucket: String,
        accountID: UUID,
        filter: TimelineFilter
    ) {
        guard filter.isCacheable, let db, let data = try? encoder.encode(payload) else { return }
        let sql = """
        INSERT INTO bucket_payloads (account_id, filter_key, time_bucket, payload, updated_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, filter_key, time_bucket) DO UPDATE SET
            payload = excluded.payload,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filter.cacheKey)
        bindText(stmt, index: 3, value: timeBucket)
        bindBlob(stmt, index: 4, data: data)
        sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadBucketPayload(
        timeBucket: String,
        accountID: UUID,
        filter: TimelineFilter
    ) -> TimeBucketPayload? {
        guard let db else { return nil }
        let sql = """
        SELECT payload FROM bucket_payloads
        WHERE account_id = ? AND filter_key = ? AND time_bucket = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filter.cacheKey)
        bindText(stmt, index: 3, value: timeBucket)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 0)
        else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(stmt, 0))
        let data = Data(bytes: bytes, count: length)
        return try? decoder.decode(TimeBucketPayload.self, from: data)
    }

    /// Drops months that no longer exist on the server.
    public func removeBucketPayloads(notIn timeBuckets: Set<String>, accountID: UUID, filter: TimelineFilter) {
        guard let db else { return }
        let sql = "SELECT time_bucket FROM bucket_payloads WHERE account_id = ? AND filter_key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filter.cacheKey)
        var stale: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 0) {
                let bucket = String(cString: text)
                if !timeBuckets.contains(bucket) { stale.append(bucket) }
            }
        }
        sqlite3_finalize(stmt)
        for bucket in stale {
            let delete = "DELETE FROM bucket_payloads WHERE account_id = ? AND filter_key = ? AND time_bucket = ?;"
            guard sqlite3_prepare_v2(db, delete, -1, &stmt, nil) == SQLITE_OK else { return }
            bindText(stmt, index: 1, value: accountID.uuidString)
            bindText(stmt, index: 2, value: filter.cacheKey)
            bindText(stmt, index: 3, value: bucket)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    /// Takes photos out of every stored list: what was locked or deleted must leave no trace here.
    public func removeAssets(_ ids: Set<String>, accountID: UUID) {
        guard let db else { return }
        var affected: [(filterKey: String, month: String, payload: TimeBucketPayload)] = []
        var seen: Set<String> = []
        for id in ids {
            let sql = """
            SELECT filter_key, time_bucket, payload FROM bucket_payloads
            WHERE account_id = ? AND instr(payload, CAST(? AS BLOB)) > 0;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            bindText(stmt, index: 1, value: accountID.uuidString)
            bindText(stmt, index: 2, value: id)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let key = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
                      let month = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }),
                      seen.insert(key + "|" + month).inserted,
                      let bytes = sqlite3_column_blob(stmt, 2),
                      let payload = try? decoder.decode(
                          TimeBucketPayload.self,
                          from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
                      )
                else { continue }
                affected.append((key, month, payload))
            }
            sqlite3_finalize(stmt)
        }
        for (filterKey, month, payload) in affected {
            let remaining = payload.removing(ids)
            guard remaining.count != payload.count, let data = try? encoder.encode(remaining) else { continue }
            var stmt: OpaquePointer?
            let sql = "UPDATE bucket_payloads SET payload = ? WHERE account_id = ? AND filter_key = ? AND time_bucket = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            bindBlob(stmt, index: 1, data: data)
            bindText(stmt, index: 2, value: accountID.uuidString)
            bindText(stmt, index: 3, value: filterKey)
            bindText(stmt, index: 4, value: month)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            lowerCount(of: month, to: remaining.count, accountID: accountID, filterKey: filterKey)
        }
    }

    private func lowerCount(of month: String, to count: Int, accountID: UUID, filterKey: String) {
        var stmt: OpaquePointer?
        let select = "SELECT payload FROM bucket_lists WHERE account_id = ? AND filter_key = ?;"
        guard sqlite3_prepare_v2(db, select, -1, &stmt, nil) == SQLITE_OK else { return }
        bindText(stmt, index: 1, value: accountID.uuidString)
        bindText(stmt, index: 2, value: filterKey)
        var stored: Data?
        if sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) {
            stored = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        }
        sqlite3_finalize(stmt)
        guard let stored, let buckets = try? decoder.decode([TimeBucketSummary].self, from: stored) else { return }
        let changed = buckets.compactMap { bucket in
            guard bucket.timeBucket == month else { return bucket }
            return count > 0 ? TimeBucketSummary(timeBucket: month, count: count) : nil
        }
        guard let data = try? encoder.encode(changed) else { return }
        let update = "UPDATE bucket_lists SET payload = ? WHERE account_id = ? AND filter_key = ?;"
        guard sqlite3_prepare_v2(db, update, -1, &stmt, nil) == SQLITE_OK else { return }
        bindBlob(stmt, index: 1, data: data)
        bindText(stmt, index: 2, value: accountID.uuidString)
        bindText(stmt, index: 3, value: filterKey)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    public func purgeAccount(_ accountID: UUID) {
        guard let db else { return }
        for table in ["bucket_lists", "bucket_payloads"] {
            let sql = "DELETE FROM \(table) WHERE account_id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, index: 1, value: accountID.uuidString)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = value.withCString { cstr in
            sqlite3_bind_text(stmt, index, cstr, -1, transient)
        }
    }

    private func bindBlob(_ stmt: OpaquePointer?, index: Int32, data: Data) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), transient)
        }
    }
}
