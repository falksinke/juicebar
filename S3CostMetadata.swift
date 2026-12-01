import Foundation
import SQLite3

struct S3CostInventory: Codable, Sendable {
    let formatID: String
    let born: Date?
    let trashDays: Int
    let blockBytes: Int
    let compression: String
    let usedBytes: Double
    let spaceSource: String
    let stagedBytes: Double?
    let sliceBytes: Int64
    let dataObjects: Int64
    let trashFileBytes: Int64
    let trashSliceBytes: Int64
    let dumpInterval: Double?
    let lastBackupAttempt: Date?
    let lastSuccessfulBackup: Date?

    static let dumpBytes = 8_500_000.0

    func backupCount(at date: Date) -> Double? {
        if let born, date < born { return 0 }
        guard let born, let dumpInterval, dumpInterval > 0 else { return nil }
        let marker = [lastSuccessfulBackup, lastBackupAttempt].compactMap { $0 }.max()
        // The estimate assumes this bucket retains every scheduled dump. The marker anchors the cadence.
        if let marker, marker >= born {
            let atMarker = floor(marker.timeIntervalSince(born) / dumpInterval) + 1
            return max(0, atMarker + floor(date.timeIntervalSince(marker) / dumpInterval))
        }
        return floor(date.timeIntervalSince(born) / dumpInterval)
    }

    func storage(at date: Date) -> S3Storage {
        // The used-space counter tracks allocated filesystem space. For uncompressed slices the
        // deduplicated chunk inventory is closer to S3 bytes and includes delayed cleanup.
        let candidateBytes = compression == "none" ? Double(sliceBytes) : usedBytes
        let data = max(0, candidateBytes - (stagedBytes ?? 0))
        let trash = min(data, Double(trashSliceBytes))
        return .init(data: data - trash, trash: trash, backup: (backupCount(at: date) ?? 0) * Self.dumpBytes)
    }
}

/// JuiceFS v1.4.2 pkg/meta/sql.go, slice.go, base.go and pkg/chunk/cached_store.go.
enum S3CostMetadata {
    enum Failure: LocalizedError {
        case unreadable, unsupported, invalidSlices
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The local SQLite metadata could not be read."
            case .unsupported: return "The local metadata does not match the myspace S3 Standard format."
            case .invalidSlices: return "The local metadata contains inconsistent slice records."
            }
        }
    }

    private struct Slice {
        let bytes: UInt32
        var trashOnly: Bool
    }

    static func read(metrics: S3Meter?, settings: MountSettings, now: Date) throws -> S3CostInventory {
        let path = metaDir + "/space.db"
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            throw Failure.unreadable
        }
        sqlite3_busy_timeout(db, 1000)
        func rows(_ sql: String, _ handle: (OpaquePointer) throws -> Void) throws {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw Failure.unreadable
            }
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                try handle(stmt)
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { throw Failure.unreadable }
        }
        func string(_ stmt: OpaquePointer, _ column: Int32) -> String? {
            sqlite3_column_text(stmt, column).map { String(cString: $0) }
        }
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw Failure.unreadable }
        var formatID: String?, name: String?, storage: String?, storageClass: String?, compression: String?
        var blockKiB = 0, trashDays = 0, hasOtherTiers = false
        // Return only allowlisted format fields. The JSON also contains object-store credentials.
        try rows("""
            SELECT json_extract(value, '$.UUID'), json_extract(value, '$.Name'),
                   json_extract(value, '$.Storage'), json_extract(value, '$.StorageClass'),
                   json_extract(value, '$.BlockSize'), json_extract(value, '$.TrashDays'),
                   json_extract(value, '$.Compression'),
                   EXISTS (
                       SELECT 1 FROM json_each(jfs_setting.value, '$.Tiers') AS tier
                       WHERE CASE
                           WHEN tier.type = 'null' THEN 0
                           WHEN tier.type = 'object' AND CAST(tier.key AS TEXT) = '0'
                               THEN COALESCE(json_extract(tier.value, '$.StorageClass'), '') NOT IN ('', 'STANDARD')
                           ELSE 1
                       END
                   )
            FROM jfs_setting WHERE name = 'format'
            """) { stmt in
            formatID = string(stmt, 0)
            name = string(stmt, 1)
            storage = string(stmt, 2)
            storageClass = string(stmt, 3)
            blockKiB = Int(sqlite3_column_int(stmt, 4))
            trashDays = Int(sqlite3_column_int(stmt, 5))
            compression = string(stmt, 6)
            hasOtherTiers = sqlite3_column_int(stmt, 7) > 0
        }
        guard let formatID, UUID(uuidString: formatID) != nil, name == "myspace", storage == "s3",
              storageClass == nil || storageClass == "" || storageClass == "STANDARD",
              (1...16_384).contains(blockKiB), !hasOtherTiers else { throw Failure.unsupported }

        var used: Double?
        try rows("SELECT value FROM jfs_counter WHERE name = 'usedSpace'") {
            used = sqlite3_column_double($0, 0)
        }
        guard let usedBytes = metrics?.usedBytes ?? used, usedBytes.isFinite, usedBytes >= 0 else {
            throw Failure.unreadable
        }

        // .trash is a virtual root with a reserved inode; it has no ordinary root edge.
        var trashFileBytes: Int64 = 0
        var trashInodes: Set<Int64> = []
        try rows("""
            WITH RECURSIVE tree(inode) AS (
                VALUES(0x7FFFFFFF10000000)
                UNION SELECT e.inode FROM jfs_edge e JOIN tree ON e.parent = tree.inode
            )
            SELECT n.inode, n.length FROM jfs_node n JOIN tree t ON t.inode = n.inode
            WHERE n.type = 1 AND NOT EXISTS (
                SELECT 1 FROM jfs_edge e WHERE e.inode = n.inode AND e.parent NOT IN (SELECT inode FROM tree)
            )
            """) { stmt in
            trashInodes.insert(sqlite3_column_int64(stmt, 0))
            trashFileBytes += sqlite3_column_int64(stmt, 1)
        }

        var slices: [UInt64: Slice] = [:]
        func add(_ id: UInt64, _ size: UInt32, trash: Bool) throws {
            guard id != 0, size != 0 else { return }
            if let prior = slices[id] {
                guard prior.bytes == size else { throw Failure.invalidSlices }
                if prior.trashOnly, !trash { slices[id]?.trashOnly = false }
            } else {
                slices[id] = Slice(bytes: size, trashOnly: trash)
            }
        }
        func decode(_ stmt: OpaquePointer, column: Int32, stride: Int, idOffset: Int, trash: Bool) throws {
            let count = Int(sqlite3_column_bytes(stmt, column))
            guard count > 0 else { return }
            guard count % stride == 0, let ptr = sqlite3_column_blob(stmt, column) else {
                throw Failure.invalidSlices
            }
            let buf = UnsafeRawBufferPointer(start: ptr, count: count)
            for record in Swift.stride(from: 0, to: count, by: stride) {
                let offset = record + idOffset
                try add(UInt64(bigEndian: buf.loadUnaligned(fromByteOffset: offset, as: UInt64.self)),
                        UInt32(bigEndian: buf.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self)),
                        trash: trash)
            }
        }
        try rows("SELECT inode, slices FROM jfs_chunk") { stmt in
            try decode(stmt, column: 1, stride: 24, idOffset: 4, trash: trashInodes.contains(sqlite3_column_int64(stmt, 0)))
        }
        // sliceRef is named chunk_ref by the SQL table mapper. Zero/negative refs are pending cleanup.
        try rows("SELECT chunkid, size FROM jfs_chunk_ref WHERE refs <= 0") { stmt in
            guard let id = UInt64(exactly: sqlite3_column_int64(stmt, 0)),
                  let size = UInt32(exactly: sqlite3_column_int64(stmt, 1)) else { throw Failure.invalidSlices }
            try add(id, size, trash: false)
        }
        try rows("SELECT slices FROM jfs_delslices") { stmt in
            try decode(stmt, column: 0, stride: 12, idOffset: 0, trash: false)
        }
        let blockBytes = blockKiB * 1024
        var dataObjects: Int64 = 0, sliceBytes: Int64 = 0, trashSliceBytes: Int64 = 0
        for slice in slices.values {
            let size = Int64(slice.bytes)
            sliceBytes += size
            dataObjects += (size + Int64(blockBytes) - 1) / Int64(blockBytes)
            if slice.trashOnly { trashSliceBytes += size }
        }

        var attempt: Date?
        try rows("SELECT CAST(value AS TEXT) FROM jfs_xattr WHERE inode = 1 AND name = 'lastBackup'") {
            attempt = string($0, 0).flatMap { ISO8601DateFormatter().date(from: $0) }
        }
        // v1.4.2 has no format creation timestamp. Root ctime changes on ordinary directory edits.
        let born = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.creationDateKey]).creationDate
        let interval = settings.exists ? duration(settings.get("backup-meta")) : 86_400
        return S3CostInventory(formatID: formatID, born: born.flatMap { $0 <= now ? $0 : nil },
                               trashDays: trashDays, blockBytes: blockBytes, compression: compression ?? "none",
                               usedBytes: usedBytes, spaceSource: metrics?.usedBytes == nil ? "SQLite usedSpace" : "Prometheus used_space",
                               stagedBytes: metrics?.stagedBytes, sliceBytes: sliceBytes, dataObjects: dataObjects,
                               trashFileBytes: trashFileBytes, trashSliceBytes: trashSliceBytes, dumpInterval: interval,
                               lastBackupAttempt: attempt, lastSuccessfulBackup: metrics?.backupSuccess)
    }

    private static func duration(_ value: String) -> Double? {
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return seconds }
        let factors = ["d": 86_400.0, "h": 3_600, "m": 60, "s": 1]
        var total = 0.0
        var number = ""
        for character in value {
            if character.isASCII && (character.isNumber || character == ".") { number.append(character); continue }
            guard let factor = factors[String(character)], let amount = Double(number) else { return nil }
            total += amount * factor
            number = ""
        }
        return number.isEmpty && total.isFinite ? total : nil
    }
}
