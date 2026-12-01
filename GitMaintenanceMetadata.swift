import Foundation
import SQLite3
import Darwin

/// Repository discovery reads the local metadata index, never enumerates the mounted tree.
enum GitMaintenanceMetadata {
    struct Scan {
        let paths: [String]
        let mount: String
        let volumeID: String
        let subdir: [String]

        func verifyMount() throws {
            try GitMaintenanceMetadata.verifyMount(mount, volumeID: volumeID, subdir: subdir)
        }
    }

    private struct Format: Decodable { let UUID: String }
    private struct MountedConfig: Decodable {
        struct MetaConfig: Decodable { let Subdir: String? }
        let Format: GitMaintenanceMetadata.Format
        let Subdir: String?
        let Meta: MetaConfig?
    }

    static func repositories(settings: MountSettings) throws -> Scan {
        let mount = try BadgeMetadata.lexicalPath(settings.mountPoint)
        guard mount != "/", settings.metaURL.hasPrefix("sqlite3://"),
              let raw = String(settings.metaURL.dropFirst(10).split(separator: "?", maxSplits: 1).first ?? "").removingPercentEncoding
        else { throw DriveError("Git discovery requires local SQLite metadata.") }
        let path = try BadgeMetadata.localPath(raw, outside: mount)
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db); throw DriveError("Could not read the drive's repository metadata.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        func rows(_ sql: String, integer: Int64? = nil, visit: (OpaquePointer) throws -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw DriveError("The repository metadata could not be queried.")
            }
            defer { sqlite3_finalize(statement) }
            if let integer { sqlite3_bind_int64(statement, 1, integer) }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: try visit(statement)
                case SQLITE_DONE: return
                default: throw DriveError("The repository metadata could not be read.")
                }
            }
        }
        try rows("BEGIN") { _ in }
        let subdir = settings.get("subdir").split(separator: "/").map(String.init)
        guard subdir.allSatisfy(validName), !subdir.contains(".trash"), !subdir.contains(".git") else { throw DriveError("Invalid mounted subfolder.") }
        var volumeID: String?
        try rows("SELECT json_extract(value, '$.UUID') FROM jfs_setting WHERE name='format'") { st in
            volumeID = string(st, 0)
        }
        guard let volumeID, UUID(uuidString: volumeID) != nil else {
            throw DriveError("The metadata volume identity is invalid.")
        }
        try verifyMount(mount, volumeID: volumeID, subdir: subdir)
        var root: Int64 = 1
        for name in subdir {
            var child: Int64?
            try rows("SELECT inode,name FROM jfs_edge WHERE parent=\(root) AND type=2") { st in
                if string(st, 1) == name { child = sqlite3_column_int64(st, 0) }
            }
            guard let child else { throw DriveError("The mounted subfolder was not found in metadata.") }
            root = child
        }
        var parents = Set<Int64>()
        try rows("SELECT parent FROM jfs_edge WHERE name=x'2e676974' AND type=2") { parents.insert(sqlite3_column_int64($0, 0)) }
        var paths = Set<String>()
        for parent in parents {
            var inode = parent, parts: [String] = [], seen = Set<Int64>()
            while inode != root && inode != 1 && parts.count < 256 && seen.insert(inode).inserted {
                var edges: [(Int64, String)] = []
                try rows("SELECT parent,name FROM jfs_edge WHERE inode=? AND type=2", integer: inode) { st in
                    if let name = string(st, 1), validName(name) { edges.append((sqlite3_column_int64(st, 0), name)) }
                }
                guard edges.count == 1, let edge = edges.first, edge.1 != ".trash", edge.1 != ".git" else { break }
                parts.insert(edge.1, at: 0); inode = edge.0
            }
            if inode == root { paths.insert(mount + (parts.isEmpty ? "" : "/" + parts.joined(separator: "/"))) }
        }
        return Scan(paths: paths.sorted(), mount: mount, volumeID: volumeID, subdir: subdir)
    }

    /// Open each component without following links; decode only volume identity and scope.
    private static func verifyMount(_ mount: String, volumeID: String, subdir: [String]) throws {
        try requireMounted(mount)
        var root = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw DriveError("Could not open the mounted drive identity.") }
        defer { close(root) }
        for part in mount.split(separator: "/") {
            let next = openat(root, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard next >= 0 else { throw DriveError("The mounted drive path is unavailable or contains a symlink.") }
            close(root); root = next
        }
        var fs = statfs()
        guard fstatfs(root, &fs) == 0,
              withUnsafeBytes(of: fs.f_mntonname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == mount,
              withUnsafeBytes(of: fs.f_mntfromname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }).hasPrefix("JuiceFS:") else {
            throw DriveError("The configured JuiceFS drive is unavailable.")
        }
        let descriptor = openat(root, ".config", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw DriveError("Could not read the mounted drive identity.") }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw DriveError("The mounted drive identity is invalid.")
        }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw DriveError("Could not read the mounted drive identity.")
            }
            if count == 0 { break }
            guard data.count + count <= 1024 * 1024 else { throw DriveError("The mounted drive identity is too large.") }
            data.append(contentsOf: buffer.prefix(count))
        }
        let config: MountedConfig
        do { config = try JSONDecoder().decode(MountedConfig.self, from: data) }
        catch { throw DriveError("The mounted drive identity is invalid.") }
        let mountedScopes = [config.Subdir, config.Meta?.Subdir].compactMap { $0 }
        let scopes = mountedScopes.isEmpty ? [""] : mountedScopes
        guard config.Format.UUID == volumeID, scopes.allSatisfy({ scope in
            let parts = scope.split(separator: "/").map(String.init)
            return parts.allSatisfy(validName) && parts == subdir
        }) else {
            throw DriveError("The mounted volume or subfolder differs from the saved metadata. Reload settings first.")
        }
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") && !name.contains("\n") && !name.contains("\r")
    }

    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return String(data: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))), encoding: .utf8)
    }

    static func validate(_ path: String, mount: String, git: GitMaintenanceGit) throws {
        guard path == mount || path.hasPrefix(mount + "/"), !path.contains("\0"),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path else {
            throw DriveError("Repository paths must stay on the drive without symlinks.")
        }
        try requireMounted(mount, path: path)
        for suffix in [".git", ".git/config", ".git/objects", ".git/refs"] {
            let item = path + "/" + suffix
            var info = stat()
            guard lstat(item, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
                  URL(fileURLWithPath: item).resolvingSymlinksInPath().path == item,
                  info.st_mode & S_IFMT == (suffix == ".git/config" ? S_IFREG : S_IFDIR) else {
                throw DriveError("Only standalone repositories with ordinary .git directories are supported.")
            }
        }
        let result = try git.run(["-C", path, "rev-parse", "--show-toplevel", "--absolute-git-dir", "--git-common-dir"])
            .split(separator: "\n").map(String.init)
        guard result.count == 3, result[0] == path, result[1] == path + "/.git",
              (result[2] == path + "/.git" || result[2] == ".git") else {
            throw DriveError("The repository redirects Git to another worktree or directory.")
        }
    }

    static func requireMounted(_ mount: String, path: String? = nil) throws {
        var fs = statfs()
        guard statfs(path ?? mount, &fs) == 0,
              withUnsafeBytes(of: fs.f_mntonname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == mount,
              withUnsafeBytes(of: fs.f_mntfromname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }).hasPrefix("JuiceFS:")
        else { throw DriveError("The configured JuiceFS drive is unavailable.") }
    }
}
