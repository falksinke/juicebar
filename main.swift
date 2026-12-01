import SwiftUI
import AppKit

// MARK: - Headless helpers (previews and checks)

@MainActor
enum Preview {
    static func sampleMonitor(state: Monitor.State = .uploading) -> Monitor {
        let mon = Monitor(live: false)
        var snap = Snapshot()
        snap.reachable = state != .notMounted
        snap.putBytes = 251_658_240; snap.getBytes = 18_400_000
        snap.cacheBytes = 1_400_000_000; snap.usedSpace = 305_000_000; snap.uptime = 4300
        snap.version = "1.4.2"
        if state == .uploading || state == .error {
            snap.stagingBytes = 90_000_000; snap.stagingBlocks = 22; snap.uploading = 6
        }
        if state == .error { snap.errors = 3 } else { snap.errors = 1 }
        snap.measured = [.put, .get, .blocks, .stagedBytes, .uploading, .objectErrors, .stagingErrors]
        snap.processStart = 100
        var previous = snap
        if state == .error { previous.errors -= 1 }
        mon.newUploadError = snap.hasNewErrors(since: previous)
        snap.lastBackup = Date().addingTimeInterval(-48 * 60).timeIntervalSince1970
        mon.warnings.sample(snap)
        mon.snap = snap
        mon.upRate = state == .uploading ? 3_400_000 : 0
        mon.batchDone = 60_000_000; mon.batchTotal = state == .idle ? 0 : 150_000_000
        mon.writeback = true
        let now = Date()
        let names: [(String, String, Double, Int64)] = [
            ("ms102-239-prompt-2.png", "/azure-academy/Anki/media", -2, 184_220),
            ("source-c.jsonl", "/azure-academy/work/coverage-gap-nl", -5, 2_410_000),
            ("missing-items-report.md", "/azure-academy", -40, 18_300),
            ("gap-fill-card-proposal.md", "/azure-academy", -300, 9_800),
            ("_test.bin", "", -900, 104_857_600),
        ]
        mon.files = names.map { n in
            FileEntry(id: mountPath + n.1 + "/" + n.0, name: n.0, modified: now.addingTimeInterval(n.2), size: n.3)
        }
        mon.fileEvidence = FileBadgeEvidence(mount: mountPath, sampledAt: now, complete: true,
            states: state == .uploading || state == .error
                ? ["azure-academy/Anki/media/ms102-239-prompt-2.png": .uploading,
                   "azure-academy/work/coverage-gap-nl/source-c.jsonl": .pending] : [:])
        for n in 0..<60 {
            let t: Date = now.addingTimeInterval(Double(n - 60) * 2.0)
            let up: Double = abs(sin(Double(n) / 6.0)) * 4_000_000.0
            let down: Double = (n % 17 == 0) ? 900_000.0 : 0.0
            mon.history.append(RatePoint(t: t, up: up, down: down))
        }
        return mon
    }

    static func write<V: View>(_ v: V, to path: String, width: CGFloat, dark: Bool) {
        let content = v.frame(width: width)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let r = ImageRenderer(content: content)
        r.scale = 2
        if let cg = r.cgImage,
           let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    static func renderUI(prefix: String, developerOnly: Bool) {
        BadgeFixtures.render(prefix: prefix)
        let up = sampleMonitor(state: .uploading)
        var baseline = up.snap
        baseline.errors = 12
        var next = baseline
        next.errors += 1
        precondition(!baseline.hasNewErrors(since: nil) && !baseline.hasNewErrors(since: baseline))
        precondition(next.hasNewErrors(since: baseline))
        next.processStart = 101
        precondition(!next.hasNewErrors(since: baseline))
        print("Retry state: baseline, unchanged counter, new error and remount passed")
        let safe = sampleMonitor(state: .idle)
        let facts = safe.warnings.safetyFacts(at: Date())
        precondition(facts.waiting == "0 B" && facts.backup != "Unknown")
        let stale = safe.warnings.safetyFacts(at: Date().addingTimeInterval(10))
        precondition(stale.waiting == "Unknown" && stale.backup == "Unknown")
        safe.warnings.sample(nil)
        write(DriveSafetyFacts(warnings: safe.warnings).padding(), to: prefix + "-safety-unknown.png", width: 300, dark: false)
        print("Drive safety: fresh empty queue, confirmed backup and stale telemetry passed")
        let sm = SettingsModel()
        let warning = sampleMonitor()
        warning.warnings.messages = ["Uploads were still queued before sleep. Keep the writeback cache on this Mac until JuiceFS finishes uploading."]
        write(DriveWarningBanners(warnings: warning.warnings), to: prefix + "-warnings.png", width: 300, dark: false)
        write(TrashBrowserPage(sample: true).padding(28), to: prefix + "-trash.png", width: 720, dark: false)
        let developer = VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Developer")
            LocalFoldersSection(sample: true)
            OfflineSection(sample: true)
            GitMaintenanceSection()
        }
        if developerOnly {
            write(developer.padding(28), to: prefix + "-developer.png", width: 720, dark: false)
            return
        }
        write(DeveloperPage(m: up, sm: sm, sample: true).padding(28), to: prefix + "-developer.png", width: 720, dark: false)
        write(S3CostPage(model: up.s3Cost).padding(28), to: prefix + "-cost.png", width: 720, dark: false)
        write(Panel(m: up, winUI: WindowUI()), to: prefix + "-panel.png", width: 300, dark: false)
        write(Panel(m: up, winUI: WindowUI()), to: prefix + "-panel-dark.png", width: 300, dark: true)
        let steady = sampleMonitor(state: .uploading)
        steady.batch = BatchCheck.stable()
        write(Panel(m: steady, winUI: WindowUI()), to: prefix + "-panel-eta.png", width: 300, dark: false)
        steady.batch.armNotification()
        write(Panel(m: steady, winUI: WindowUI()), to: prefix + "-panel-notification.png", width: 300, dark: true)
        let completed = sampleMonitor(state: .idle)
        completed.batch = BatchCheck.finished(at: Date().addingTimeInterval(-8))
        write(Panel(m: completed, winUI: WindowUI()), to: prefix + "-panel-receipt.png", width: 300, dark: false)
        write(Panel(m: completed, winUI: WindowUI()), to: prefix + "-panel-receipt-dark.png", width: 300, dark: true)
        write(OverviewPage(m: up).padding(28), to: prefix + "-overview.png", width: 720, dark: false)
        write(UploadsPage(m: sampleMonitor(state: .error)).padding(28), to: prefix + "-uploads.png", width: 720, dark: false)
        write(UploadsPage(m: up).padding(28), to: prefix + "-uploads-dark.png", width: 720, dark: true)
        write(CachePage(m: up, sm: sm).padding(28), to: prefix + "-cache.png", width: 720, dark: false)
        write(GeneralPage(m: up, sm: sm).padding(28), to: prefix + "-general.png", width: 720, dark: false)
        write(NetworkPage(m: up, sm: sm).padding(28), to: prefix + "-network.png", width: 720, dark: false)
        write(MetadataPage(m: up, sm: sm).padding(28), to: prefix + "-metadata.png", width: 720, dark: false)
        write(AdvancedPage(m: up, sm: sm).padding(28), to: prefix + "-advanced.png", width: 720, dark: false)
        let hits = ["leadership-academy/README.md", "project-management-academy/site/begrippen.js",
                    "project-management-academy/work/concepten", "codex-offload/notes/dag-018-begrippen.json", "visuals-work/cover.png"]
            .enumerated().map { SearchHit(id: UInt32($0.offset), path: $0.element, isFolder: !$0.element.contains(".")) }
        let rows = VStack(spacing: 0) { ForEach(hits) { SearchRow(hit: $0, selected: $0.id == 1, open: {}, reveal: {}) } }.padding(.horizontal, 18).padding(.vertical, 8)
        write(rows, to: prefix + "-search.png", width: 300, dark: false)
        write(rows, to: prefix + "-search-dark.png", width: 300, dark: true)
    }

    static func renderMounting(path: String) {
        let n = MenuBarStatus.frames, scale: CGFloat = 4
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(22 * scale) * n, pixelsHigh: Int(26 * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ctx
        NSColor(white: 0.92, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
        for f in 0..<n { mountingImage(f).draw(in: NSRect(x: CGFloat(f) * 22 * scale + 2 * scale, y: 4 * scale, width: 18 * scale, height: 18 * scale)) }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    static func renderIcons(path: String) {
        let states: [(Monitor.State, String?)] = [(.idle, nil), (.uploading, "42%"), (.downloading, "↓"), (.error, "!"), (.notMounted, "Off")]
        let scale: CGFloat = 6
        let images = states.map { menuBarImage($0.0, text: $0.1) }
        let cellW = (images.map { $0.size.width }.max() ?? 18) + 8
        let w = Int(cellW * scale) * states.count, h = Int(26 * scale) * 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        // top row: light menu bar, bottom row: dark menu bar
        NSColor(white: 0.92, alpha: 1).setFill(); NSRect(x: 0, y: CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h) / 2).fill()
        NSColor(white: 0.16, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h) / 2).fill()
        for (n, img) in images.enumerated() {
            for row in 0..<2 {
                let tint: NSColor = row == 0 ? .black : .white
                let tinted = NSImage(size: img.size, flipped: false) { r in
                    img.draw(in: r)
                    tint.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let x = CGFloat(n) * cellW * scale + 4 * scale
                let y = (row == 0 ? CGFloat(h) / 2 : 0) + 4 * scale
                tinted.draw(in: NSRect(x: x, y: y, width: img.size.width * scale, height: 18 * scale))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}

nonisolated(unsafe) var _testWatcher: FileWatcher?

// MARK: - App

@main
enum JuiceBarEntry {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--status") {
            guard args == ["--status", "--json"] else {
                FileHandle.standardError.write(Data("Usage: JuiceBar --status --json\n".utf8))
                exit(64)
            }
            do { try DriveStatus.run() }
            catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        JuiceBarApp.main()
    }
}

struct JuiceBarApp: App {
    @NSApplicationDelegateAdaptor(JuiceBarAppDelegate.self) private var delegate
    private static let monitor = Monitor()
    @StateObject private var winUI = WindowUI()
    @StateObject private var sm = SettingsModel()

    init() {
        let args = CommandLine.arguments
        if args.contains("--batch-test") { BatchCheck.run(); exit(0) }
        if args.contains("--s3-cost-test") { S3CostCheck.run() }
        if args.contains("--badge-status-test") {
            do { try checkBadgeStatus(); exit(0) }
            catch {
                FileHandle.standardError.write(Data(("Badge status unavailable: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        if let i = args.firstIndex(of: "--render-mounting"), i + 1 < args.count {
            MainActor.assumeIsolated { Preview.renderMounting(path: args[i + 1]) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-icons"), i + 1 < args.count {
            MainActor.assumeIsolated { Preview.renderIcons(path: args[i + 1]) }
            exit(0)
        }
        // Turns the myspace passage on or off for every installed agent tool and prints the result.
        if let i = args.firstIndex(of: "--agent-instructions"), i + 1 < args.count, ["on", "off"].contains(args[i + 1]) {
            MainActor.assumeIsolated {
                let a = AgentInstructions(), on = args[i + 1] == "on"
                for t in AgentInstructions.Tool.allCases where a.installed(t) || a.enabled.contains(t) {
                    a.set(t, on)
                    print("\(t.rawValue): \(a.enabled.contains(t) ? "on" : "off")\(a.error.map { " (" + $0 + ")" } ?? "")  \(t.path)")
                }
            }
            exit(0)
        }
        // Switches every agent tool on and off in a copy of the real files and checks nothing else changed.
        if let i = args.firstIndex(of: "--agent-instructions-test"), i + 1 < args.count {
            MainActor.assumeIsolated {
                let real = NSHomeDirectory(), tmp = args[i + 1]
                AgentInstructions.root = tmp
                for t in AgentInstructions.Tool.allCases {
                    let src = real + t.path.dropFirst(tmp.count)
                    try? FileManager.default.createDirectory(atPath: t.home, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(atPath: t.path)
                    try? FileManager.default.copyItem(atPath: String(src), toPath: t.path)
                }
                let a = AgentInstructions()
                for t in AgentInstructions.Tool.allCases {
                    let before = FileManager.default.contents(atPath: t.path)
                    a.set(t, true)
                    let on = a.enabled.contains(t)
                    a.set(t, true) // twice: must not add a second block
                    let text = (try? String(contentsOfFile: t.path, encoding: .utf8)) ?? ""
                    let blocks = text.components(separatedBy: AgentInstructions.begin).count - 1
                    a.set(t, false)
                    let after = FileManager.default.contents(atPath: t.path)
                    let same = t == .opencode
                        ? (try? JSONSerialization.jsonObject(with: after ?? Data()) as? NSDictionary) == (try? JSONSerialization.jsonObject(with: before ?? Data()) as? NSDictionary)
                        : (after == before || (before == nil && (after?.isEmpty ?? true)))
                    print("\(t.rawValue): on=\(on) blocks=\(t == .opencode ? "n/a" : String(blocks)) restoredAfterOff=\(same) error=\(a.error ?? "none")")
                }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-volume-icon"), i + 1 < args.count {
            MainActor.assumeIsolated { writeIconset(args[i + 1], draw: drawVolumeIcon) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-app-icon"), i + 1 < args.count {
            MainActor.assumeIsolated { writeAppIconset(args[i + 1]) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-ui"), i + 1 < args.count {
            MainActor.assumeIsolated { Preview.renderUI(prefix: args[i + 1], developerOnly: args.contains("--developer-only")) }
            exit(0)
        }
        // Prints parsed settings and the arguments that would be written (writes nothing).
        if args.contains("--settings-dryrun") {
            let s = MountSettings.load()
            let cur = MountSettings.readArgs() ?? []
            print("current:  \(cur.joined(separator: " "))")
            print("rebuilt:  \(s.arguments().joined(separator: " "))")
            print("same flags: \(Set(s.arguments()) == Set(cur) && s.arguments().count == cur.count)")
            print("runAtLoad=\(s.runAtLoad) keepAlive=\(s.keepAlive) fuse=\(s.fuse) extra=\(s.extra)")
            // parse a tricky made-up command and print it back
            let t = MountSettings.parse(["/bin/juicefs", "mount", "redis://h/1", "/mnt", "--writeback", "--cache-size=2048",
                                         "-o", "noappledouble,volname=Juice", "--foo", "bar", "--baz", "--backup-meta", "24h"])
            print("test:     \(t.arguments().joined(separator: " "))")
            exit(0)
        }
        // Times loading every path from the metadata database and a few fuzzy queries.
        if let i = args.firstIndex(of: "--search-test") {
            let meta = MountSettings.load().metaURL
            let db = String(meta.dropFirst("sqlite3://".count))
            var t = Date()
            let rows = FileSearch.readPaths(db)
            print(String(format: "read %d paths in %.0f ms", rows.count, Date().timeIntervalSince(t) * 1000))
            t = Date()
            var buf = Data()
            for r in rows { buf.append(contentsOf: Array(r.path.utf8)); buf.append(10) }
            let idx = buf.withUnsafeBytes { js_index_new($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            print(String(format: "built index of %d in %.0f ms", js_index_len(idx), Date().timeIntervalSince(t) * 1000))
            let queries = args.count > i + 1 ? [args[i + 1]] : ["begrippen", "dag18beg", "readme", "acad/lead/json", "zzqx"]
            for q in queries {
                var items = [UInt32](repeating: 0, count: 5), scores = items, total: UInt32 = 0
                t = Date()
                let n = Int(js_search(idx, q, 5, &items, &scores, &total))
                print(String(format: "\n%@: %d matches in %.1f ms", q, total, Date().timeIntervalSince(t) * 1000))
                for k in 0..<n { print("  \(scores[k])  \(rows[Int(items[k])].path)") }
            }
            js_index_free(idx)
            exit(0)
        }
        // Prints file events on the mount for 12s.
        if args.contains("--watch-test") {
            let w = FileWatcher()
            w.onEvents = { evs in for e in evs { print(String(format: "event 0x%x %@", e.flags, e.path)); fflush(stdout) } }
            w.start(path: mountPath)
            _testWatcher = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(0) }
        }
        DispatchQueue.main.async { AppearanceModel.shared.apply(); DriveIcon.shared.start(); OfflinePins.shared.start(); AgentInstructions().sync() }
    }

    var body: some Scene {
        let monitor = Self.monitor
        MenuBarExtra {
            Panel(m: monitor, winUI: winUI)
        } label: {
            MenuBarLabel(status: monitor.menuStatus)
        }
        .menuBarExtraStyle(.window)

        Window("JuiceBar", id: "main") {
            MainWindow(m: monitor, winUI: winUI, sm: sm)
                .handlesExternalEvents(preferring: ["uploads", "clone", "offline"], allowing: ["uploads", "clone", "offline"])
                .onOpenURL { url in
                    guard url == URL(string: "juicebar://uploads") else {
                        if url.host == "offline" { winUI.query = ""; winUI.page = .developer }
                        FinderActions.handle(url)
                        return
                    }
                    winUI.query = ""
                    winUI.page = .uploads
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .handlesExternalEvents(matching: ["uploads", "clone", "offline"])
        .defaultSize(width: 960, height: 680)
    }
}
