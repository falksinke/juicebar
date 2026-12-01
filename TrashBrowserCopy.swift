import Foundation
import Darwin

/// Recovery always retains the trash source. Directories publish exclusively at creation;
/// incomplete directories are kept for the user rather than recursively deleting any content.
enum TrashBrowserCopy {
    static func run(source: Int32, name: String, before: stat, parent: Int32,
                    destinationName: String, destinationPath: String, depth: Int = 0) throws {
        guard depth < 256 else { throw TrashBrowserError.message("The folder is too deeply nested to recover safely.") }
        switch before.st_mode & S_IFMT {
        case S_IFREG:
            try regular(source: source, name: name, before: before, parent: parent, destinationName: destinationName)
        case S_IFDIR:
            let input = openat(source, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard input >= 0 else { throw system("Open deleted folder") }
            defer { close(input) }
            var opened = stat()
            guard fstat(input, &opened) == 0, unchanged(before, opened) else { throw changed() }
            guard mkdirat(parent, destinationName, 0o700) == 0 else { throw system("Create recovery folder") }
            do {
                let output = openat(parent, destinationName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard output >= 0 else { throw system("Open recovery folder") }
                defer { close(output) }
                var outputInfo = stat()
                guard fstat(output, &outputInfo) == 0, outputInfo.st_dev == opened.st_dev else {
                    throw TrashBrowserError.message("The recovery folder moved onto another filesystem.")
                }
                try contents(input: input, output: output, destinationPath: destinationPath, depth: depth)
                var after = stat(), named = stat()
                guard fstat(input, &after) == 0, unchanged(opened, after),
                      fstatat(source, name, &named, AT_SYMLINK_NOFOLLOW) == 0, unchanged(opened, named) else { throw changed() }
                guard fchmod(output, opened.st_mode & 0o777) == 0 else { throw system("Set recovered folder permissions") }
            } catch {
                throw TrashBrowserError.message("Recovery stopped. A partial folder remains at \(destinationPath). The original remains in trash. \(error.localizedDescription)")
            }
        case S_IFLNK:
            var target = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let length = readlinkat(source, name, &target, target.count - 1)
            guard length >= 0 else { throw system("Read deleted symbolic link") }
            guard length < target.count - 1 else { throw TrashBrowserError.message("The symbolic link target is too long.") }
            var after = stat()
            guard fstatat(source, name, &after, AT_SYMLINK_NOFOLLOW) == 0, unchanged(before, after) else { throw changed() }
            target[length] = 0
            guard symlinkat(&target, parent, destinationName) == 0 else { throw system("Recover symbolic link") }
        default:
            throw TrashBrowserError.message("This folder contains an unsupported file type.")
        }
    }

    private static func contents(input: Int32, output: Int32, destinationPath: String, depth: Int) throws {
        let duplicate = dup(input)
        guard duplicate >= 0 else { throw system("Read deleted folder") }
        guard let directory = fdopendir(duplicate) else { close(duplicate); throw system("Read deleted folder") }
        defer { closedir(directory) }
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw system("Read deleted folder") }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            guard let name else { throw TrashBrowserError.message("A filename is not valid UTF-8.") }
            if name == "." || name == ".." { continue }
            guard TrashBrowserMetadata.safeComponent(name) else { throw changed() }
            var child = stat()
            guard fstatat(input, name, &child, AT_SYMLINK_NOFOLLOW) == 0 else { throw system("Read deleted child") }
            var sourceInfo = stat()
            guard fstat(input, &sourceInfo) == 0, child.st_dev == sourceInfo.st_dev else {
                throw TrashBrowserError.message("Recovery will not cross into another filesystem.")
            }
            try run(source: input, name: name, before: child, parent: output,
                destinationName: name, destinationPath: destinationPath + "/" + name, depth: depth + 1)
        }
    }

    private static func regular(source: Int32, name: String, before: stat,
                                parent: Int32, destinationName: String) throws {
        let input = openat(source, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard input >= 0 else { throw system("Read deleted file") }
        defer { close(input) }
        var opened = stat()
        guard fstat(input, &opened) == 0, unchanged(before, opened), opened.st_mode & S_IFMT == S_IFREG else { throw changed() }
        var existing = stat()
        if fstatat(parent, destinationName, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            throw TrashBrowserError.message("A destination already exists. Choose a different name.")
        }
        guard errno == ENOENT else { throw system("Check destination") }
        let temporary = ".juicebar-recovery-" + UUID().uuidString
        let output = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw system("Create recovery file") }
        defer {
            // Never remove the published destination, even when later recovery work fails.
            var held = stat(), named = stat()
            if fstat(output, &held) == 0, fstatat(parent, temporary, &named, AT_SYMLINK_NOFOLLOW) == 0,
               held.st_dev == named.st_dev, held.st_ino == named.st_ino { _ = unlinkat(parent, temporary, 0) }
            close(output)
        }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024), count: Int64 = 0
        while true {
            let n = read(input, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue }; throw system("Read deleted file") }
            if n == 0 { break }
            count += Int64(n)
            guard count <= opened.st_size else { throw changed() }
            try buffer.withUnsafeBytes { bytes in
                var offset = 0
                while offset < n {
                    let written = write(output, bytes.baseAddress!.advanced(by: offset), n - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw system("Write recovery file") }
                    offset += written
                }
            }
        }
        var after = stat(), named = stat(), staged = stat(), stagedName = stat()
        guard fstat(input, &after) == 0, unchanged(opened, after), count == opened.st_size,
              fstatat(source, name, &named, AT_SYMLINK_NOFOLLOW) == 0, unchanged(opened, named),
              fstat(output, &staged) == 0, staged.st_size == count,
              fstatat(parent, temporary, &stagedName, AT_SYMLINK_NOFOLLOW) == 0,
              staged.st_ino == stagedName.st_ino, staged.st_dev == stagedName.st_dev else { throw changed() }
        guard fchmod(output, opened.st_mode & 0o777) == 0, fsync(output) == 0 else { throw system("Finish recovery file") }
        // Unlike RENAME_EXCL, atomic no-clobber hard-link creation is supported by this macFUSE mount.
        guard linkat(parent, temporary, parent, destinationName, 0) == 0 else { throw system("Publish recovery copy") }
    }

    private static func unchanged(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_mode == rhs.st_mode && lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }
    private static func changed() -> TrashBrowserError { .message("The deleted item changed while copying.") }
    private static func system(_ operation: String) -> TrashBrowserError { .system(operation, errno) }
}
