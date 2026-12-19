import Foundation
import Darwin

/// File operations for juice ignore. An ignored folder becomes a link on the drive that points to a
/// mirror on this Mac at the same relative path, so tools that walk up from the real path (Node's
/// resolver in a monorepo, for example) still find the parent project's mirrored folders.
///
/// Contents are re-downloadable by definition, so the copy on the drive is deleted after a move
/// (it goes to JuiceFS trash). With writeback and an upload delay, blocks deleted before the delay
/// ends are never uploaded.
struct JuiceIgnoreStore: Sendable {
    enum Failure: LocalizedError {
        case busy, needsSpace(UInt64), unsafe(String)
        var errorDescription: String? {
            switch self {
            case .busy: return "Still changing. JuiceBar tries again when it is quiet."
            case .needsSpace(let n): return "Needs \(bytes(Double(n))) free on this Mac."
            case .unsafe(let s): return s
            }
        }
    }
    enum State: Equatable { case linked, foreignLink, folder, missing, other }

    static let defaultRoot = NSHomeDirectory() + "/Library/Application Support/JuiceBar/Ignored"
    /// Free space left on this Mac after a move.
    static let reserve: UInt64 = 3 * 1_073_741_824

    let mount: String
    let root: String
    init(mount: String, root: String = JuiceIgnoreStore.defaultRoot) {
        self.mount = URL(fileURLWithPath: mount).standardizedFileURL.path
        self.root = URL(fileURLWithPath: root).standardizedFileURL.path
    }

    private static let fm = FileManager.default
    private static func fail(_ s: String) throws -> Never { throw Failure.unsafe(s) }
    static func exists(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 }
    static func isLink(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 && (s.st_mode & S_IFMT) == S_IFLNK }
    static func isFolder(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 && (s.st_mode & S_IFMT) == S_IFDIR }

    func path(_ relative: String) -> String { mount + "/" + relative }
    func mirror(_ relative: String) -> String { root + "/" + relative }
    func relative(_ absolute: String) -> String? {
        absolute.hasPrefix(mount + "/") ? String(absolute.dropFirst(mount.count + 1)) : nil
    }

    /// The configured path is a mount point right now.
    func mounted() -> Bool {
        var s = statfs()
        guard statfs(mount, &s) == 0 else { return false }
        let on = withUnsafeBytes(of: s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return on == mount
    }

    func state(_ relative: String) -> State {
        let p = path(relative)
        if Self.isLink(p) { return (try? Self.fm.destinationOfSymbolicLink(atPath: p)) == mirror(relative) ? .linked : .foreignLink }
        if Self.isFolder(p) { return .folder }
        return Self.exists(p) ? .other : .missing
    }

    /// Prepares the local root once: a real folder outside the drive, left out of Time Machine.
    func prepare() throws {
        guard root != mount, !root.hasPrefix(mount + "/") else { try Self.fail("Local storage must be outside JuiceFS.") }
        for sub in [root, root + "/.incoming", root + "/.discard"] {
            try Self.fm.createDirectory(atPath: sub, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        guard URL(fileURLWithPath: root).resolvingSymlinksInPath().path == root else {
            try Self.fail("Local storage path contains a symbolic link.")
        }
        var url = URL(fileURLWithPath: root)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Size, entry count and a cheap fingerprint of a tree, never following links.
    struct Tree: Equatable { var files = 0; var bytes: UInt64 = 0; var newest: Double = 0 }
    static func tree(_ root: String) throws -> Tree {
        var t = Tree()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var failure: Error?
        guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys, options: [],
                                    errorHandler: { _, err in failure = err; return false }) else { try fail("Could not list \(root).") }
        for case let url as URL in e {
            let v = try url.resourceValues(forKeys: Set(keys))
            t.files += 1
            if v.isSymbolicLink == true { e.skipDescendants(); continue }
            if v.isRegularFile == true { t.bytes += UInt64(v.fileSize ?? 0) }
            t.newest = max(t.newest, v.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        if let failure { throw failure }
        return t
    }

    static func freeSpace(_ path: String) -> UInt64 {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return UInt64(max(0, v?.volumeAvailableCapacityForImportantUsage ?? 0))
    }

    /// Moves a folder aside on this Mac and deletes it in the background.
    func discardLocal(_ absolute: String) {
        guard Self.exists(absolute), absolute.hasPrefix(root + "/") else { return }
        let target = root + "/.discard/" + UUID().uuidString
        guard rename(absolute, target) == 0 else { return }
        DispatchQueue.global(qos: .background).async { try? FileManager.default.removeItem(atPath: target) }
    }

    /// Deleting a large tree on the drive takes minutes, so it never blocks the engine.
    /// The `.juiceignore-` name keeps the engine from reacting to it; a later scan finishes leftovers.
    static let deleter = DispatchQueue(label: "juicebar.juiceignore.delete", qos: .background)
    static func deleteInBackground(_ path: String) {
        deleter.async { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Clears out deletions an earlier run did not finish.
    func sweep() {
        for name in (try? Self.fm.contentsOfDirectory(atPath: root + "/.discard")) ?? [] {
            try? Self.fm.removeItem(atPath: root + "/.discard/" + name)
        }
        for name in (try? Self.fm.contentsOfDirectory(atPath: root + "/.incoming")) ?? [] {
            try? Self.fm.removeItem(atPath: root + "/.incoming/" + name)
        }
    }

    /// Swaps two sibling names in one step (macFUSE and APFS support this).
    static func exchange(_ a: String, _ b: String) throws {
        guard (a as NSString).deletingLastPathComponent == (b as NSString).deletingLastPathComponent else { try fail("Exchange needs siblings.") }
        guard renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 else {
            try fail("Could not swap \((a as NSString).lastPathComponent): \(String(cString: strerror(errno))).")
        }
    }

    private func stagedLink(for relative: String) throws -> String {
        let p = path(relative)
        let temp = (p as NSString).deletingLastPathComponent + "/.juiceignore-" + UUID().uuidString
        guard symlink(mirror(relative), temp) == 0 else { try Self.fail("Could not create a link: \(String(cString: strerror(errno))).") }
        return temp
    }

    private func freshMirror(_ relative: String) throws {
        let m = mirror(relative)
        discardLocal(m)
        try Self.fm.createDirectory(atPath: m, withIntermediateDirectories: true, attributes: nil)
    }

    /// A folder a tool has just created and not yet filled: swap in a link to an empty mirror.
    /// Returns false (and leaves everything as it was) when the folder filled up meanwhile.
    func swapEmpty(_ relative: String) throws -> Bool {
        let p = path(relative)
        guard Self.isFolder(p), (try Self.fm.contentsOfDirectory(atPath: p)).isEmpty else { return false }
        try prepare()
        try freshMirror(relative)
        let temp = try stagedLink(for: relative)
        do { try Self.exchange(p, temp) } catch { unlink(temp); throw error }
        // `temp` now holds the original folder. Something may have landed in it just before the swap.
        if rmdir(temp) != 0 {
            try? Self.exchange(p, temp)
            unlink(temp)
            return false
        }
        return true
    }

    /// Copies a filled folder to this Mac, swaps in the link and deletes the drive copy.
    /// Throws `.busy` when the folder changed during the copy; nothing is changed then.
    func moveOut(_ relative: String) throws {
        let p = path(relative)
        guard Self.isFolder(p) else { return }
        try prepare()
        let before = try Self.tree(p)
        guard Self.freeSpace(root) > before.bytes + Self.reserve else { throw Failure.needsSpace(before.bytes + Self.reserve) }
        let incoming = root + "/.incoming/" + UUID().uuidString
        do {
            try Self.fm.copyItem(atPath: p, toPath: incoming)
            guard try Self.tree(p) == before else { throw Failure.busy }
            try fixLinks(in: incoming, logical: p)
            let m = mirror(relative)
            discardLocal(m)
            try Self.fm.createDirectory(atPath: (m as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: nil)
            guard rename(incoming, m) == 0 else { try Self.fail("Could not place the local copy: \(String(cString: strerror(errno))).") }
        } catch {
            try? Self.fm.removeItem(atPath: incoming)
            throw error
        }
        let temp = try stagedLink(for: relative)
        do { try Self.exchange(p, temp) } catch { unlink(temp); throw error }
        Self.deleteInBackground(temp)
    }

    /// Deletes a folder's drive contents without copying them (for when this Mac is short of space).
    func discard(_ relative: String) throws {
        let p = path(relative)
        guard Self.isFolder(p) else { return }
        try prepare()
        try freshMirror(relative)
        let temp = try stagedLink(for: relative)
        do { try Self.exchange(p, temp) } catch { unlink(temp); throw error }
        Self.deleteInBackground(temp)
    }

    /// Puts the contents back on the drive as a real folder and removes the local mirror.
    func bringBack(_ relative: String) throws {
        let p = path(relative)
        guard state(relative) == .linked else { try Self.fail("Only JuiceBar's own link can be brought back.") }
        let staging = (p as NSString).deletingLastPathComponent + "/.juiceignore-" + UUID().uuidString
        do { try Self.fm.copyItem(atPath: mirror(relative), toPath: staging) }
        catch { try? Self.fm.removeItem(atPath: staging); throw error }
        try Self.exchange(staging, p)
        unlink(staging)
        discardLocal(mirror(relative))
    }

    /// Relative links that leave the folder would resolve inside the mirror tree, so they get the
    /// absolute drive path instead (npm workspaces link `node_modules/a -> ../packages/a`).
    func fixLinks(in folder: String, logical: String) throws {
        guard let e = Self.fm.enumerator(atPath: folder) else { return }
        while let rel = e.nextObject() as? String {
            let full = folder + "/" + rel
            guard Self.isLink(full), let target = try? Self.fm.destinationOfSymbolicLink(atPath: full),
                  let fixed = JuiceIgnoreLinks.rewrite(target: target, linkPath: rel, logical: logical) else { continue }
            let temp = (full as NSString).deletingLastPathComponent + "/.juiceignore-link-" + UUID().uuidString
            guard symlink(fixed, temp) == 0 else { continue }
            if rename(temp, full) != 0 { unlink(temp) }
        }
    }

    /// Mirrors whose link is gone (project deleted or moved) are deleted. Returns how many.
    @discardableResult
    func pruneOrphans(keeping linked: Set<String>) -> Int {
        // An unmounted drive shows no links at all; never prune then.
        guard mounted() else { return 0 }
        var removed = 0
        func walk(_ rel: String) {
            let dir = rel.isEmpty ? root : root + "/" + rel
            for name in (try? Self.fm.contentsOfDirectory(atPath: dir)) ?? [] where !(rel.isEmpty && name.hasPrefix(".")) {
                let child = rel.isEmpty ? name : rel + "/" + name
                if linked.contains(child) { continue }
                if linked.contains(where: { $0.hasPrefix(child + "/") }) { walk(child); continue }
                // Not on a path to any linked mirror: only delete it once the drive has no link for it either.
                if state(child) != .linked { discardLocal(root + "/" + child); removed += 1 }
            }
        }
        walk("")
        return removed
    }
}
