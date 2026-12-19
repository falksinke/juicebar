import SwiftUI
import SQLite3
import Darwin

/// One folder juice ignore manages, as the settings page shows it.
struct JuiceIgnoreItem: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case onMac, waiting, moving, needsSpace(UInt64), failed(String), keptLink
        var label: String {
            switch self {
            case .onMac: return "On this Mac"
            case .waiting: return "Waiting until tools finish"
            case .moving: return "Moving to this Mac"
            case .needsSpace(let n): return "Needs \(bytes(Double(n))) free"
            case .failed(let s): return s
            case .keptLink: return "Existing link · left alone"
            }
        }
    }
    let id: String          // path relative to the mount
    var kind: String
    var status: Status
    var size: UInt64?
    /// Seen being created while JuiceBar watched, so its blocks are still local and cheap to copy.
    var fresh = false
}

/// Keeps re-downloadable folders (node_modules, Python environments, build output, caches) in the
/// drive's folders but off S3. Each such folder becomes a link to a mirror on this Mac.
///
/// Tools differ in how they treat a linked folder: cargo and uv write through it, npm replaces it with
/// a real folder on every install. So the engine keeps watching: a new real folder is swapped for a link
/// at once while still empty, or moved to this Mac once it has been quiet for `quiet` seconds.
final class JuiceIgnoreEngine: @unchecked Sendable {
    static let shared = JuiceIgnoreEngine()
    /// Seconds without file events inside a folder before it is moved.
    static let quiet: TimeInterval = 15

    private let queue = DispatchQueue(label: "juicebar.juiceignore", qos: .utility)
    private let watcher = FileWatcher()
    private var store: JuiceIgnoreStore?
    private var settings: MountSettings?
    private var matcher = JuiceIgnoreMatcher()
    private var names: Set<String> = JuiceIgnoreMatcher.defaultNames
    private var items: [String: JuiceIgnoreItem] = [:]
    private var activity: [String: Date] = [:]
    private var timer: DispatchSourceTimer?
    private var running = false
    private var lastScan = Date.distantPast
    private var error: String?
    var onChange: (([JuiceIgnoreItem], String?) -> Void)?

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "juiceIgnore") }
        set { UserDefaults.standard.set(newValue, forKey: "juiceIgnore") }
    }

    /// Starts, restarts or stops the engine for the current mount settings.
    func configure(_ s: MountSettings) {
        queue.async { [self] in
            stopLocked()
            guard Self.enabled else { publish(); return }
            settings = s
            store = JuiceIgnoreStore(mount: s.mountPoint)
            running = true
            store?.sweep()
            watcher.onEvents = { [weak self] events in self?.queue.async { self?.handle(events) } }
            watcher.start(paths: [s.mountPoint], latency: 0.05)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 3, repeating: 5)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            rescan()
        }
    }

    private func stopLocked() {
        watcher.stop()
        timer?.cancel(); timer = nil
        running = false
        items.removeAll(); activity.removeAll(); error = nil
    }

    private func publish() {
        let list = items.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        onChange?(list, error)
    }

    // MARK: Discovery

    /// Reads `.juiceignore` files, finds candidate folders and existing links in the metadata, then
    /// checks each candidate on the drive. Never walks the mounted tree.
    func rescan() {
        queue.async { [self] in
            guard running, let store, let settings else { publish(); return }
            lastScan = Date()
            guard store.mounted() else { error = "The drive is not mounted."; publish(); return }
            let found: JuiceIgnoreScan.Result
            do { found = try JuiceIgnoreScan.run(settings: settings, store: store) }
            catch let e { error = e.localizedDescription; publish(); return }
            error = nil
            matcher.files = [:]
            for rel in found.ignoreFiles {
                if let text = try? String(contentsOfFile: store.path(rel), encoding: .utf8) {
                    matcher.files[(rel as NSString).deletingLastPathComponent] = JuiceIgnoreMatcher.parse(text)
                }
            }
            names = matcher.names
            for rel in found.leftovers where !rel.hasPrefix(".trash/") {
                let p = store.path(rel)
                if JuiceIgnoreStore.isFolder(p) { JuiceIgnoreStore.deleteInBackground(p) }
            }
            for rel in found.linked { consider(rel) }
            for rel in JuiceIgnoreMatcher.outermost(found.candidates) { consider(rel) }
            // A mirror without a link is deleted, but only when the metadata was read completely.
            if found.complete { store.pruneOrphans(keeping: Set(items.filter { $0.value.status == .onMac }.keys)) }
            publish()
        }
    }

    private func exists(_ store: JuiceIgnoreStore) -> (String) -> Bool { { JuiceIgnoreStore.exists(store.path($0)) } }

    /// Brings one path's entry up to date. Runs on `queue`.
    private func consider(_ rel: String, fresh: Bool = false) {
        guard let store else { return }
        if let known = items.keys.first(where: { rel.hasPrefix($0 + "/") }), items[known]?.status != .keptLink { return }
        let state = store.state(rel)
        // Our own link stays ours even when the rules changed; Stop Ignoring is the way back.
        if state == .linked {
            var kind = items[rel]?.kind ?? "Ignored"
            if items[rel] == nil, case .ignore(let k)? = matcher.decision(for: rel, exists: exists(store)) { kind = k }
            items[rel] = JuiceIgnoreItem(id: rel, kind: kind, status: .onMac, size: nil)
            return
        }
        guard case .ignore(let kind)? = matcher.decision(for: rel, exists: exists(store)) else {
            items[rel] = nil; activity[rel] = nil; return
        }
        switch state {
        case .missing, .other:
            if items[rel] != nil { store.discardLocal(store.mirror(rel)) }
            items[rel] = nil; activity[rel] = nil
        case .foreignLink:
            items[rel] = JuiceIgnoreItem(id: rel, kind: kind, status: .keptLink, size: nil)
        case .folder:
            if (try? store.swapEmpty(rel)) == true {
                items[rel] = JuiceIgnoreItem(id: rel, kind: kind, status: .onMac, size: 0)
            } else if items[rel]?.status != .moving {
                var item = items[rel] ?? JuiceIgnoreItem(id: rel, kind: kind, status: .waiting, size: nil)
                if case .needsSpace = item.status {} else { item.status = .waiting }
                item.kind = kind
                item.fresh = item.fresh || fresh
                items[rel] = item
                activity[rel] = activity[rel] ?? Date()
            }
        case .linked: break
        }
    }

    // MARK: Events

    private func handle(_ events: [FileWatcher.Event]) {
        guard running, let store else { return }
        let isDir = UInt32(kFSEventStreamEventFlagItemIsDir)
        let isSymlink = UInt32(kFSEventStreamEventFlagItemIsSymlink)
        let created = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved)
        var check = Set<String>()
        var reload = false
        let now = Date()
        for e in events {
            guard let rel = store.relative(e.path), JuiceIgnoreMatcher.eligible(rel) else { continue }
            let name = (rel as NSString).lastPathComponent
            if name == ".juiceignore" { reload = true; continue }
            // Activity inside a known folder delays its move.
            if let owner = owner(of: rel) { activity[owner] = now; if owner == rel { check.insert(rel) }; continue }
            if e.flags & created != 0, e.flags & (isDir | isSymlink) != 0, names.contains(name) { check.insert(rel) }
            if name == JuiceIgnoreMatcher.venvMarker { check.insert((rel as NSString).deletingLastPathComponent) }
        }
        if reload { rescan() }
        guard !check.isEmpty else { return }
        for rel in JuiceIgnoreMatcher.outermost(Array(check)) { consider(rel, fresh: true) }
        publish()
    }

    /// The managed folder that contains `rel` (or is `rel`), checking each parent path once.
    private func owner(of rel: String) -> String? {
        var p = rel
        while !p.isEmpty {
            if items[p] != nil { return p }
            let parent = (p as NSString).deletingLastPathComponent
            if parent == p { break }
            p = parent
        }
        return nil
    }

    // MARK: Moving

    private func tick() {
        guard running, let store else { return }
        let now = Date()
        // Events can be dropped (sleep, a full queue), so the metadata is read again every 10 minutes.
        if now.timeIntervalSince(lastScan) > 600 { rescan() }
        let ready = items.values.filter { $0.status == .waiting && now.timeIntervalSince(activity[$0.id] ?? .distantPast) >= Self.quiet }
        // Existing build output and caches are dropped rather than copied: copying would download
        // them from S3 and the next build recreates them here. Dropping is quick, so all go first.
        let drops = ready.filter { !$0.fresh && !JuiceIgnoreMatcher.copies($0.kind) }.map(\.id)
        for rel in drops {
            do { try store.discard(rel); items[rel]?.status = .onMac; items[rel]?.size = 0; activity[rel] = nil }
            catch { items[rel]?.status = .failed(error.localizedDescription) }
        }
        if !drops.isEmpty { publish(); return }
        // One copy per tick keeps the drive responsive; the rest wait for the next tick.
        guard let rel = ready.map(\.id).sorted().first else { return }
        items[rel]?.status = .moving
        publish()
        do {
            try store.moveOut(rel)
            items[rel]?.status = .onMac
            items[rel]?.fresh = false
            activity[rel] = nil
        } catch JuiceIgnoreStore.Failure.busy {
            items[rel]?.status = .waiting
            activity[rel] = Date()
        } catch JuiceIgnoreStore.Failure.needsSpace(let n) {
            items[rel]?.status = .needsSpace(n)
        } catch {
            items[rel]?.status = .failed(error.localizedDescription)
        }
        if store.state(rel) == .missing { items[rel] = nil }
        publish()
    }

    // MARK: Actions from the settings page

    func discard(_ rel: String) {
        queue.async { [self] in
            guard let store else { return }
            do { try store.discard(rel); items[rel]?.status = .onMac; items[rel]?.size = 0 }
            catch { items[rel]?.status = .failed(error.localizedDescription) }
            publish()
        }
    }

    func retry(_ rel: String) {
        queue.async { [self] in
            guard items[rel] != nil else { return }
            items[rel]?.status = .waiting
            activity[rel] = .distantPast
            publish()
        }
    }

    /// Copies the folder back to the drive and adds `!name` to the parent's `.juiceignore`.
    func stopIgnoring(_ rel: String) {
        queue.async { [self] in
            guard let store else { return }
            do {
                if store.state(rel) == .linked { try store.bringBack(rel) }
                let parent = (rel as NSString).deletingLastPathComponent
                let file = store.path(parent.isEmpty ? ".juiceignore" : parent + "/.juiceignore")
                var text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
                if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
                text += "!" + (rel as NSString).lastPathComponent + "\n"
                try text.write(toFile: file, atomically: false, encoding: .utf8)
                items[rel] = nil; activity[rel] = nil
                matcher.files[parent] = JuiceIgnoreMatcher.parse(text)
            } catch { items[rel]?.status = .failed(error.localizedDescription) }
            publish()
        }
    }

    /// Sizes of the local mirrors, measured off the main thread.
    func measure() {
        queue.async { [self] in
            guard let store else { return }
            for (rel, item) in items where item.status == .onMac {
                items[rel]?.size = (try? JuiceIgnoreStore.tree(store.mirror(rel)))?.bytes
            }
            publish()
        }
    }
}

/// Finds candidates in the local SQLite metadata, the same way Git maintenance finds repositories.
enum JuiceIgnoreScan {
    struct Result {
        var candidates: [String] = []
        var linked: [String] = []
        var ignoreFiles: [String] = []
        /// Folders an earlier run swapped out but did not finish deleting.
        var leftovers: [String] = []
        /// Whether every query ran; mirrors are only pruned after a complete scan.
        var complete = true
    }

    static func run(settings: MountSettings, store: JuiceIgnoreStore) throws -> Result {
        guard settings.metaURL.hasPrefix("sqlite3://"), settings.get("subdir").isEmpty,
              let raw = String(settings.metaURL.dropFirst(10).split(separator: "?", maxSplits: 1).first ?? "").removingPercentEncoding
        else { throw DriveError("Juice ignore needs local SQLite metadata and a whole-volume mount.") }
        let path = try BadgeMetadata.localPath(raw, outside: store.mount)
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); throw DriveError("Could not read the drive's metadata.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        func text(_ st: OpaquePointer, _ i: Int32) -> String? {
            guard let p = sqlite3_column_blob(st, i) else { return nil }
            return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(sqlite3_column_bytes(st, i))), as: UTF8.self)
        }
        var complete = true
        func rows(_ sql: String, bind: [String] = [], visit: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { complete = false; return }
            defer { sqlite3_finalize(st) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (i, value) in bind.enumerated() {
                _ = value.withCString { sqlite3_bind_blob(st, Int32(i + 1), $0, Int32(strlen($0)), transient) }
            }
            var rc = sqlite3_step(st)
            while rc == SQLITE_ROW { visit(st); rc = sqlite3_step(st) }
            if rc != SQLITE_DONE { complete = false }
        }
        var cache: [Int64: String?] = [1: ""]
        func resolve(_ inode: Int64, depth: Int = 0) -> String? {
            if let hit = cache[inode] { return hit }
            guard depth < 256 else { return nil }
            var edge: (Int64, String)?
            rows("SELECT parent, name FROM jfs_edge WHERE inode = \(inode) LIMIT 1") { st in
                if let n = text(st, 1) { edge = (sqlite3_column_int64(st, 0), n) }
            }
            let result = edge.flatMap { e in resolve(e.0, depth: depth + 1).map { $0.isEmpty ? e.1 : $0 + "/" + e.1 } }
            cache[inode] = .some(result)
            return result
        }
        var out = Result()
        rows("SELECT parent, name FROM jfs_edge WHERE type = 1 AND name = ?", bind: [".juiceignore"]) { st in
            if let p = resolve(sqlite3_column_int64(st, 0)), let n = text(st, 1) { out.ignoreFiles.append(p.isEmpty ? n : p + "/" + n) }
        }
        // Names from .juiceignore files are only known after reading them, so read those first.
        var matcher = JuiceIgnoreMatcher()
        for rel in out.ignoreFiles {
            if let t = try? String(contentsOfFile: store.path(rel), encoding: .utf8) {
                matcher.files[(rel as NSString).deletingLastPathComponent] = JuiceIgnoreMatcher.parse(t)
            }
        }
        for name in matcher.names {
            rows("SELECT parent, name FROM jfs_edge WHERE type = 2 AND name = ?", bind: [name]) { st in
                if let p = resolve(sqlite3_column_int64(st, 0)) { out.candidates.append(p.isEmpty ? name : p + "/" + name) }
            }
        }
        rows("SELECT parent FROM jfs_edge WHERE type = 1 AND name = ?", bind: [JuiceIgnoreMatcher.venvMarker]) { st in
            if let p = resolve(sqlite3_column_int64(st, 0)), !p.isEmpty { out.candidates.append(p) }
        }
        // Links that point into the local mirror are already ignored.
        rows("SELECT e.parent, e.name, s.target FROM jfs_edge e JOIN jfs_symlink s ON s.inode = e.inode WHERE e.type = 3") { st in
            guard let target = text(st, 2), target.hasPrefix(store.root + "/"),
                  let p = resolve(sqlite3_column_int64(st, 0)), let n = text(st, 1) else { return }
            let rel = p.isEmpty ? n : p + "/" + n
            if target == store.mirror(rel) { out.linked.append(rel) }
        }
        rows("SELECT parent, name FROM jfs_edge WHERE type = 2 AND substr(name, 1, 13) = ?", bind: [".juiceignore-"]) { st in
            if let p = resolve(sqlite3_column_int64(st, 0)), let n = text(st, 1) { out.leftovers.append(p.isEmpty ? n : p + "/" + n) }
        }
        out.candidates = out.candidates.filter(JuiceIgnoreMatcher.eligible)
        out.complete = complete
        return out
    }
}

/// Settings-page state, fed by the engine.
@MainActor
final class JuiceIgnoreModel: ObservableObject {
    static let shared = JuiceIgnoreModel()
    @Published var items: [JuiceIgnoreItem] = []
    @Published var enabled = JuiceIgnoreEngine.enabled
    @Published var error: String?

    init(sample: Bool = false) {
        if sample {
            enabled = true
            items = [
                .init(id: "dev/lifeplanner/node_modules", kind: "Node packages", status: .onMac, size: 612_000_000),
                .init(id: "dev/lifeplanner/src-tauri/target", kind: "Rust build output", status: .onMac, size: 8_900_000_000),
                .init(id: "dev/atlas/.venv", kind: "Python environment", status: .waiting, size: nil),
            ]
            return
        }
        JuiceIgnoreEngine.shared.onChange = { list, error in
            Task { @MainActor in
                JuiceIgnoreModel.shared.items = list
                JuiceIgnoreModel.shared.error = error
            }
        }
    }

    var total: UInt64 { items.compactMap(\.size).reduce(0, +) }

    func set(_ on: Bool) {
        enabled = on
        JuiceIgnoreEngine.enabled = on
        JuiceIgnoreEngine.shared.configure(MountSettings.load())
    }
}
