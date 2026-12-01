import AppKit
import FinderSync
import os

private let log = Logger(subsystem: "com.falksinke.juicebar.finder", category: "badges")

/// Finder consumes only JuiceBar's published status file. URLs are handled lexically;
/// the extension never enumerates, stats, or reads the mounted filesystem.
final class FinderSync: FIFinderSync {
    private let controller = FIFinderSyncController.default()
    private var snapshot: BadgeSnapshot?
    private var monitoredMountPath: String?
    private var observedDirectories = Set<URL>()
    private var requestedURLs = Set<URL>()
    private var appliedIdentifiers: [String: String] = [:]
    private var stamp: FileStamp?
    private var refreshTimer: Timer?

    private struct FileStamp: Equatable {
        let modified: Date
        let size: UInt64
    }

    override init() {
        super.init()
        for state in BadgeState.allCases {
            controller.setBadgeImage(Self.image(for: state), label: Self.label(for: state),
                                     forBadgeIdentifier: state.rawValue)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(statusChanged), name: BadgeSnapshot.notification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        reload(force: true)
        log.notice("started, watching \(self.monitoredMountPath ?? "nothing (no status yet)", privacy: .public)")
        // The atomic snapshot changes at a different inode, so a vnode watcher is
        // inappropriate. Slow stat checks recover a missed distributed notification.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.reload()
        }
    }

    deinit {
        refreshTimer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func beginObservingDirectory(at url: URL) {
        guard relativePath(for: url) != nil else { return }
        let directory = lexicalURL(url, isDirectory: true)
        observedDirectories.insert(directory)
        requestedURLs.insert(directory)
        applyBadge(to: directory)
    }

    override func endObservingDirectory(at url: URL) {
        let directory = lexicalURL(url, isDirectory: true)
        observedDirectories.remove(directory)
        // Keep only requests still owned by an observed directory, or the mount
        // itself (which Finder may display in its sidebar).
        let retained = requestedURLs.filter { item in
            relativePath(for: item) == "" || observedDirectories.contains(item)
                || observedDirectories.contains(item.deletingLastPathComponent())
        }
        for item in requestedURLs.subtracting(retained) {
            setBadge("", for: item)
        }
        requestedURLs = retained
    }

    override func requestBadgeIdentifier(for url: URL) {
        guard url.isFileURL else { return }
        let item = lexicalURL(url)
        guard relativePath(for: item) != nil else {
            setBadge("", for: item)
            return
        }
        requestedURLs.insert(item)
        applyBadge(to: item)
    }

    @objc private func statusChanged() {
        reload(force: true)
    }

    @objc private func applicationTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier == snapshot?.publisherPID else { return }
        snapshot = nil
        for url in requestedURLs.union(observedDirectories) { setBadge("", for: url) }
    }

    private func publisherIsRunning(_ value: BadgeSnapshot) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: value.publisherPID) else { return false }
        return !app.isTerminated && app.bundleIdentifier == "com.falksinke.juicebar"
    }

    private func reload(force: Bool = false) {
        if let current = snapshot, !publisherIsRunning(current) {
            snapshot = nil
            for url in requestedURLs.union(observedDirectories) { setBadge("", for: url) }
        }
        guard let snapshotURL = BadgeSnapshot.fileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: snapshotURL.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber else {
            clear()
            return
        }
        let nextStamp = FileStamp(modified: modified, size: size.uint64Value)
        guard force || stamp != nextStamp else { return }
        guard let data = try? Data(contentsOf: snapshotURL),
              let value = try? JSONDecoder().decode(BadgeSnapshot.self, from: data),
              value.mount.hasPrefix("/"), value.mount != "/" else {
            clear()
            return
        }
        let mount = lexicalURL(URL(fileURLWithPath: value.mount, isDirectory: true))
        guard mount.path != "/" else {
            clear()
            return
        }
        // JuiceBar not running (or just restarting): keep watching the mount so Finder keeps
        // asking for badges, but show none until a fresh snapshot arrives.
        guard publisherIsRunning(value) else {
            if monitoredMountPath != mount.path {
                monitoredMountPath = mount.path
                controller.directoryURLs = [mount]
            }
            snapshot = nil
            stamp = nil
            for url in requestedURLs.union(observedDirectories) { setBadge("", for: url) }
            return
        }
        let mountChanged = monitoredMountPath != mount.path
        let changed = snapshot?.generation != value.generation
        if mountChanged { clear(); monitoredMountPath = nil }
        snapshot = value
        monitoredMountPath = mount.path
        stamp = nextStamp
        if mountChanged { controller.directoryURLs = [mount] }
        if changed {
            for url in requestedURLs.union(observedDirectories) { applyBadge(to: url) }
        }
    }

    private func clear() {
        for url in requestedURLs.union(observedDirectories) {
            setBadge("", for: url)
        }
        snapshot = nil
        monitoredMountPath = nil
        stamp = nil
        requestedURLs.removeAll()
        observedDirectories.removeAll()
        controller.directoryURLs = []
    }

    private func relativePath(for url: URL) -> String? {
        guard url.isFileURL, let mount = monitoredMountPath else { return nil }
        let path = lexicalPath(url.path)
        if path == mount { return "" }
        guard path.hasPrefix(mount + "/") else { return nil }
        return String(path.dropFirst(mount.count + 1))
    }

    /// Explicit directory hints prevent Foundation probing the mount for its type.
    private func lexicalURL(_ url: URL, isDirectory: Bool? = nil) -> URL {
        URL(fileURLWithPath: lexicalPath(url.path), isDirectory: isDirectory ?? url.hasDirectoryPath)
    }

    /// Do not use symlink resolution or resource values on Finder-provided URLs.
    private func lexicalPath(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    private func applyBadge(to url: URL) {
        guard let path = relativePath(for: url), let snapshot, snapshot.enabled else {
            setBadge("", for: url)
            return
        }
        let state: BadgeState? = snapshot.states[path] ?? (snapshot.complete ? .synced : nil)
        setBadge(state?.rawValue ?? "", for: url)
    }

    private func setBadge(_ identifier: String, for url: URL) {
        let path = lexicalPath(url.path)
        guard (appliedIdentifiers[path] ?? "") != identifier else { return }
        controller.setBadgeIdentifier(identifier, for: url)
        if identifier.isEmpty { appliedIdentifiers.removeValue(forKey: path) }
        else { appliedIdentifiers[path] = identifier }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let selected = controller.selectedItemURLs() ?? []
        let targeted = controller.targetedURL().map { [$0] } ?? []
        let urls = (selected.isEmpty ? targeted : selected).filter { relativePath(for: $0) != nil }
        guard !urls.isEmpty else { return nil }
        let menu = NSMenu()
        if urls.count == 1, let url = urls.first, relativePath(for: url) != "" {
            if url.hasDirectoryPath { addAction("Make Available Offline", host: "offline", path: url.path, to: menu) }
            addAction("Clone Instantly", host: "clone", path: url.path, to: menu)
        }
        let copy = NSMenuItem(title: "Copy Path", action: #selector(copyPaths(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = urls.map(\.path)
        menu.addItem(copy)
        let show = NSMenuItem(title: "Show in JuiceBar", action: #selector(showUploads), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        return menu
    }

    private func addAction(_ title: String, host: String, path: String, to menu: NSMenu) {
        var request = URLComponents()
        request.scheme = "juicebar"
        request.host = host
        request.queryItems = [URLQueryItem(name: "path", value: path)]
        let item = NSMenuItem(title: title, action: #selector(openAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = request.url
        menu.addItem(item)
    }

    @objc private func openAction(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    @objc private func copyPaths(_ sender: NSMenuItem) {
        guard let paths = sender.representedObject as? [String] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc private func showUploads() {
        NSWorkspace.shared.open(URL(string: "juicebar://uploads")!)
    }

    private static func label(for state: BadgeState) -> String {
        switch state {
        case .synced: return "Uploaded"
        case .pending: return "Waiting to upload"
        case .uploading: return "Uploading"
        }
    }

    /// Badges cross to Finder over XPC, so they must be real bitmaps, not lazily drawn images.
    private static func image(for state: BadgeState) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        for scale in [1, 2] {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 18 * scale, pixelsHigh: 18 * scale,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            rep.size = NSSize(width: 18, height: 18)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            draw(state)
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        return image
    }

    /// Native-looking badge: a white disc with a hairline grey ring and a grey SF Symbol,
    /// in the spirit of Finder's own iCloud status icons.
    private static func draw(_ state: BadgeState) {
        let disc = NSBezierPath(ovalIn: NSRect(x: 0.75, y: 0.75, width: 16.5, height: 16.5))
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 1; shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        NSColor.white.setFill(); disc.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0, alpha: 0.14).setStroke()
        disc.lineWidth = 0.5; disc.stroke()

        let name: String
        switch state {
        case .synced: name = "checkmark"
        case .pending: name = "clock"
        case .uploading: name = "arrow.up"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(white: 0.45, alpha: 1)]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = symbol.size
        symbol.draw(in: NSRect(x: 9 - size.width / 2, y: 9 - size.height / 2, width: size.width, height: size.height))
    }
}
