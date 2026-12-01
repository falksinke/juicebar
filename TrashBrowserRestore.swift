import Foundation
import Darwin

/// Filesystem operations use pinned directory descriptors, never shell commands or recursive moves.
/// Exclusive rename or exclusive copy publication never replaces an existing destination.
enum TrashBrowserRestore {
    enum Outcome: Equatable, Sendable { case moved, copied }
    static func run(item: TrashBrowserItem, destination: String, meta: String,
                    mount: String, volumeID: String, copy: Bool = false) throws -> Outcome {
        // Release the SQLite read snapshot before asking the mounted client to mutate metadata.
        do {
            let metadata = try TrashBrowserMetadata(meta: meta, mount: mount)
            guard try metadata.volumeID() == volumeID, try metadata.contains(item) else {
                throw TrashBrowserError.message("This trash entry changed or expired. Refresh the list.")
            }
        }
        let rootPath = try BadgeMetadata.lexicalPath(mount)
        let target = try BadgeMetadata.lexicalPath(destination)
        guard rootPath != "/", target.hasPrefix(rootPath + "/") else {
            throw TrashBrowserError.message("Choose a destination inside this JuiceFS volume.")
        }
        let relative = String(target.dropFirst(rootPath.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard let filename = components.last,
              components.allSatisfy(TrashBrowserMetadata.safeComponent),
              ![".trash", ".config", ".stats", ".accesslog", ".control"].contains(components[0]) else {
            throw TrashBrowserError.message("Choose a normal file or folder location outside .trash.")
        }
        let root = try openDirectory(rootPath, from: AT_FDCWD)
        defer { close(root) }
        try verifyVolume(root, uuid: volumeID)
        var rootInfo = stat()
        guard fstat(root, &rootInfo) == 0 else { throw system("Read mount identity") }
        let source = try openDirectory(".trash/" + item.bucket, from: root)
        defer { close(source) }
        var sourceInfo = stat()
        guard fstat(source, &sourceInfo) == 0,
              sourceInfo.st_dev == rootInfo.st_dev,
              UInt64(sourceInfo.st_ino) == UInt64(item.bucketInode) else {
            throw TrashBrowserError.message("The trash bucket changed. Refresh the list.")
        }
        let parent = try openDirectory(components.dropLast().joined(separator: "/"), from: root)
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_dev == rootInfo.st_dev else {
            throw TrashBrowserError.message("The destination must remain on the same JuiceFS volume.")
        }
        let before = try sourceIdentity(source, item: item, device: rootInfo.st_dev)
        if copy {
            try TrashBrowserCopy.run(source: source, name: item.trashName, before: before,
                parent: parent, destinationName: filename, destinationPath: target)
            return .copied
        } else {
            // Recheck immediately before the exclusive move. Cleanup/expiry is a normal stale miss.
            _ = try sourceIdentity(source, item: item, device: rootInfo.st_dev)
            guard renameatx_np(source, item.trashName, parent, filename, UInt32(RENAME_EXCL)) == 0 else {
                throw system("Restore")
            }
            return .moved
        }
    }

    private static func sourceIdentity(_ source: Int32, item: TrashBrowserItem, device: dev_t) throws -> stat {
        var info = stat()
        let kind: mode_t = item.kind == 1 ? S_IFREG : item.kind == 2 ? S_IFDIR : S_IFLNK
        guard fstatat(source, item.trashName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw system("Read trash item") }
        guard info.st_dev == device, UInt64(info.st_ino) == UInt64(item.inode),
              info.st_mode & S_IFMT == kind,
              item.kind != 1 || info.st_size == item.size else {
            throw TrashBrowserError.message("This trash entry changed. Refresh before recovering it.")
        }
        return info
    }

    private static func openDirectory(_ path: String, from base: Int32) throws -> Int32 {
        var current = path.hasPrefix("/") ? open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC) : dup(base)
        guard current >= 0 else { throw system("Open folder") }
        do {
            for part in path.split(separator: "/") {
                guard TrashBrowserMetadata.safeComponent(String(part)) else { throw TrashBrowserError.message("The folder path is unsafe.") }
                let next = openat(current, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw system("Open folder without following links") }
                close(current); current = next
            }
            return current
        } catch { close(current); throw error }
    }

    static func validateMount(mount: String, volumeID: String) throws {
        let root = try openDirectory(BadgeMetadata.lexicalPath(mount), from: AT_FDCWD)
        defer { close(root) }
        try verifyVolume(root, uuid: volumeID)
    }

    private static func verifyVolume(_ root: Int32, uuid: String) throws {
        var info = stat()
        guard fstat(root, &info) == 0, info.st_ino == 1 else {
            throw TrashBrowserError.message("Restore requires the mounted volume root, not a subdirectory mount.")
        }
        let config = openat(root, ".config", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard config >= 0 else { throw system("Read mounted volume identity") }
        defer { close(config) }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(config, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue }; throw system("Read mounted volume identity") }
            if n == 0 { break }
            guard data.count + n <= 1024 * 1024 else { throw TrashBrowserError.message("The mount identity is invalid.") }
            data.append(contentsOf: buffer.prefix(n))
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let subdir = (object?["Subdir"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard subdir.isEmpty else {
            throw TrashBrowserError.message("Trash browsing is unavailable for subdirectory mounts. No volume-wide trash information is shown.")
        }
        guard let format = object?["Format"] as? [String: Any], format["UUID"] as? String == uuid else {
            throw TrashBrowserError.message("The mounted volume differs from the saved metadata. Reload settings first.")
        }
    }

    private static func system(_ operation: String) -> TrashBrowserError { .system(operation, errno) }
}
