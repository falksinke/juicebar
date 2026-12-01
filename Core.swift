import SwiftUI
import AppKit
import CoreServices

let appVersion = "0.5.0"
let agentLabel = "com.falksinke.juicefs"
let mountPath = NSString(string: "~/JuiceFS").expandingTildeInPath
let metaDir = NSString(string: "~/.juicefs").expandingTildeInPath
let agentPlist = NSString(string: "~/Library/LaunchAgents/\(agentLabel).plist").expandingTildeInPath

func bytes(_ v: Double) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: Int64(max(0, v)))
}

func gib(_ v: Double) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .memory
    return f.string(fromByteCount: Int64(max(0, v)))
}

func ago(_ d: Date) -> String {
    let s = Date().timeIntervalSince(d)
    if s < 5 { return "just now" }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

func diskFreeGB() -> Double {
    let url = URL(fileURLWithPath: NSHomeDirectory())
    let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_073_741_824
}

// MARK: - Mount settings (stored in the launch agent's ProgramArguments)

struct MountSettings: Equatable {
    var cacheGB = 12
    var freeRatio = 0.1
    var bufferMiB = 300
    var prefetch = 1
    var maxUploads = 20
    var uploadLimit = 0      // Mbps, 0 = unlimited
    var downloadLimit = 0    // Mbps, 0 = unlimited
    var writeback = false
    var extra: [String] = [] // flags we don't manage, kept as-is

    static func readArgs() -> [String]? {
        guard let d = NSDictionary(contentsOfFile: agentPlist) as? [String: Any] else { return nil }
        return d["ProgramArguments"] as? [String]
    }

    static func load() -> MountSettings {
        var s = MountSettings()
        guard let args = readArgs() else { return s }
        var i = 4 // juicefs mount <meta> <mountpoint>
        while i < args.count {
            let a = args[i]
            let v: String? = i + 1 < args.count ? args[i + 1] : nil
            switch a {
            case "--cache-size": if let v, let n = Double(v) { s.cacheGB = max(1, Int((n / 1024).rounded())) }; i += 2
            case "--free-space-ratio": if let v, let n = Double(v) { s.freeRatio = n }; i += 2
            case "--buffer-size": if let v, let n = Int(v) { s.bufferMiB = n }; i += 2
            case "--prefetch": if let v, let n = Int(v) { s.prefetch = n }; i += 2
            case "--max-uploads": if let v, let n = Int(v) { s.maxUploads = n }; i += 2
            case "--upload-limit": if let v, let n = Int(v) { s.uploadLimit = n }; i += 2
            case "--download-limit": if let v, let n = Int(v) { s.downloadLimit = n }; i += 2
            case "--writeback": s.writeback = true; i += 1
            default: s.extra.append(a); i += 1
            }
        }
        return s
    }

    func arguments() -> [String] {
        var a = Array((Self.readArgs() ?? []).prefix(4))
        a += ["--cache-size", String(cacheGB * 1024), "--prefetch", String(prefetch)]
        if freeRatio != 0.1 { a += ["--free-space-ratio", String(freeRatio)] }
        if bufferMiB != 300 { a += ["--buffer-size", String(bufferMiB)] }
        if maxUploads != 20 { a += ["--max-uploads", String(maxUploads)] }
        if uploadLimit > 0 { a += ["--upload-limit", String(uploadLimit)] }
        if downloadLimit > 0 { a += ["--download-limit", String(downloadLimit)] }
        if writeback { a.append("--writeback") }
        return a + extra
    }

    func save() throws {
        guard var d = NSDictionary(contentsOfFile: agentPlist) as? [String: Any] else {
            throw NSError(domain: "JuiceBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "Launch agent not found"])
        }
        let bak = agentPlist + ".bak"
        if !FileManager.default.fileExists(atPath: bak) { try? FileManager.default.copyItem(atPath: agentPlist, toPath: bak) }
        d["ProgramArguments"] = arguments()
        let data = try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: agentPlist), options: .atomic)
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var s = MountSettings.load()
    @Published var error: String?
    private var original = MountSettings.load()
    var dirty: Bool { s != original }

    func reload() { s = MountSettings.load(); original = s; error = nil }

    func apply(_ m: Monitor) {
        do {
            try s.save()
            original = s
            error = nil
            m.reloadSettings()
            m.restart()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Appearance (System / Light / Dark)

final class AppearanceModel: ObservableObject {
    static let shared = AppearanceModel()
    enum Mode: String, CaseIterable { case system = "System", light = "Light", dark = "Dark" }

    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "appearance"); apply() }
    }

    private init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system
    }

    func apply() {
        guard let app = NSApp else { return }
        switch mode {
        case .system: app.appearance = nil
        case .light: app.appearance = NSAppearance(named: .aqua)
        case .dark: app.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Metrics

struct Snapshot: Sendable {
    var reachable = false
    var putBytes = 0.0
    var getBytes = 0.0
    var uploading = 0.0
    var stagingBlocks = 0.0
    var stagingBytes = 0.0
    var errors = 0.0
    var cacheBytes = 0.0
    var usedSpace = 0.0
    var uptime = 0.0
    var version = ""
}

func parseMetrics(_ text: String) -> Snapshot {
    var s = Snapshot()
    s.reachable = true
    for line in text.split(separator: "\n") {
        if line.hasPrefix("#") { continue }
        guard let space = line.lastIndex(of: " ") else { continue }
        let head = line[line.startIndex..<space]
        guard let value = Double(line[line.index(after: space)...]) else { continue }
        let name = head.split(separator: "{", maxSplits: 1).first.map(String.init) ?? String(head)
        if s.version.isEmpty, let r = head.range(of: "juicefs_version=\"") {
            let rest = head[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") { s.version = String(rest[..<end]) }
        }
        switch name {
        case "juicefs_object_request_data_bytes":
            if head.contains("method=\"PUT\"") { s.putBytes += value }
            if head.contains("method=\"GET\"") { s.getBytes += value }
        case "juicefs_object_request_uploading": s.uploading += value
        case "juicefs_staging_blocks": s.stagingBlocks += value
        case "juicefs_staging_block_bytes": s.stagingBytes += value
        case "juicefs_object_request_errors", "juicefs_staging_block_errors": s.errors += value
        case "juicefs_blockcache_bytes": s.cacheBytes = value
        case "juicefs_used_space": s.usedSpace = value
        case "juicefs_uptime": s.uptime = value
        default: break
        }
    }
    return s
}

// MARK: - File watcher (FSEvents)

struct FileEntry: Identifiable, Sendable {
    let id: String          // full path
    var name: String
    var modified: Date
    var size: Int64

    var folder: String {
        var d = (id as NSString).deletingLastPathComponent
        if d.hasPrefix(mountPath) { d = String(d.dropFirst(mountPath.count)) }
        if d.hasPrefix("/") { d.removeFirst() }
        return d.isEmpty ? "myspace" : d
    }
}

final class FileWatcher {
    var onEvents: (([(path: String, flags: UInt32)]) -> Void)?
    private var stream: FSEventStreamRef?
    /// Events arrive here, off the main thread: stat calls on a FUSE mount are slow.
    let queue = DispatchQueue(label: "juicebar.fsevents", qos: .utility)

    func start(path: String) {
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let w = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let arr = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            var out: [(path: String, flags: UInt32)] = []
            for i in 0..<count { out.append((arr[i], flags[i])) }
            w.onEvents?(out)
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, cb, &ctx, [path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }
}

// MARK: - Monitor

struct RatePoint: Identifiable {
    let id = UUID()
    let t: Date
    let up: Double
    let down: Double
}

@MainActor
final class Monitor: ObservableObject {
    @Published var snap = Snapshot()
    @Published var upRate = 0.0
    @Published var downRate = 0.0
    @Published var files: [FileEntry] = []
    @Published var history: [RatePoint] = []
    @Published var busy = false
    @Published var batchDone = 0.0
    @Published var batchTotal = 0.0
    @Published var cacheLimit = 12.0 * 1_073_741_824
    @Published var writeback = false

    private var idlePolls = 0
    private var last: (Snapshot, Date)?
    private var timer: Timer?
    private let watcher = FileWatcher()

    var progress: Double { batchTotal > 0 ? min(1, batchDone / batchTotal) : 0 }
    var percent: Int { Int((progress * 100).rounded()) }
    var remaining: Double { max(0, batchTotal - batchDone) }

    init(live: Bool = true) {
        reloadSettings()
        guard live else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        watcher.onEvents = { [weak self] events in
            let changes = Monitor.digest(events)
            guard !changes.isEmpty else { return }
            Task { @MainActor in self?.merge(changes) }
        }
        watcher.start(path: mountPath)
    }

    func reloadSettings() {
        let s = MountSettings.load()
        cacheLimit = Double(s.cacheGB) * 1_073_741_824
        writeback = s.writeback
    }

    enum Change: Sendable { case upsert(FileEntry), remove(String) }

    /// Runs on the watcher queue. Keeps only the latest event per path and at most the newest
    /// `cap` paths, so a bulk copy of thousands of files costs a handful of stat calls.
    nonisolated static func digest(_ events: [(path: String, flags: UInt32)], cap: Int = 60) -> [Change] {
        let isFile = UInt32(kFSEventStreamEventFlagItemIsFile)
        let isDir = UInt32(kFSEventStreamEventFlagItemIsDir)
        let removed = UInt32(kFSEventStreamEventFlagItemRemoved)
        var seen = Set<String>()
        var latest: [(path: String, flags: UInt32)] = []
        for e in events.reversed() where e.flags & isFile != 0 && e.flags & isDir == 0 {
            let name = (e.path as NSString).lastPathComponent
            if name.hasPrefix("._") || !seen.insert(e.path).inserted { continue }
            latest.append(e)
            if latest.count >= cap { break }
        }
        var out: [Change] = []
        let now = Date()
        for e in latest.reversed() {
            var st = stat()
            let exists = lstat(e.path, &st) == 0
            if !exists {
                if e.flags & removed != 0 { out.append(.remove(e.path)) }
                continue
            }
            out.append(.upsert(FileEntry(id: e.path, name: (e.path as NSString).lastPathComponent,
                                         modified: now, size: Int64(st.st_size))))
        }
        return out
    }

    /// One published update per batch.
    private func merge(_ changes: [Change]) {
        var touched = Set<String>()
        var fresh: [FileEntry] = []
        for c in changes.reversed() {
            switch c {
            case .remove(let p): touched.insert(p)
            case .upsert(let f): if touched.insert(f.id).inserted { fresh.append(f) }
            }
        }
        var next = fresh
        next.reserveCapacity(500)
        for f in files where !touched.contains(f.id) {
            next.append(f)
            if next.count >= 500 { break }
        }
        files = next
    }

    func poll() {
        guard let url = URL(string: "http://127.0.0.1:9567/metrics") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let parsed = data.flatMap { String(data: $0, encoding: .utf8) }.map(parseMetrics)
            Task { @MainActor in self.apply(parsed) }
        }.resume()
    }

    private func apply(_ parsed: Snapshot?) {
        guard let s = parsed else {
            snap = Snapshot(); upRate = 0; downRate = 0; last = nil
            batchDone = 0; batchTotal = 0
            return
        }
        let now = Date()
        var putDelta = 0.0
        if let (prev, t) = last, now.timeIntervalSince(t) > 0.1, s.uptime >= prev.uptime {
            let dt = now.timeIntervalSince(t)
            putDelta = max(0, s.putBytes - prev.putBytes)
            upRate = putDelta / dt
            downRate = max(0, (s.getBytes - prev.getBytes) / dt)
        } else { upRate = 0; downRate = 0 }

        // Upload volume for the current batch: bytes already sent vs. sent + still waiting.
        let pendingBytes = max(s.stagingBytes, s.uploading * 4_194_304)
        if pendingBytes > 0 || putDelta > 0 {
            idlePolls = 0
            batchDone += putDelta
            batchTotal = batchDone + pendingBytes
        } else {
            idlePolls += 1
            if idlePolls >= 3 { batchDone = 0; batchTotal = 0 } // batch finished; reset after ~6s
        }

        last = (s, now)
        snap = s
        history.append(RatePoint(t: now, up: upRate, down: downRate))
        if history.count > 90 { history.removeFirst(history.count - 90) }
    }

    // MARK: State

    enum State { case notMounted, error, uploading, downloading, idle }

    var state: State {
        if !snap.reachable { return .notMounted }
        if snap.errors > 0 && snap.stagingBlocks > 0 && upRate < 1024 { return .error }
        // batchTotal stays set for a few quiet polls after the queue empties, so brief gaps
        // between blocks don't flip the menu bar back to idle.
        if upRate > 1024 || snap.uploading > 0 || snap.stagingBlocks > 0 || batchTotal > 0 { return .uploading }
        if downRate > 1024 { return .downloading }
        return .idle
    }

    /// Short text shown next to the menu bar icon; nil when idle.
    var menuText: String? {
        switch state {
        case .uploading:
            guard batchTotal > 0 else { return "↑" }
            // never claim 100% while something is still waiting
            return "\(remaining > 0 ? min(percent, 99) : percent)%"
        case .downloading: return "↓"
        case .error: return "!"
        case .notMounted: return "Off"
        case .idle: return nil
        }
    }

    var subtitle: String {
        switch state {
        case .notMounted: return "Not mounted"
        case .error: return "Retrying uploads"
        case .uploading: return batchTotal > 0 ? "Syncing · \(percent)% of \(bytes(batchTotal))" : "Syncing"
        case .downloading: return "Downloading · \(bytes(downRate))/s"
        case .idle: return "Up to date"
        }
    }

    var sectionTitle: String {
        switch state {
        case .notMounted: return "Not Mounted"
        case .uploading, .error: return "Uploading"
        case .downloading: return "Downloading"
        case .idle: return "Mounted"
        }
    }

    var driveDetail: String {
        switch state {
        case .notMounted: return "JuiceFS isn't running"
        case .error: return "\(Int(snap.stagingBlocks)) blocks waiting · retrying"
        case .uploading:
            return batchTotal > 0 ? "\(bytes(batchDone)) of \(bytes(batchTotal)) · \(percent)%" : "Uploading…"
        case .downloading: return "Downloading · \(bytes(downRate))/s"
        case .idle: return "Up to date · \(gib(snap.cacheBytes)) cached"
        }
    }

    func isRecent(_ f: FileEntry) -> Bool { Date().timeIntervalSince(f.modified) < 8 }

    func fileState(_ f: FileEntry) -> String {
        if (state == .uploading || state == .error) && isRecent(f) {
            return writeback ? "Queued" : "Uploading"
        }
        return "Synced"
    }

    // MARK: Actions

    private func launchctl(_ args: [String]) async {
        busy = true
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = args
            try? p.run()
            p.waitUntilExit()
        }.value
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        busy = false
        poll()
    }
    private var domain: String { "gui/\(getuid())" }

    func pause() { Task { await launchctl(["bootout", "\(domain)/\(agentLabel)"]) } }
    func resume() { Task { await launchctl(["bootstrap", domain, agentPlist]) } }
    func restart() {
        Task {
            await launchctl(["bootout", "\(domain)/\(agentLabel)"])
            await launchctl(["bootstrap", domain, agentPlist])
        }
    }
}
