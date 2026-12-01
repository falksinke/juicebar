import AppKit
import UserNotifications
import SwiftUI

/// The gauge resets on mount restart. Recover the most recent success from the launch
/// agent's own log, reading backwards in blocks until we find a complete timestamp.
enum BackupHistory {
    static func latest(in path: String, settings: MountSettings, maximumBytes: UInt64 = .max) -> Date? {
        // Only associate a success with a process whose own startup records name this
        // mount and this local metadata database. Other deployments use the live gauge.
        guard settings.metaURL.hasPrefix("sqlite3://"), !settings.metaURL.contains("?") else { return nil }
        let metadataMarker = "<INFO>: Meta address: " + settings.metaURL + " "
        let mountMarker = " at \"" + settings.mountPoint + "\" ..."
        var successes: [Substring: Date] = [:]
        var mounted = Set<Substring>()
        var newest: Date?
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard var offset = try? file.seekToEnd() else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd HH:mm:ss"
        var fragment = Data()
        let lowerBound = offset - min(offset, maximumBytes)
        while offset > lowerBound {
            let count = min(offset - lowerBound, 65_536)
            offset -= count
            guard (try? file.seek(toOffset: offset)) != nil,
                  var data = try? file.read(upToCount: Int(count)), !data.isEmpty else { return nil }
            data.append(fragment)
            let lines = data.split(separator: 10, omittingEmptySubsequences: false)
            for line in (offset == 0 ? lines[...] : lines.dropFirst()).reversed() {
                guard line.count >= 19, line.range(of: Data("<INFO>: backup metadata succeed".utf8)) != nil ||
                      line.range(of: Data("<INFO>: Mounting volume ".utf8)) != nil ||
                      line.range(of: Data("<INFO>: Meta address: ".utf8)) != nil else { continue }
                let message = String(decoding: line, as: UTF8.self)
                guard let start = message.range(of: "juicefs[")?.upperBound,
                      let end = message[start...].firstIndex(of: "]") else { continue }
                let pid = message[start..<end]
                if message.contains("<INFO>: backup metadata succeed"), successes[pid] == nil {
                    successes[pid] = format.date(from: String(message.prefix(19)))
                } else if message.contains("<INFO>: Mounting volume ") {
                    if message.contains(mountMarker) { mounted.insert(pid) }
                    else { successes[pid] = nil; mounted.remove(pid) }
                } else if message.contains("<INFO>: Meta address: ") {
                    if mounted.contains(pid), message.contains(metadataMarker), let date = successes[pid] {
                        newest = max(newest ?? date, date)
                    }
                    successes[pid] = nil
                    mounted.remove(pid)
                }
                if let newest, successes.values.allSatisfy({ $0 <= newest }) { return newest }
            }
            fragment = Data((lines.first ?? Data()).prefix(65_536))
        }
        return newest
    }
}

@MainActor
final class DriveWarnings: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static weak var current: DriveWarnings?
    @Published var messages: [String] = []
    private var active: [String: String] = [:]
    private var settings = MountSettings()
    private var absentSince: Date?
    @Published private(set) var latestBackup: Date?
    @Published private var safetySampleAt: Date?
    private var stagedBytes: Double?

    func safetyFacts(at now: Date) -> (waiting: String, backup: String) {
        guard let sample = safetySampleAt, (0...8).contains(now.timeIntervalSince(sample)) else {
            return ("Unknown", "Unknown")
        }
        let waiting = stagedBytes.map { $0 == 0 ? "0 B" : bytes($0) } ?? "Unknown"
        return (waiting, latestBackup.map(ago) ?? "Unknown")
    }
    private var pending = false
    private var pendingNoticeAt: Date?
    private var logRevision: [String: Date] = [:]
    private var nextDiskCheck = Date.distantPast
    private var inspecting = false
    private var paused = false
    private(set) var live = false

    func configure(_ next: MountSettings) {
        if next.metaURL != settings.metaURL || next.mountPoint != settings.mountPoint {
            safetySampleAt = nil; stagedBytes = nil
            latestBackup = nil; logRevision = [:]; pending = false; absentSince = nil
            active = [:]; messages = []
        }
        settings = next
        nextDiskCheck = .distantPast
    }

    func start() {
        live = true
        Self.current = self
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(willPowerOff), name: NSWorkspace.willPowerOffNotification, object: nil)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list])
    }

    func intentionalPause(_ value: Bool) { paused = value; absentSince = nil }
    func sample(_ snapshot: Snapshot?) {
        stagedBytes = snapshot.flatMap { $0.measured.contains(.stagedBytes) ? $0.stagingBytes : nil }
        safetySampleAt = snapshot?.reachable == true ? Date() : nil
        if let timestamp = snapshot?.lastBackup, timestamp > 0 { remember(Date(timeIntervalSince1970: timestamp)) }
        guard live else { return }
        if let snapshot, snapshot.reachable, !snapshot.version.isEmpty {
            pending = snapshot.stagingBlocks > 0 || snapshot.stagingBytes > 0
            if !pending { set("uploads", nil) }
        }
        let now = Date()
        if settings.exists && (settings.keepAlive || settings.runAtLoad) && !paused && !Monitor.inMountTable(settings.mountPoint) {
            if absentSince == nil { absentSince = now }
        } else { absentSince = nil }
        set("mount", absentSince.map { now.timeIntervalSince($0) >= 60 } == true ?
            "The launch agent should be mounting this drive. It has been missing for over a minute." : nil)
        evaluateBackup(now)
        guard settings.exists, !inspecting, now >= nextDiskCheck else { return }
        nextDiskCheck = now.addingTimeInterval(60)
        inspecting = true
        let captured = settings, previous = logRevision
        let plist = MountSettings.readPlist() ?? [:]
        let logs = Set(["StandardErrorPath", "StandardOutPath"].compactMap { plist[$0] as? String })
        Task {
            let result = await Task.detached(priority: .utility) {
                var revisions = previous
                var last: Date?
                for path in logs {
                    guard let path = try? BadgeMetadata.localPath(path, outside: captured.mountPoint),
                          let stamp = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                          stamp != previous[path] else { continue }
                    revisions[path] = stamp
                    if let date = BackupHistory.latest(in: path, settings: captured) { last = max(last ?? date, date) }
                }
                return (Self.diskWarning(captured), last, revisions)
            }.value
            inspecting = false
            guard captured == settings else { return }
            logRevision = result.2
            set("disk", result.0)
            if let date = result.1 { remember(date) }
            evaluateBackup(Date())
        }
    }

    private func remember(_ date: Date) {
        guard date <= Date().addingTimeInterval(60) else { return }
        if latestBackup.map({ date > $0 }) ?? true { latestBackup = date }
    }
    private func evaluateBackup(_ now: Date) {
        if let date = latestBackup {
            set("backup", now.timeIntervalSince(date) > 36 * 3600 ?
                "Last confirmed metadata backup was \(date.formatted(date: .abbreviated, time: .shortened)), over 36 hours ago." : nil)
        } else if settings.exists && settings.get("backup-meta") == "0" {
            set("backup", "Automatic metadata backup is disabled. Last successful backup is unknown.")
        } else if settings.exists && !logRevision.isEmpty && !inspecting {
            set("backup", "No successful metadata backup is visible in the mount metrics or launch-agent logs.")
        }
    }

    nonisolated static func diskWarning(_ settings: MountSettings) -> String? {
        let config = settings.get("cache-dir")
        let locations = config.isEmpty ? "~/.juicefs/cache" : config
        guard locations != "memory" else { return nil }
        let reserve = Double(settings.get("free-space-ratio")) ?? 0.1
        for part in locations.split(whereSeparator: { $0 == ":" || $0 == "," }) {
            guard let path = try? BadgeMetadata.localPath(String(part), outside: settings.mountPoint) else { continue }
            var disk = statfs()
            guard statfs(path, &disk) == 0 else { continue }
            let free = Double(disk.f_bavail) * Double(disk.f_bsize)
            let total = Double(disk.f_blocks) * Double(disk.f_bsize)
            if free < max(10_000_000_000, total * reserve) {
                return "\(bytes(free)) free on the cache disk for \(path). JuiceFS reserves \(Int(reserve * 100))%; JuiceBar also warns below 10 GB."
            }
        }
        return nil
    }

    private func set(_ id: String, _ text: String?) {
        guard active[id] != text else { return }
        let new = active[id] == nil
        active[id] = text
        messages = ["uploads", "disk", "backup", "mount"].compactMap { active[$0] }
        if new, let text, id != "uploads" { deliver(id, text) {} }
    }
    private func deliver(_ id: String, _ text: String, done: @escaping () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "JuiceBar"
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "juicebar." + id, content: content, trigger: nil)) { _ in
            DispatchQueue.main.async { done() }
        }
    }

    @objc private func willSleep() { _ = transition("sleep") {} }
    @objc private func willPowerOff() { _ = transition("logout or shutdown") {} }

    /// Keep the last known queue through temporary metrics failures.
    func transition(_ event: String, done: @escaping () -> Void) -> Bool {
        guard pending else { return false }
        let text = "Uploads were still queued before \(event). Keep the writeback cache on this Mac until JuiceFS finishes uploading."
        set("uploads", text)
        if let when = pendingNoticeAt, Date().timeIntervalSince(when) < 2 { return false }
        pendingNoticeAt = Date()
        deliver("uploads", text, done: done)
        return true
    }
}

@MainActor
final class JuiceBarAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var replied = false
        let finish = {
            if !replied { replied = true; sender.reply(toApplicationShouldTerminate: true) }
        }
        guard DriveWarnings.current?.transition("quitting JuiceBar", done: finish) == true else { return .terminateNow }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish() }
        return .terminateLater
    }
}

struct DriveWarningBanners: View {
    @ObservedObject var warnings: DriveWarnings
    var body: some View {
        ForEach(warnings.messages, id: \.self) { text in
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Color.orange.opacity(0.16))
        }
    }
}
