import Foundation
import SQLite3
import Darwin

struct TrashBrowserItem: Identifiable, Equatable, Sendable {
    let bucket: String
    let bucketInode: Int64
    let trashName: String
    let inode: Int64
    let kind: Int32
    let size: Int64
    let originalParent: Int64
    let name: String
    let parentPath: String?
    let truncated: Bool
    var id: String { bucket + "/" + trashName }
    var hour: String { String(bucket.prefix(10)) + " " + String(bucket.suffix(2)) + ":00–:59 UTC" }
    var originalPath: String? { parentPath.map { ($0.isEmpty ? "" : $0 + "/") + name } }
    var sizeLabel: String {
        switch kind {
        case 1: return bytes(Double(size))
        case 2: return "Folder · total size unavailable"
        default: return "Symbolic link"
        }
    }
}

struct TrashBrowserCursor: Sendable {
    let bucket: Data
    let edgeID: Int64
}

struct TrashBrowserListing: Sendable {
    let items: [TrashBrowserItem]
    let volumeID: String
    let limited: Bool
    let unsupported: Int
    let next: TrashBrowserCursor?
}

enum TrashBrowserError: LocalizedError {
    case message(String)
    case system(String, Int32)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .system(let operation, let code): return "\(operation): \(String(cString: strerror(code)))"
        }
    }
    var canRecoverCopy: Bool {
        if case .system(_, let code) = self { return code == EPERM || code == EACCES || code == ENOTSUP }
        return false
    }
    var permissionDenied: Bool {
        if case .system(_, let code) = self { return code == EPERM || code == EACCES }
        return false
    }
}

/// JuiceFS v1.4.2 baseMeta.checkTrash/trashEntry: UTC hourly buckets and parent-inode-name.
/// The SQL transaction is read-only. File timestamps are deliberately not called deletion times.
final class TrashBrowserMetadata {
    static let trashInode: Int64 = 0x7FFFFFFF10000000
    static let limit = 500
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(meta: String, mount: String) throws {
        guard meta.hasPrefix("sqlite3://") else {
            throw TrashBrowserError.message("Trash browsing currently requires local SQLite metadata.")
        }
        let raw = String(meta.dropFirst(10).split(separator: "?", maxSplits: 1).first ?? "")
        guard let decoded = raw.removingPercentEncoding else { throw TrashBrowserError.message("Invalid SQLite file path.") }
        let path = try BadgeMetadata.localPath(decoded, outside: BadgeMetadata.lexicalPath(mount))
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); db = nil
            throw TrashBrowserError.message("The saved SQLite metadata could not be opened read-only.")
        }
        sqlite3_busy_timeout(db, 1000)
        do { try rows("BEGIN") { _ in } }
        catch { sqlite3_close(db); db = nil; throw error }
    }

    deinit { sqlite3_close(db) }

    func volumeID() throws -> String {
        var uuid: String?
        try rows("SELECT json_extract(value, '$.UUID') FROM jfs_setting WHERE name='format'") { st in
            uuid = String(data: data(st, 0), encoding: .utf8)
        }
        guard let uuid, UUID(uuidString: uuid) != nil else {
            throw TrashBrowserError.message("The volume identity could not be read.")
        }
        return uuid
    }

    func list(after cursor: TrashBrowserCursor? = nil) throws -> TrashBrowserListing {
        let uuid = try volumeID()
        var result: [TrashBrowserItem] = []
        var scanned = 0, unsupported = 0
        var last: TrashBrowserCursor?
        let continuation = cursor == nil ? "" : " AND ((e.id < ? AND h.name = ?) OR h.name < ?)"
        let integers = cursor.map { [Self.trashInode, $0.edgeID] } ?? [Self.trashInode]
        let blobs = cursor.map { [$0.bucket, $0.bucket] } ?? []
        // A keyset cursor keeps each user-requested page bounded despite new trash entries.
        try rows("""
            SELECT h.name, h.inode, e.name, e.inode, e.type, n.length, e.id
            FROM jfs_edge h JOIN jfs_edge e ON e.parent=h.inode
            JOIN jfs_node n ON n.inode=e.inode
            WHERE h.parent=?\(continuation) ORDER BY h.name DESC, e.id DESC LIMIT 501
            """, integers: integers, blobs: blobs) { st in
            scanned += 1
            guard scanned <= Self.limit else { return }
            last = TrashBrowserCursor(bucket: data(st, 0), edgeID: sqlite3_column_int64(st, 6))
            guard let bucket = String(data: data(st, 0), encoding: .utf8), Self.validBucket(bucket),
                  let raw = String(data: data(st, 2), encoding: .utf8),
                  let parsed = Self.parse(raw),
                  parsed.inode == sqlite3_column_int64(st, 3) else { unsupported += 1; return }
            let kind = sqlite3_column_int(st, 4)
            guard [1, 2, 3].contains(kind) else { unsupported += 1; return }
            result.append(TrashBrowserItem(bucket: bucket, bucketInode: sqlite3_column_int64(st, 1),
                trashName: raw, inode: parsed.inode, kind: kind, size: max(0, sqlite3_column_int64(st, 5)),
                originalParent: parsed.parent, name: parsed.name, parentPath: try parentPath(parsed.parent),
                truncated: raw.utf8.count == 255))
        }
        return TrashBrowserListing(items: result, volumeID: uuid, limited: scanned > Self.limit, unsupported: unsupported, next: scanned > Self.limit ? last : nil)
    }

    func contains(_ item: TrashBrowserItem) throws -> Bool {
        var found = false
        try rows("""
            SELECT e.inode, e.type FROM jfs_edge h JOIN jfs_edge e ON e.parent=h.inode
            WHERE h.parent=? AND h.inode=? AND h.name=? AND e.name=?
            """, integers: [Self.trashInode, item.bucketInode], names: [item.bucket, item.trashName]) { st in
            found = sqlite3_column_int64(st, 0) == item.inode && sqlite3_column_int(st, 1) == item.kind
        }
        return found
    }

    private func parentPath(_ inode: Int64) throws -> String? {
        var current = inode, parts: [String] = [], seen: Set<Int64> = []
        while current != 1 {
            guard current > 0, current < Self.trashInode, seen.insert(current).inserted, parts.count < 256 else { return nil }
            var edges: [(Int64, String)] = []
            try rows("SELECT parent, name FROM jfs_edge WHERE inode=? AND type=2 LIMIT 2", integers: [current]) { st in
                if let name = String(data: data(st, 1), encoding: .utf8), Self.safeComponent(name) {
                    edges.append((sqlite3_column_int64(st, 0), name))
                }
            }
            guard edges.count == 1 else { return nil }
            current = edges[0].0; parts.append(edges[0].1)
        }
        return parts.reversed().joined(separator: "/")
    }

    static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    static func validBucket(_ name: String) -> Bool {
        guard name.utf8.count == 13 else { return false }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd-HH"; f.isLenient = false
        return f.date(from: name).map { f.string(from: $0) == name } ?? false
    }

    static func parse(_ raw: String) -> (parent: Int64, inode: Int64, name: String)? {
        let fields = raw.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, let parent = Int64(fields[0]), let inode = Int64(fields[1]),
              parent > 0, parent < trashInode, inode > 0, inode < trashInode,
              safeComponent(String(fields[2])) else { return nil }
        return (parent, inode, String(fields[2]))
    }

    private func data(_ st: OpaquePointer, _ column: Int32) -> Data {
        guard let pointer = sqlite3_column_blob(st, column) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(st, column)))
    }

    private func rows(_ sql: String, integers: [Int64] = [], blobs: [Data] = [], names: [String] = [],
                      visit: (OpaquePointer) throws -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let st = raw else {
            throw TrashBrowserError.message("The JuiceFS trash metadata could not be read.")
        }
        defer { sqlite3_finalize(st) }
        for (i, n) in integers.enumerated() { sqlite3_bind_int64(st, Int32(i + 1), n) }
        for (i, bytes) in (blobs + names.map { Data($0.utf8) }).enumerated() {
            let status = bytes.withUnsafeBytes { sqlite3_bind_blob(st, Int32(integers.count + i + 1), $0.baseAddress, Int32($0.count), transient) }
            guard status == SQLITE_OK else { throw TrashBrowserError.message("The trash lookup could not be prepared.") }
        }
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: try visit(st)
            case SQLITE_DONE: return
            default: throw TrashBrowserError.message("The JuiceFS trash metadata is busy or unavailable.")
            }
        }
    }
}
