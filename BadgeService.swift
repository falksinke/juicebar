import Foundation

/// A path is active while we can see its own blocks draining during a live upload.
struct BadgeActivity {
    private(set) var files: [String: Set<String>] = [:]
    private var drained: [String: Date] = [:]
    var active = false

    mutating func update(_ next: [String: Set<String>], staged: Set<String>, now: Date) {
        drained = drained.filter { next[$0.key] != nil && now.timeIntervalSince($0.value) < 5 }
        if active {
            for (path, blocks) in next {
                if let before = files[path], !before.isSubset(of: staged),
                   !before.isDisjoint(with: blocks) {
                    drained[path] = now
                }
            }
        }
        files = next
    }

    mutating func updateMetrics(active next: Bool, now: Date) -> Bool {
        let count = drained.count
        drained = drained.filter { next && now.timeIntervalSince($0.value) < 5 }
        let changed = next != active || drained.count != count
        active = next
        return changed
    }

    func states(now: Date, mountActivity: Bool) -> [String: BadgeState] {
        var result: [String: BadgeState] = [:]
        for path in files.keys {
            let recent = drained[path].map { now.timeIntervalSince($0) < 5 } ?? false
            let state: BadgeState = active && recent ? .uploading : .pending
            var ancestor = path
            while true {
                if result[ancestor] == .uploading || result[ancestor] == state { break }
                result[ancestor] = state
                guard !ancestor.isEmpty else { break }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
        }
        if active && mountActivity { result[""] = .uploading }
        return result
    }
}

/// SQLite, staging enumeration and publication all run on the same utility queue.
final class BadgeService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "juicebar.finder-status", qos: .utility)
    private let staging = FileWatcher()
    private var settings: MountSettings?
    private var enabled = false
    private var reader: BadgeReader?
    private var activity = BadgeActivity()
    private var previous: BadgeSnapshot?
    private var scheduled = false
    private var recentPaths = Set<String>()
    private var stagingDirty = true
    private var stagingWatching = false
    private var available = false
    private var lastBlocks: Double?
    private var lastError: String?
    private var retry: DispatchWorkItem?

    init() {
        staging.onEvents = { [weak self] _ in self?.changed(stagingChanged: true) }
    }

    func configure(_ next: MountSettings, enabled: Bool) {
        queue.async { [self] in
            guard settings != next || self.enabled != enabled else { return }
            staging.stop()
            stagingWatching = false
            retry?.cancel()
            retry = nil
            settings = next
            self.enabled = enabled
            reader = nil
            activity = BadgeActivity()
            recentPaths.removeAll()
            stagingDirty = true
            available = false
            lastBlocks = nil
            publish()
            if enabled { schedule() }
        }
    }

    func changed(paths: [String] = [], stagingChanged: Bool = false) {
        queue.async { [self] in
            guard enabled, let mount = settings?.mountPoint else { return }
            stagingDirty = stagingDirty || stagingChanged
            let prefix = mount.hasSuffix("/") ? mount : mount + "/"
            for path in paths where path.hasPrefix(prefix) && recentPaths.count < 512 {
                recentPaths.insert(String(path.dropFirst(prefix.count)))
            }
            schedule()
        }
    }

    func metrics(_ snapshot: Snapshot?) {
        queue.async { [self] in
            guard enabled else { return }
            let changed = activity.updateMetrics(active: (snapshot?.uploading ?? 0) > 0, now: Date())
            if let blocks = snapshot?.stagingBlocks, blocks != lastBlocks {
                lastBlocks = blocks
                stagingDirty = true
                schedule()
            }
            if changed || previous == nil { publish() }
        }
    }

    private func schedule() {
        guard enabled, !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            scheduled = false
            if enabled { refresh() }
        }
    }

    private func refresh() {
        guard let settings else { return }
        do {
            if reader == nil {
                let new = try BadgeReader(settings: settings)
                reader = new
                stagingWatching = new.stagingRoots.isEmpty || staging.start(paths: new.stagingRoots)
            }
            guard let reader else { return }
            let files = try reader.read(recentPaths: Array(recentPaths), stagingChanged: stagingDirty || !stagingWatching)
            stagingDirty = false
            recentPaths.removeAll(keepingCapacity: true)
            activity.update(files, staged: reader.stagedKeys, now: Date())
            available = true
            lastError = nil
            if reader.unresolvedSliceCount > 0 { retryLater() }
        } catch {
            available = false
            let message = error.localizedDescription
            if message != lastError { NSLog("JuiceBar Finder: %@", message) }
            lastError = message
            reader = nil
            staging.stop()
            stagingWatching = false
            retryLater()
        }
        publish()
    }

    private func retryLater() {
        guard retry == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            retry = nil
            schedule()
        }
        retry = work
        queue.asyncAfter(deadline: .now() + 10, execute: work)
    }

    private func publish() {
        guard let settings else { return }
        let ready = enabled && available
        let states = ready ? activity.states(now: Date(), mountActivity: settings.get("subdir").isEmpty) : [:]
        let current = BadgeSnapshot(mount: settings.mountPoint, enabled: ready,
                                    complete: ready && reader?.unresolvedSliceCount == 0, states: states)
        if let previous, previous.enabled == current.enabled, previous.complete == current.complete,
           previous.mount == current.mount, previous.states == current.states { return }
        do {
            guard let url = BadgeSnapshot.fileURL else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Keep path names private even if the existing support directory is shared.
            let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: false)
            guard FileManager.default.createFile(atPath: temp.path, contents: nil,
                attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            defer { try? FileManager.default.removeItem(at: temp) }
            let handle = try FileHandle(forWritingTo: temp)
            try handle.write(contentsOf: JSONEncoder().encode(current))
            try handle.close()
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            previous = current
            DistributedNotificationCenter.default().postNotificationName(BadgeSnapshot.notification,
                object: nil, userInfo: nil, deliverImmediately: true)
        } catch {
            NSLog("JuiceBar Finder: could not publish status: %@", error.localizedDescription)
        }
    }
}
