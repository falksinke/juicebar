import Foundation
import SQLite3
import AppKit
import os

/// One search hit: a path relative to the mount point.
struct SearchHit: Identifiable, Equatable, Sendable {
    let id: UInt32
    let path: String
    let isFolder: Bool
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var url: URL { URL(fileURLWithPath: mountPath).appendingPathComponent(path) }
}

/// Searches every file on the volume by name. The names come straight from JuiceFS's own
/// SQLite metadata (table jfs_edge), so nothing has to be crawled through the mount; the
/// fuzzy matching runs in the juicesearch Rust library (nucleo).
@MainActor
final class FileSearch: ObservableObject {
    @Published private(set) var hits: [SearchHit] = []
    @Published private(set) var total = 0
    @Published private(set) var indexed = 0
    @Published private(set) var loading = false
    @Published private(set) var unavailable: String?
    /// The row the arrow keys point at.
    @Published var selected = 0

    private nonisolated let queue = DispatchQueue(label: "juicebar.search", qos: .userInitiated)
    // Only touched on `queue`.
    private nonisolated(unsafe) var index: OpaquePointer?
    private nonisolated(unsafe) var paths: [String] = []
    private nonisolated(unsafe) var folders: Set<UInt32> = []
    private nonisolated let queryGeneration = OSAllocatedUnfairLock(initialState: 0)
    private var loadedStamp: Date?
    private var checkedAt = Date.distantPast
    private var rebuilding = false
    // nil means no pending refresh; true preserves a forced request.
    private var pendingRefresh: Bool?

    /// Folders whose contents are left out: they bury real results under thousands of files.
    nonisolated static let skipped: Set<String> = ["node_modules", ".git", ".next", ".venv", "__pycache__", ".DS_Store"]

    private var dbPath: String? {
        let url = MountSettings.load().metaURL
        guard url.hasPrefix("sqlite3://") else { return nil }
        return String(url.dropFirst("sqlite3://".count).split(separator: "?").first ?? "")
    }

    /// Newest modification time of the database and its write-ahead log.
    private func stamp(_ db: String) -> Date? {
        [db, db + "-wal"].compactMap {
            try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date
        }.max()
    }

    /// Reloads changed names, throttling ordinary checks between rebuilds to once every 5 s.
    func refresh(force: Bool = false) {
        if rebuilding {
            pendingRefresh = (pendingRefresh ?? false) || force
            return
        }
        guard force || Date().timeIntervalSince(checkedAt) > 5 else { return }
        refreshNow(force: force)
    }

    /// Performs an already-admitted refresh, including a coalesced request after a rebuild.
    private func refreshNow(force: Bool) {
        checkedAt = Date()
        guard let db = dbPath else {
            unavailable = "Searching all files needs SQLite metadata."
            return
        }
        let s = stamp(db)
        guard force || s != loadedStamp else { return }
        rebuilding = true
        loading = indexed == 0
        queue.async { [self] in
            let started = Date()
            let result = Self.readPaths(db)
            var hasFolder = Set<UInt32>()
            var buffer = Data()
            var folderFlags: [UInt8] = []
            var list: [String] = []
            list.reserveCapacity(result.count)
            for (i, e) in result.enumerated() {
                list.append(e.path)
                folderFlags.append(e.folder ? 1 : 0)
                if e.folder { hasFolder.insert(UInt32(i)) }
                buffer.append(contentsOf: Array(e.path.utf8)); buffer.append(0)
            }
            let new = buffer.withUnsafeBytes { js_index_new($0.bindMemory(to: UInt8.self).baseAddress, $0.count, folderFlags, folderFlags.count) }
            if let old = index { js_index_free(old) }
            index = new; paths = list; folders = hasFolder
            let count = list.count
            NSLog("JuiceBar search: indexed %d paths in %.0f ms", count, Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async { [self] in
                loadedStamp = s; indexed = count; loading = false; unavailable = nil
                rebuilding = false
                let pending = pendingRefresh
                pendingRefresh = nil
                if let pending { refreshNow(force: pending) }
                if !rebuilding && !lastQuery.isEmpty {
                    let gen = queryGeneration.withLock { $0 }
                    submitSearch(lastQuery, generation: gen)
                }
            }
        }
    }

    private var lastQuery = ""

    func search(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        lastQuery = q
        let gen = queryGeneration.withLock { generation in
            generation += 1
            return generation
        }
        guard !q.isEmpty else { hits = []; total = 0; selected = 0; return }
        refresh()
        guard !rebuilding else { return }
        submitSearch(q, generation: gen)
    }

    private func submitSearch(_ q: String, generation gen: Int) {
        queue.async { [self] in
            guard queryGeneration.withLock({ $0 == gen }), let index else { return }
            let limit = 60
            var items = [UInt32](repeating: 0, count: limit)
            var scores = [UInt32](repeating: 0, count: limit)
            var count: UInt32 = 0
            let query = SearchQuery(q)
            let n = Int(js_search(index, query.text, query.folders, query.extensions,
                                  UInt32(limit), &items, &scores, &count))
            let found = (0..<n).map { k in
                SearchHit(id: items[k], path: paths[Int(items[k])], isFolder: folders.contains(items[k]))
            }
            DispatchQueue.main.async { [self] in
                guard queryGeneration.withLock({ $0 == gen }) else { return }
                if found.map(\.id) != hits.map(\.id) { selected = 0 }
                hits = found; total = Int(count)
            }
        }
    }

    /// Every entry reachable from the root, as relative paths. Runs on the search queue.
    nonisolated static func readPaths(_ db: String) -> [(path: String, folder: Bool)] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(db, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 2000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT parent, name, inode, type FROM jfs_edge", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        struct Edge { let parent: Int64; let name: String; let folder: Bool }
        var edges: [Int64: Edge] = [:]   // inode -> edge (hard links keep one name)
        var order: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let parent = sqlite3_column_int64(stmt, 0)
            let len = Int(sqlite3_column_bytes(stmt, 1))
            guard let raw = sqlite3_column_blob(stmt, 1), len > 0 else { continue }
            let name = String(decoding: UnsafeRawBufferPointer(start: raw, count: len), as: UTF8.self)
            if name.hasPrefix("._") { continue }
            let inode = sqlite3_column_int64(stmt, 2)
            if edges[inode] == nil { order.append(inode) }
            edges[inode] = Edge(parent: parent, name: name, folder: sqlite3_column_int(stmt, 3) == 2)
        }

        // Resolve folder paths once; nil means outside the root (trash) or inside a skipped folder.
        var resolved: [Int64: String?] = [1: ""]
        func path(of inode: Int64) -> String? {
            if let r = resolved[inode] { return r }
            var chain: [Int64] = []
            var cur = inode
            var base: String??
            while base == nil {
                if let r = resolved[cur] { base = r; break }
                guard let e = edges[cur], chain.count < 256 else { base = .some(nil); break }
                chain.append(cur); cur = e.parent
            }
            var p = base!
            for node in chain.reversed() {
                if let prefix = p, let e = edges[node], !skipped.contains(e.name) {
                    p = prefix.isEmpty ? e.name : prefix + "/" + e.name
                } else { p = nil }
                resolved[node] = .some(p)
            }
            return p
        }

        var out: [(String, Bool)] = []
        out.reserveCapacity(order.count)
        for inode in order {
            guard let e = edges[inode], let p = path(of: inode) else { continue }
            out.append((p, e.folder))
        }
        return out
    }

    var selectedHit: SearchHit? { hits.indices.contains(selected) ? hits[selected] : nil }

    func move(_ delta: Int) {
        guard !hits.isEmpty else { return }
        selected = min(max(selected + delta, 0), hits.count - 1)
    }

    func open(_ hit: SearchHit) { NSWorkspace.shared.open(hit.url) }
    func reveal(_ hit: SearchHit) { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) }
}
