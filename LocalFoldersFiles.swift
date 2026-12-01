import Foundation
import Darwin

/// Filesystem primitives intentionally never remove directory contents.
enum LocalFoldersFiles {
    enum Failure: LocalizedError {
        case unsafe(String)
        var errorDescription: String? { if case let .unsafe(message) = self { return message }; return nil }
    }
    struct Item: Equatable {
        let type: String
        let size: UInt64
        let modified: Date?
        let link: String?
    }
    static let fm = FileManager.default
    static func fail(_ message: String) throws -> Never { throw Failure.unsafe(message) }
    static func exists(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 }
    static func isLink(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 && (s.st_mode & S_IFMT) == S_IFLNK }
    static func inside(_ path: String, _ parent: String) -> Bool { path.hasPrefix(parent + "/") }

    static func directory(_ path: String) throws {
        guard !isLink(path), (try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory else {
            try fail("Expected a real directory: \(path)")
        }
        guard URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path else {
            try fail("A parent directory is a symbolic link: \(path)")
        }
    }
    struct Identity: Codable, Equatable {
        let device: Int32
        let inode: UInt64
        init(_ value: stat) { device = value.st_dev; inode = value.st_ino }
    }
    static func identity(_ path: String) -> Identity? {
        var value = stat()
        return lstat(path, &value) == 0 ? Identity(value) : nil
    }

    /// macFUSE supports exchanging two existing names. Both objects survive a
    /// concurrent replacement or an interruption, including the displaced object.
    static func exchange(_ a: String, _ b: String, expecting left: Identity, and right: Identity) throws {
        let parent = (a as NSString).deletingLastPathComponent
        guard parent == (b as NSString).deletingLastPathComponent else { try fail("Exchange requires sibling paths.") }
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { try fail("Project directory is unavailable.") }
        defer { close(fd) }
        let first = (a as NSString).lastPathComponent, second = (b as NSString).lastPathComponent
        func item(_ name: String) -> Identity? {
            var value = stat()
            return fstatat(fd, name, &value, AT_SYMLINK_NOFOLLOW) == 0 ? Identity(value) : nil
        }
        guard item(first) == left, item(second) == right else { try fail("A folder changed before publication. All copies were retained.") }
        guard renameatx_np(fd, first, fd, second, UInt32(RENAME_SWAP)) == 0 else {
            try fail("Folder exchange failed: \(String(cString: strerror(errno))). All copies were retained.")
        }
        guard item(first) == right, item(second) == left else { try fail("A folder changed during publication. Inspect both retained paths.") }
    }
    static func link(_ target: String, at source: String) throws {
        guard symlink(target, source) == 0 else { try fail("Could not create link at \(source): \(String(cString: strerror(errno))).") }
    }
    static func tree(_ root: String) throws -> [String: Item] {
        try directory(root)
        var result: [String: Item] = [:]
        func walk(_ directory: String, _ prefix: String) throws {
            for name in try fm.contentsOfDirectory(atPath: directory) {
                let path = directory + "/" + name
                let relative = prefix + name
                let a = try fm.attributesOfItem(atPath: path)
                let type = a[.type] as? FileAttributeType
                let link = type == .typeSymbolicLink ? try fm.destinationOfSymbolicLink(atPath: path) : nil
                guard type == .typeDirectory || type == .typeRegular || type == .typeSymbolicLink else {
                    try fail("Special file cannot be relocated: \(relative)")
                }
                if let link {
                    let resolved = URL(fileURLWithPath: link.hasPrefix("/") ? link : directory + "/" + link).standardizedFileURL.path
                    guard !link.hasPrefix("/"), inside(resolved, root) else {
                        try fail("\(relative) links outside this folder. Recreate this tool folder locally instead.")
                    }
                }
                result[relative] = Item(type: type!.rawValue,
                    size: type == .typeDirectory ? 0 : (a[.size] as? NSNumber)?.uint64Value ?? 0,
                    modified: type == .typeRegular ? a[.modificationDate] as? Date : nil, link: link)
                if type == .typeDirectory { try walk(path, relative + "/") }
            }
        }
        try walk(root, "")
        return result
    }
    static func copyVerified(_ source: String, _ destination: String) throws {
        let before = try tree(source)
        guard !exists(destination) else { try fail("Destination already exists: \(destination)") }
        try fm.copyItem(atPath: source, toPath: destination)
        let copied = try tree(destination)
        guard before == copied else { try fail("Folder changed or copy metadata differed. All copies were retained.") }
        for (relative, item) in before where item.type == FileAttributeType.typeRegular.rawValue {
            let left = try FileHandle(forReadingFrom: URL(fileURLWithPath: source + "/" + relative))
            defer { try? left.close() }
            let right = try FileHandle(forReadingFrom: URL(fileURLWithPath: destination + "/" + relative))
            defer { try? right.close() }
            while true {
                let a = try left.read(upToCount: 1024 * 1024) ?? Data()
                let b = try right.read(upToCount: 1024 * 1024) ?? Data()
                guard a == b else { try fail("Copy differs at \(relative). All copies were retained.") }
                if a.isEmpty { break }
            }
        }
        guard before == (try tree(source)), copied == (try tree(destination)) else {
            try fail("Files changed during the copy. Stop tools using the folder and retry after reviewing recovery files.")
        }
    }
    static func size(_ root: String) throws -> UInt64 {
        // Unlike migration validation, size listing allows external symlinks but never follows them.
        var traversalError: Error?
        guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [], errorHandler: { _, error in traversalError = error; return false }) else {
            try fail("Could not list folder size: \(root)")
        }
        var total: UInt64 = 0
        for case let url as URL in e {
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            if v.isSymbolicLink == true { e.skipDescendants() }
            else if v.isRegularFile == true { total += UInt64(v.fileSize ?? 0) }
        }
        if let traversalError { throw traversalError }
        return total
    }
}
