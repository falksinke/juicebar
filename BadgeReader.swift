import Foundation

/// Resolves staged object keys entirely through local cache directories and read-only SQLite.
/// Cache layout: https://github.com/juicedata/juicefs/blob/46af7afa9f81/pkg/chunk/cached_store.go
/// Staging: https://github.com/juicedata/juicefs/blob/46af7afa9f81/pkg/chunk/disk_cache.go
/// Slice encoding: https://github.com/juicedata/juicefs/blob/46af7afa9f81/pkg/meta/slice.go
final class BadgeReader {
    let stagingRoots: [String]
    private(set) var stagedKeys = Set<String>()
    var stagedBlockCount: Int { stagedKeys.count }
    private(set) var unresolvedSliceCount = 0
    private let mountPath: String
    private let dbPath: String
    private let volumeID: String
    private let subdir: [String]
    private var owners: [UInt64: Set<Int64>] = [:]
    private var ownerRevision: [UInt64: [String]] = [:]
    private var cachedBlocks: [Block]?
    private var nextFullScanAfter: TimeInterval = 0

    private struct Block {
        let key: String
        let slice: UInt64
        let index: UInt32
        let size: UInt32
    }

    init(settings: MountSettings) throws {
        guard settings.metaURL.hasPrefix("sqlite3://") else { throw BadgeMetadata.Failure.invalid }
        let raw = String(settings.metaURL.dropFirst(10).split(separator: "?", maxSplits: 1).first ?? "")
        guard let decoded = raw.removingPercentEncoding, decoded.hasPrefix("/") else {
            throw BadgeMetadata.Failure.invalid
        }
        let mount = try BadgeMetadata.lexicalPath(settings.mountPoint)
        let mountParts = mount.split(separator: "/")
        guard let mountName = mountParts.last else { throw BadgeMetadata.Failure.invalid }
        let parent = "/" + mountParts.dropLast().joined(separator: "/")
        let mountParent = try BadgeMetadata.localPath(parent, outside: mount)
        mountPath = (mountParent == "/" ? "" : mountParent) + "/" + String(mountName)
        dbPath = try BadgeMetadata.localPath(decoded, outside: mountPath)
        let format = try BadgeMetadata(path: dbPath).format()
        volumeID = format.UUID
        let configured = settings.get("cache-dir")
        let cache = configured.isEmpty ? "~/.juicefs/cache" : configured
        let separator: Character = cache.contains(":") ? ":" : ","
        var roots: [String] = []
        if cache != "memory" {
            for item in cache.split(separator: separator, omittingEmptySubsequences: false) {
                let expanded = try BadgeMetadata.lexicalPath(String(item))
                // Relative roots depend on the daemon's working directory; do not guess.
                guard expanded.hasPrefix("/"), !expanded.contains("*"), !expanded.contains("?"),
                      !expanded.contains("[") else { throw BadgeMetadata.Failure.invalid }
                let root = expanded + "/" + volumeID + "/rawstaging"
                let local = try BadgeMetadata.localPath(root, outside: mountPath)
                if !roots.contains(local) { roots.append(local) }
            }
        }
        stagingRoots = roots
        subdir = settings.get("subdir").split(separator: "/").map(String.init)
        guard !subdir.contains(".."), !subdir.contains(".") else { throw BadgeMetadata.Failure.invalid }
    }

    /// Relative file paths only. Each set contains every currently staged object key for that file.
    /// Call on one serial queue. Access failures throw instead of publishing an empty/synced view.
    func read(recentPaths: [String] = [], stagingChanged: Bool = true) throws -> [String: Set<String>] {
        // Always open the real database, even if the staging queue is empty.
        stagedKeys.removeAll(keepingCapacity: true)
        unresolvedSliceCount = 0
        let localDB = try BadgeMetadata.localPath(dbPath, outside: mountPath)
        let revision = try BadgeMetadata.revision(path: localDB, outside: mountPath)
        let metadata = try BadgeMetadata(path: localDB)
        let format = try metadata.format()
        guard format.UUID == volumeID else { throw BadgeMetadata.Failure.invalid }
        // Metadata retries and recent-path hints do not imply staging changed. The service
        // invalidates this cache on local staging events or a changed staging-block gauge.
        let blocks: [Block]
        if !stagingChanged, let cachedBlocks { blocks = cachedBlocks }
        else {
            blocks = try stagedBlocks()
            cachedBlocks = blocks
        }
        stagedKeys = Set(blocks.map(\.key))
        let bySlice = Dictionary(grouping: blocks, by: \.slice)
        let ids = Set(bySlice.keys)
        owners = owners.filter { ids.contains($0.key) }
        ownerRevision = ownerRevision.filter { ids.contains($0.key) }
        guard !blocks.isEmpty else { return [:] }

        var root: Int64 = 1
        for component in subdir { root = try metadata.child(parent: root, name: component) }
        var keysByInode: [Int64: Set<String>] = [:]
        var candidates = owners.values.reduce(into: Set<Int64>()) { $0.formUnion($1) }
        for path in Set(recentPaths) {
            if let inode = try metadata.fileInode(path: path, root: root) { candidates.insert(inode) }
        }
        func collect(_ inode: Int64, _ data: Data, limiting allowed: Set<UInt64>) throws {
            let matches = try Self.references(data, blocks: bySlice, blockSize: UInt64(format.BlockSize) * 1024,
                                              allowed: allowed)
            for block in matches {
                owners[block.slice, default: []].insert(inode)
                keysByInode[inode, default: []].insert(block.key)
            }
        }
        // Recent paths find fresh uploads and reflink owners using indexed edge/inode queries.
        // Revalidate all staged IDs for candidates, so cached owners also lose overwritten data.
        owners.removeAll(keepingCapacity: true)
        try metadata.chunks(inodes: candidates) { try collect($0, $1, limiting: ids) }
        let unresolved = ids.subtracting(owners.keys)
        let shared = try metadata.sharedSlices(ids)
        // Hints may find only one reflink owner. Discover all owners for shared slices on a
        // cold read and after any metadata revision, even if an owner was already found.
        let changedShared = shared.filter { ownerRevision[$0] != revision }
        let due = unresolved.union(changedShared)
        // One global limit also covers new IDs and continually changing shared slices.
        // Indexed owner/path lookups above remain available during this cooldown.
        if !due.isEmpty, ProcessInfo.processInfo.systemUptime >= nextFullScanAfter {
            try metadata.chunks(inodes: nil) { try collect($0, $1, limiting: due) }
            nextFullScanAfter = ProcessInfo.processInfo.systemUptime + 5
            for id in due { ownerRevision[id] = revision }
        }
        let remaining = ids.subtracting(owners.keys)
        // A known shared owner is insufficient while discovery of other owners is deferred.
        // Keep the published snapshot incomplete, and the service retry armed, until scanned.
        unresolvedSliceCount = remaining.union(shared.filter { ownerRevision[$0] != revision }).count

        // Do not cache paths across reads: renames, moved ancestors and hard links must follow
        // the current SQLite snapshot. Trash or detached inodes never resolve to the mount root.
        var pathCache: [Int64: [String]] = [root: [""]]
        func paths(_ inode: Int64, ancestors: Set<Int64>, files: Bool) throws -> [String] {
            if let cached = pathCache[inode] { return cached }
            guard ancestors.count < 256, !ancestors.contains(inode), inode != 1 else { return [] }
            var result: [String] = []
            for edge in try metadata.edges(of: inode) where edge.type == (files ? 1 : 2) {
                for parent in try paths(edge.parent, ancestors: ancestors.union([inode]), files: false) {
                    result.append(parent.isEmpty ? edge.name : parent + "/" + edge.name)
                }
            }
            pathCache[inode] = result
            return result
        }
        var result: [String: Set<String>] = [:]
        for (inode, keys) in keysByInode {
            for path in try paths(inode, ancestors: [], files: true) where !path.isEmpty {
                result[path, default: []].formUnion(keys)
            }
        }
        return result
    }

    private static func disappeared(_ error: Error) -> Bool {
        let ns = error as NSError
        return (ns.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(ns.code))
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT))
    }

    private func stagedBlocks() throws -> [Block] {
        var result: [String: Block] = [:]
        let manager = FileManager.default
        for configuredRoot in stagingRoots {
            let root = try BadgeMetadata.localPath(configuredRoot, outside: mountPath)
            let chunks = try BadgeMetadata.localPath(root + "/chunks", outside: mountPath)
            let url = URL(fileURLWithPath: chunks, isDirectory: true)
            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw BadgeMetadata.Failure.invalid }
            } catch where Self.disappeared(error) {
                // JuiceFS creates rawstaging lazily. Its absence is a legitimate empty queue.
                continue
            }
            var failure: Error?
            guard let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                       options: [], errorHandler: { _, error in
                if Self.disappeared(error) { return true }
                failure = error
                return false
            }) else {
                throw BadgeMetadata.Failure.unavailable
            }
            for case let file as URL in enumerator {
                let values: URLResourceValues
                do { values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) }
                catch where Self.disappeared(error) {
                    continue // A successfully uploaded block can disappear during enumeration.
                }
                guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
                let pieces = file.lastPathComponent.split(separator: "_", omittingEmptySubsequences: false)
                guard pieces.count == 3, let slice = UInt64(pieces[0]), slice > 0,
                      let index = UInt32(pieces[1]), let size = UInt32(pieces[2]), size > 0 else { continue }
                let key = "chunks/" + String(file.path.dropFirst(chunks.count + 1))
                // The uploader ignores other files and unfinished .tmp writes too.
                guard key.range(of: #"^chunks/([0-9]+|[0-9a-fA-F]{2})/[0-9]+/[0-9]+_[0-9]+_[0-9]+$"#,
                                options: .regularExpression) != nil else { continue }
                result[key] = Block(key: key, slice: slice, index: index, size: size)
            }
            if failure != nil { throw BadgeMetadata.Failure.unavailable }
        }
        return Array(result.values)
    }

    /// Slice records are big-endian: position:u32, id:u64, size:u32, offset:u32, length:u32.
    /// Later records overwrite earlier ones. Only uncovered, live extents own staged blocks.
    private static func references(_ data: Data, blocks: [UInt64: [Block]], blockSize: UInt64,
                                   allowed: Set<UInt64>) throws -> [Block] {
        guard data.count % 24 == 0 else { throw BadgeMetadata.Failure.invalid }
        guard !data.isEmpty, !allowed.isEmpty else { return [] }
        // Most chunk rows have none of the remaining IDs. Avoid allocating slice arrays and
        // composing their overwritten extents until this cheap fixed-record test matches.
        let relevant = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            for start in stride(from: 4, to: bytes.count, by: 24) {
                let id = bytes.loadUnaligned(fromByteOffset: start, as: UInt64.self).bigEndian
                if allowed.contains(id) { return true }
            }
            return false
        }
        guard relevant else { return [] }
        let bytes = [UInt8](data)
        func number(_ offset: Int, _ count: Int) -> UInt64 {
            bytes[offset..<(offset + count)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        var covered: [Range<UInt64>] = []
        var result: [Block] = []
        for start in stride(from: bytes.count - 24, through: 0, by: -24) {
            let pos = number(start, 4), id = number(start + 4, 8), size = number(start + 12, 4)
            let offset = number(start + 16, 4), length = number(start + 20, 4)
            guard length > 0 else { continue }
            let extent = pos..<(pos + length)
            var live = [extent]
            for previous in covered {
                live = live.flatMap { range -> [Range<UInt64>] in
                    guard range.overlaps(previous) else { return [range] }
                    var parts: [Range<UInt64>] = []
                    if range.lowerBound < previous.lowerBound { parts.append(range.lowerBound..<previous.lowerBound) }
                    if range.upperBound > previous.upperBound { parts.append(previous.upperBound..<range.upperBound) }
                    return parts
                }
            }
            if id > 0 {
                guard offset + length <= size else { throw BadgeMetadata.Failure.invalid }
                if allowed.contains(id) {
                    for block in blocks[id] ?? [] {
                        let from = UInt64(block.index) * blockSize
                        guard from < size, UInt64(block.size) == min(blockSize, size - from) else { continue }
                        let blockRange = from..<(from + UInt64(block.size))
                        if live.contains(where: { blockRange.overlaps((offset + $0.lowerBound - pos)..<(offset + $0.upperBound - pos)) }) {
                            result.append(block)
                        }
                    }
                }
            }
            var merged = extent
            var next: [Range<UInt64>] = []
            for previous in covered {
                if previous.upperBound < merged.lowerBound || previous.lowerBound > merged.upperBound { next.append(previous) }
                else { merged = min(merged.lowerBound, previous.lowerBound)..<max(merged.upperBound, previous.upperBound) }
            }
            next.append(merged)
            covered = next
        }
        return result
    }
}
