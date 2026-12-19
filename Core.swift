import SwiftUI
import AppKit
import CoreServices

let appVersion = "0.20.0"
let agentLabel = "com.falksinke.juicefs"
let metaDir = NSString(string: "~/.juicefs").expandingTildeInPath
let agentPlist = NSString(string: "~/Library/LaunchAgents/\(agentLabel).plist").expandingTildeInPath
/// Mount point from the launch agent; updated when settings are applied.
nonisolated(unsafe) var mountPath: String = {
    if let a = NSDictionary(contentsOfFile: agentPlist)?["ProgramArguments"] as? [String], a.count > 3 { return a[3] }
    return NSString(string: "~/JuiceFS").expandingTildeInPath
}()

func bytes(_ v: Double) -> String {
    if v < 1 { return "0 KB" }
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false   // "0 KB", not "Zero KB"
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
    typealias Event = (path: String, flags: UInt32)
    private final class Handler {
        let run: ([Event]) -> Void
        init(_ run: @escaping ([Event]) -> Void) { self.run = run }
    }

    var onEvents: (([Event]) -> Void)?
    private var stream: FSEventStreamRef?
    /// Events arrive here, off the main thread: stat calls on a FUSE mount are slow.
    let queue = DispatchQueue(label: "juicebar.fsevents", qos: .utility)

    func start(path: String) { start(paths: [path]) }

    /// `latency` is how long FSEvents gathers events before delivering them.
    @discardableResult
    func start(paths: [String], latency: CFTimeInterval = 1.0) -> Bool {
        guard let onEvents else { return false }
        // Each stream keeps its own callback, including while a previous mount is stopping.
        let handler = Handler(onEvents)
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { info in
                _ = Unmanaged<Handler>.fromOpaque(info!).retain()
                return info
            },
            release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            guard let arr = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            var out: [(path: String, flags: UInt32)] = []
            for i in 0..<count { out.append((arr[i], flags[i])) }
            handler.run(out)
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, cb, &ctx, paths as CFArray,
                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        }
        guard let stream else { return false }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            return false
        }
        return true
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        self.stream = nil
    }
}

/// Accessed on the watcher's serial queue. A fixed window also flushes during a sustained copy.
private final class RecentFileBatch {
    typealias Event = FileWatcher.Event
    private let queue: DispatchQueue
    private let deliver: ([Monitor.Change]) -> Void
    private var pending: [Event] = []  // newest first

    init(queue: DispatchQueue, deliver: @escaping ([Monitor.Change]) -> Void) {
        self.queue = queue
        self.deliver = deliver
    }

    func add(_ events: [Event]) {
        let isFile = UInt32(kFSEventStreamEventFlagItemIsFile)
        let isDir = UInt32(kFSEventStreamEventFlagItemIsDir)
        let wasEmpty = pending.isEmpty
        var latest: [Event] = []
        var seen = Set<String>()
        for e in events.reversed() where e.flags & isFile != 0 && e.flags & isDir == 0 {
            guard !(e.path as NSString).lastPathComponent.hasPrefix("._"), seen.insert(e.path).inserted else { continue }
            latest.append(e)
            if latest.count == 60 { break }
        }
        guard !latest.isEmpty else { return }
        for e in pending where latest.count < 60 && seen.insert(e.path).inserted { latest.append(e) }
        pending = latest
        if wasEmpty { queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.flush() } }
    }

    private func flush() {
        let removed = UInt32(kFSEventStreamEventFlagItemRemoved)
        let replaced = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed)
        let now = Date()
        var changes: [Monitor.Change] = []
        for e in pending.reversed() {
            if e.flags & removed != 0 && e.flags & replaced == 0 {
                changes.append(.remove(e.path))
                continue
            }
            var st = stat()
            if lstat(e.path, &st) == 0 {
                changes.append(.upsert(FileEntry(id: e.path, name: (e.path as NSString).lastPathComponent,
                                                 modified: now, size: Int64(st.st_size))))
            } else if e.flags & removed != 0 {
                changes.append(.remove(e.path))
            }
        }
        pending.removeAll(keepingCapacity: true)
        if !changes.isEmpty { deliver(changes) }
    }
}

// MARK: - Monitor

struct RatePoint: Identifiable {
    let id = UUID()
    let t: Date
    let up: Double
    let down: Double
    var files = 0.0
}

@MainActor
final class RateHistory: ObservableObject {
    private(set) var points: [RatePoint] = []

    func append(_ point: RatePoint) {
        objectWillChange.send()
        if points.count == 100 { points.removeFirst() }
        points.append(point)
    }
}

@MainActor
final class Monitor: ObservableObject {
    @Published var snap = Snapshot()
    @Published var upRate = 0.0
    @Published var downRate = 0.0
    /// Speeds averaged over the last `speedWindow` seconds; what the panel and window show.
    @Published var avgUp = 0.0
    @Published var avgDown = 0.0
    /// New files per second on the mount, averaged like the speeds.
    @Published var avgFiles = 0.0
    private var fileRate = 0.0
    /// The mount's --upload-delay in seconds; with a delay, uploads arrive in bursts that far apart.
    private(set) var uploadDelay = 0.0
    /// Setting: -1 = Auto (default), 0 = instant, otherwise seconds.
    static var speedSetting: Double {
        UserDefaults.standard.object(forKey: "speedWindow") == nil ? -1 : UserDefaults.standard.double(forKey: "speedWindow")
    }
    /// Seconds to average speeds over. Auto: 10 s, or with an upload delay the delay plus 10 s
    /// (30 s to 3 min), so every window holds at least one burst.
    var speedWindow: Double {
        let v = Self.speedSetting
        guard v < 0 else { return v }
        return uploadDelay > 0 ? min(180, max(30, uploadDelay + 10)) : 10
    }
    @Published var files: [FileEntry] = []
    @Published var fileEvidence = FileBadgeEvidence(mount: mountPath)
    let history = RateHistory()
    let warnings = DriveWarnings()
    let s3Cost = S3CostModel()
    let menuStatus = MenuBarStatus()
    @Published var busy = false
    /// The mount is on its way up: JuiceBar is mounting or restarting it, or juicefs is running but
    /// the volume isn't answering yet (as at login). Drives the menu bar's pouring animation.
    private(set) var mounting = false
    private var mountAction = false
    private var juicefsRunning = false
    @Published var batchDone = 0.0
    @Published var batchTotal = 0.0
    @Published var cacheLimit = 12.0 * 1_073_741_824
    @Published var writeback = false

    @Published var newUploadError = false
    @Published var batch = UploadBatch()
    @Published var notificationRequestPending = false
    @Published var notificationMessage: String?

    var canNotifyWhenClear: Bool {
        batch.canArm && last.map { Date().timeIntervalSince($0.1) <= 6 } == true
    }

    func toggleQueueNotification() {
        if batch.notifyArmed {
            batch.cancelNotification()
            notificationMessage = nil
            return
        }
        guard canNotifyWhenClear, !notificationRequestPending else { return }
        let requestedMount = snap, requestedPath = mountPath, requestedAddress = metricsAddr
        notificationRequestPending = true
        notificationMessage = nil
        Task {
            defer { notificationRequestPending = false }
            do {
                guard try await BatchNotification.authorize() else {
                    notificationMessage = "Allow JuiceBar notifications in System Settings."
                    return
                }
                guard canNotifyWhenClear, snap.sameMount(as: requestedMount), mountPath == requestedPath, metricsAddr == requestedAddress else {
                    notificationMessage = "Queue changed; choose Notify again while uploads are pending."
                    return
                }
                batch.armNotification()
            } catch {
                notificationMessage = "Could not enable notification: " + error.localizedDescription
            }
        }
    }
    private var last: (Snapshot, Date)?
    private var timer: Timer?
    private let watcher = FileWatcher()
    private var badges: BadgeService?
    @Published var finderBadges: Bool {
        didSet {
            UserDefaults.standard.set(finderBadges, forKey: "finderBadges")
            badges?.configure(MountSettings.load(), enabled: finderBadges)
        }
    }

    var progress: Double { batchTotal > 0 ? min(1, batchDone / batchTotal) : 0 }
    var percent: Int { Int((progress * 100).rounded()) }
    var remaining: Double { max(0, batchTotal - batchDone) }

    init(live: Bool = true) {
        finderBadges = UserDefaults.standard.bool(forKey: "finderBadges")
        badges = nil
        if live {
            badges = BadgeService { [weak self] evidence in
                Task { @MainActor in
                    guard evidence.mount == mountPath else { return }
                    self?.fileEvidence = evidence
                }
            }
        }
        reloadSettings()
        guard live else { return }
        warnings.start()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        watchRecentFiles()
    }

    private func watchRecentFiles() {
        let path = mountPath
        let badgeService = badges
        let batch = RecentFileBatch(queue: watcher.queue) { [weak self] changes in
            DispatchQueue.main.async {
                if mountPath == path { self?.merge(changes) }
            }
        }
        watcher.onEvents = { events in
            badgeService?.changed(paths: events.suffix(512).map(\.path))
            batch.add(events)
        }
        watcher.start(path: path)
    }

    private var metricsAddr = "127.0.0.1:9567"

    func reloadSettings() {
        let s = MountSettings.load()
        badges?.configure(s, enabled: finderBadges)
        if badges != nil { JuiceIgnoreEngine.shared.configure(s) }
        warnings.configure(s)
        cacheLimit = s.cacheGB * 1_073_741_824
        writeback = s.bool("writeback")
        uploadDelay = Self.seconds(s.get("upload-delay"))
        if metricsAddr != s.get("metrics") || (s.exists && s.mountPoint != mountPath) {
            last = nil
            batch = UploadBatch()
            newUploadError = false
        }
        metricsAddr = s.get("metrics")
        if s.exists, s.mountPoint != mountPath {
            mountPath = s.mountPoint
            files = []
            fileEvidence = FileBadgeEvidence(mount: mountPath)
            watcher.stop()
            if timer != nil { watchRecentFiles() }
        }
    }

    enum Change: Sendable { case upsert(FileEntry), remove(String) }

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
        if !fresh.isEmpty || next.count != files.count { files = next }
    }

    private var pollInFlight = false

    /// Whether a path is a mount point, read from the kernel's mount table without touching the volume.
    nonisolated static func inMountTable(_ path: String) -> Bool {
        mountTableStatus(path) == true
    }

    nonisolated static func mountTableStatus(_ path: String) -> Bool? {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&list, MNT_NOWAIT)
        guard n > 0, let list else { return nil }
        let target = (path as NSString).standardizingPath
        for i in 0..<Int(n) {
            let on = withUnsafeBytes(of: list[i].f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if on == target { return true }
        }
        return false
    }

    func poll() {
        guard !pollInFlight, let url = URL(string: "http://\(metricsAddr)/metrics") else { return }
        pollInFlight = true
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        let path = mountPath, address = metricsAddr
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let sample = (response as? HTTPURLResponse)?.statusCode == 200
                ? data.flatMap { String(data: $0, encoding: .utf8) }.map { parseMetrics($0, forMount: path) } : nil
            let parsed = sample?.reachable == true ? sample : nil
            Task { @MainActor in
                self.pollInFlight = false
                guard path == mountPath, address == self.metricsAddr else { return }
                self.apply(parsed)
            }
        }.resume()
    }

    private func apply(_ parsed: Snapshot?) {
        warnings.sample(parsed)
        badges?.metrics(parsed)
        let now = Date()
        s3Cost.observe(parsed?.s3Meter, at: now)
        if batch.observe(parsed, at: now) {
            Task {
                do { try await BatchNotification.deliver() }
                catch { notificationMessage = "Could not deliver notification: " + error.localizedDescription }
            }
        }
        if batchDone != batch.done { batchDone = batch.done }
        if batchTotal != batch.total { batchTotal = batch.total }
        defer { menuStatus.update(state, text: menuText, mounting: mounting) }
        let newError = parsed?.hasNewErrors(since: last?.0) == true
        if newUploadError != newError { newUploadError = newError }
        guard let s = parsed else {
            // A busy mount can answer slowly. Keep the last state while the volume is still in the
            // mount table, and only report "not mounted" after it's gone or ~30 s without answers.
            if let (_, time) = last, Date().timeIntervalSince(time) < 30, Self.inMountTable(mountPath) { return }
            let offline = Snapshot()
            if snap != offline { snap = offline }
            if upRate != 0 { upRate = 0 }
            if downRate != 0 { downRate = 0 }
            if batchDone != 0 { batchDone = 0 }
            if batchTotal != 0 { batchTotal = 0 }
            last = nil
            return
        }
        var upload = 0.0
        var download = 0.0
        fileRate = 0
        if let (prev, t) = last, now.timeIntervalSince(t) > 0.1, s.sameMount(as: prev) {
            let dt = now.timeIntervalSince(t)
            fileRate = max(0, s.creates - prev.creates) / dt
            if s.measured.contains(.put), prev.measured.contains(.put) {
                upload = max(0, s.putBytes - prev.putBytes) / dt
            }
            if s.measured.contains(.get), prev.measured.contains(.get) {
                download = max(0, s.getBytes - prev.getBytes) / dt
            }
        }
        if upRate != upload { upRate = upload }
        if downRate != download { downRate = download }

        last = (s, now)
        if snap != s { snap = s }
        history.append(RatePoint(t: now, up: upRate, down: downRate, files: fileRate))
        let window = speedWindow
        let recent = window > 0 ? history.points.filter { now.timeIntervalSince($0.t) < window } : []
        let up = recent.isEmpty ? upRate : recent.reduce(0) { $0 + $1.up } / Double(recent.count)
        let down = recent.isEmpty ? downRate : recent.reduce(0) { $0 + $1.down } / Double(recent.count)
        if abs(up - avgUp) > 1 { avgUp = up }
        if abs(down - avgDown) > 1 { avgDown = down }
        let files = recent.isEmpty ? fileRate : recent.reduce(0) { $0 + $1.files } / Double(recent.count)
        if abs(files - avgFiles) > 0.05 { avgFiles = files }
    }

    // MARK: State

    enum State { case notMounted, error, uploading, downloading, idle }

    var state: State {
        if !snap.reachable { return .notMounted }
        if newUploadError && snap.stagingBlocks > 0 && upRate < 1024 { return .error }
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
        case .error: return "Retrying · " + speeds
        // Progress is on the drive card below, so the header shows live speeds.
        case .uploading, .downloading: return speeds
        case .idle: return "Up to date"
        }
    }

    /// "↑ 3,4 MB/s · ↓ 62 KB/s"
    var speeds: String {
        let f = avgFiles >= 10 ? String(format: "%.0f", avgFiles) : String(format: "%.1f", avgFiles)
        return "↑ \(bytes(avgUp))/s · ↓ \(bytes(avgDown))/s" + (avgFiles >= 0.05 ? " · \(f) files/s" : "")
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

    func fileState(_ f: FileEntry) -> String { fileEvidence.state(for: f) }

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

    func pause() { warnings.intentionalPause(true); Task { await launchctl(["bootout", "\(domain)/\(agentLabel)"]) } }
    func resume() {
        warnings.intentionalPause(false)
        startMounting()
        Task { await launchctl(["bootstrap", domain, agentPlist]) }
    }

    /// Shows the pouring animation until the volume answers (or 90 s pass).
    private func startMounting() {
        mountAction = true
        refreshMounting()
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in self?.mountAction = false; self?.refreshMounting() }
    }

    /// "30s", "1m", "1h30m" → seconds (0 when empty or unparsable).
    nonisolated static func seconds(_ text: String) -> Double {
        var total = 0.0, number = ""
        for c in text {
            if c.isNumber || c == "." { number.append(c); continue }
            let n = Double(number) ?? 0; number = ""
            switch c { case "h": total += n * 3600; case "m": total += n * 60; case "s": total += n; default: break }
        }
        return total
    }

    private func refreshMounting() {
        let now = !snap.reachable && (mountAction || juicefsRunning)
        if snap.reachable { mountAction = false }
        if now != mounting { mounting = now; menuStatus.update(state, text: menuText, mounting: now) }
    }

    /// Whether a juicefs mount process exists, checked off the main thread while the volume is down.
    private func checkJuicefsProcess() {
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            p.arguments = ["-f", "juicefs mount"]
            p.standardOutput = Pipe(); p.standardError = Pipe()
            var running = false
            if (try? p.run()) != nil { p.waitUntilExit(); running = p.terminationStatus == 0 }
            let found = running
            await MainActor.run { self.juicefsRunning = found; self.refreshMounting() }
        }
    }
    func restart() {
        warnings.intentionalPause(false)
        Task {
            await launchctl(["bootout", "\(domain)/\(agentLabel)"])
            startMounting()
            await launchctl(["bootstrap", domain, agentPlist])
        }
    }
}
