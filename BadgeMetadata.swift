import Foundation
import SQLite3
import Darwin

/// JuiceFS SQL schema: https://github.com/juicedata/juicefs/blob/46af7afa9f81/pkg/meta/sql.go
/// Only opened on the badge service's serial worker; no JuiceFS API or mount access.
final class BadgeMetadata {
    enum Failure: LocalizedError {
        case unavailable, invalid
        var errorDescription: String? {
            switch self {
            case .unavailable: return "The local upload metadata could not be read."
            case .invalid: return "The local upload metadata has an unsupported format."
            }
        }
    }

    struct Format: Decodable {
        let UUID: String
        let BlockSize: UInt32
    }
    struct Edge { let parent: Int64; let name: String; let type: Int32 }
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); db = nil
            throw Failure.unavailable
        }
        sqlite3_busy_timeout(db, 1000)
        // A consistent SQLite snapshot, with no schema changes or database writes.
        do { try rows("BEGIN") { _ in } }
        catch { sqlite3_close(db); db = nil; throw error }
    }

    deinit { sqlite3_close(db) }

    func format() throws -> Format {
        var result: Format?
        try rows("SELECT value FROM jfs_setting WHERE name = 'format'") { statement in
            result = try JSONDecoder().decode(Format.self, from: blob(statement, 0))
        }
        guard let result, Foundation.UUID(uuidString: result.UUID) != nil,
              result.BlockSize > 0, result.BlockSize <= 16_384 else { throw Failure.invalid }
        return result
    }

    func edges(of inode: Int64) throws -> [Edge] {
        var result: [Edge] = []
        try rows("SELECT parent, name, type FROM jfs_edge WHERE inode = ?", integer: inode) { statement in
            guard let name = String(data: blob(statement, 1), encoding: .utf8),
                  !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw Failure.invalid
            }
            result.append(Edge(parent: sqlite3_column_int64(statement, 0), name: name,
                               type: sqlite3_column_int(statement, 2)))
        }
        return result
    }

    func child(parent: Int64, name: String) throws -> Int64 {
        var result: Int64?
        try rows("SELECT inode, type FROM jfs_edge WHERE parent = ? AND name = ?",
                 integer: parent, name: name) { statement in
            guard sqlite3_column_int(statement, 1) == 2 else { throw Failure.invalid }
            result = sqlite3_column_int64(statement, 0)
        }
        guard let result else { throw Failure.unavailable }
        return result
    }

    /// Optional file hint lookup: removed files and non-file FSEvents hints are normal misses.
    func fileInode(path: String, root: Int64) throws -> Int64? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.count <= 256,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { return nil }
        var parent = root
        for (index, component) in components.enumerated() {
            var inode: Int64?
            try rows("SELECT inode, type FROM jfs_edge WHERE parent = ? AND name = ?",
                     integer: parent, name: component) { statement in
                let expected: Int32 = index == components.count - 1 ? 1 : 2
                if sqlite3_column_int(statement, 1) == expected { inode = sqlite3_column_int64(statement, 0) }
            }
            guard let inode else { return nil }
            parent = inode
        }
        return parent
    }

    func chunks(inodes: Set<Int64>?, visit: (Int64, Data) throws -> Void) throws {
        if let inodes {
            for inode in inodes {
                try rows("SELECT inode, slices FROM jfs_chunk WHERE inode = ?", integer: inode) { statement in
                    try visit(sqlite3_column_int64(statement, 0), blob(statement, 1))
                }
            }
        } else {
            try rows("SELECT inode, slices FROM jfs_chunk") { statement in
                try visit(sqlite3_column_int64(statement, 0), blob(statement, 1))
            }
        }
    }

    /// v1.4 writes start at refs=1; copy/clone adds refs. Counts include stale records,
    /// so refs>1 requests complete owner discovery rather than assuming a file count.
    func sharedSlices(_ ids: Set<UInt64>) throws -> Set<UInt64> {
        var shared: Set<UInt64> = []
        for id in ids {
            try rows("SELECT refs FROM jfs_chunk_ref WHERE chunkid = ?", integer: Int64(bitPattern: id)) { statement in
                if sqlite3_column_int64(statement, 0) > 1 { shared.insert(id) }
            }
        }
        return shared
    }

    /// Cheap metadata revision, captured before opening a read snapshot. Upload queue drainage
    /// alone does not change it; shared slices rescan when DB/WAL metadata changes.
    static func revision(path: String, outside mount: String) throws -> [String] {
        var result: [String] = []
        for suffix in ["", "-wal"] {
            let local = try localPath(path + suffix, outside: mount)
            var info = stat()
            if lstat(local, &info) != 0 {
                guard suffix == "-wal", errno == ENOENT else { throw Failure.unavailable }
                result.append("missing"); continue
            }
            result += [String(info.st_ino), String(info.st_size), String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec)]
        }
        return result
    }

    /// Pure string handling only. Reject .. before IO rather than collapsing across symlinks.
    static func lexicalPath(_ input: String) throws -> String {
        let expanded: String
        if input == "~" || input.hasPrefix("~/") { expanded = NSHomeDirectory() + String(input.dropFirst()) }
        else { expanded = input }
        let components = expanded.split(separator: "/").filter { $0 != "." }
        guard expanded.hasPrefix("/"), !expanded.contains("\0"), !components.contains("..") else { throw Failure.invalid }
        return "/" + components.joined(separator: "/")
    }

    /// Resolve local symlinks one prefix at a time. Never stat/read a prefix inside the mount.
    /// A missing suffix is allowed (SQLite and the cache enumerator handle its absence).
    static func localPath(_ input: String, outside mount: String) throws -> String {
        var pending = try lexicalPath(input).split(separator: "/").map(String.init)
        var resolved = ""
        var links = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            let next = resolved + "/" + component
            guard next != mount, !next.hasPrefix(mount + "/") else { throw Failure.invalid }
            var info = stat()
            if lstat(next, &info) != 0 {
                guard errno == ENOENT else { throw Failure.unavailable }
                return ([next] + pending).joined(separator: "/")
            }
            if info.st_mode & S_IFMT == S_IFLNK {
                links += 1
                guard links <= 40 else { throw Failure.invalid }
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                let size = readlink(next, &buffer, buffer.count - 1)
                guard size >= 0, size < buffer.count - 1 else { throw Failure.unavailable }
                let target = String(decoding: buffer.prefix(size).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                let absolute = target.hasPrefix("/") ? target : resolved + "/" + target
                let replacement = try lexicalPath(absolute)
                pending = replacement.split(separator: "/").map(String.init) + pending
                resolved = ""
            } else { resolved = next }
        }
        return resolved.isEmpty ? "/" : resolved
    }

    private func blob(_ statement: OpaquePointer, _ column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard let bytes = sqlite3_column_blob(statement, column), count > 0 else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    private func rows(_ sql: String, integer: Int64? = nil, name: String? = nil,
                      visit: (OpaquePointer) throws -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else {
            throw Failure.unavailable
        }
        defer { sqlite3_finalize(statement) }
        if let integer, sqlite3_bind_int64(statement, 1, integer) != SQLITE_OK { throw Failure.unavailable }
        if let name {
            let data = Data(name.utf8)
            let status = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            guard status == SQLITE_OK else { throw Failure.unavailable }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try visit(statement)
            case SQLITE_DONE: return
            default: throw Failure.unavailable
            }
        }
    }
}
