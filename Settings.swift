import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Flag catalogue
//
// Every `juicefs mount` option JuiceBar can edit. Values are kept as the CLI strings, so anything
// JuiceBar writes is exactly what you would type in a terminal. Flags not listed here are kept as-is.

struct FlagDef: Identifiable {
    enum Kind {
        case toggle
        case stepper(ClosedRange<Int>, step: Int, unit: String, zero: String?)
        case choice([(value: String, label: String)], segmented: Bool)
        case text(placeholder: String)
        case folder
        case gb(ClosedRange<Double>)   // stored in MiB, shown in GB
    }
    let key: String
    let title: String
    var note: String? = nil
    let kind: Kind
    let def: String                    // JuiceFS's own default; values equal to it are left out
    var id: String { key }
    var isToggle: Bool { if case .toggle = kind { return true } else { return false } }
}

enum Flags {
    private static func dur(_ pairs: [(String, String)]) -> [(value: String, label: String)] {
        pairs.map { (value: $0.0, label: $0.1) }
    }

    static let all: [FlagDef] = [
        // Cache
        FlagDef(key: "cache-size", title: "Cache size",
                note: "Recently read blocks kept on this Mac. The cache also stops growing when free disk space drops below the reserve.",
                kind: .gb(1...200), def: "102400"),
        FlagDef(key: "free-space-ratio", title: "Keep disk free",
                kind: .choice(dur([("0.05", "5%"), ("0.1", "10%"), ("0.15", "15%"), ("0.2", "20%"), ("0.3", "30%")]), segmented: true),
                def: "0.1"),
        FlagDef(key: "cache-dir", title: "Cache location", note: "Default: ~/.juicefs/cache",
                kind: .folder, def: ""),
        FlagDef(key: "buffer-size", title: "Read/write buffer (MiB)",
                kind: .choice(dur([("128", "128"), ("300", "300"), ("512", "512"), ("1024", "1024"), ("2048", "2048")]), segmented: true),
                def: "300"),
        FlagDef(key: "prefetch", title: "Prefetch blocks",
                note: "Blocks read ahead in parallel. Higher is faster for big sequential reads.",
                kind: .stepper(0...8, step: 1, unit: "", zero: "Off"), def: "1"),
        FlagDef(key: "cache-eviction", title: "Eviction policy",
                kind: .choice(dur([("2-random", "2-random"), ("lru", "Least recently used"), ("none", "Never evict")]), segmented: false),
                def: "2-random"),
        FlagDef(key: "cache-expire", title: "Expire unused blocks",
                kind: .choice(dur([("0", "Never"), ("24h", "After a day"), ("168h", "After a week"), ("720h", "After 30 days")]), segmented: false),
                def: "0"),
        FlagDef(key: "cache-partial-only", title: "Cache only small and random reads",
                note: "Skips caching big sequential reads, which are usually fast enough from S3.",
                kind: .toggle, def: "false"),
        FlagDef(key: "cache-large-write", title: "Keep uploaded blocks in the cache",
                note: "Files you just wrote open instantly afterwards, at the cost of cache space.",
                kind: .toggle, def: "false"),
        FlagDef(key: "verify-cache-checksum", title: "Cache checksums",
                kind: .choice(dur([("none", "None"), ("full", "Full"), ("shrink", "Shrink"), ("extend", "Extend")]), segmented: true),
                def: "extend"),

        // Network
        FlagDef(key: "max-uploads", title: "Parallel uploads", kind: .stepper(1...100, step: 1, unit: "", zero: nil), def: "20"),
        FlagDef(key: "max-downloads", title: "Parallel downloads", kind: .stepper(10...500, step: 10, unit: "", zero: nil), def: "200"),
        FlagDef(key: "upload-limit", title: "Upload limit", kind: .stepper(0...1000, step: 10, unit: "Mbps", zero: "Unlimited"), def: "0"),
        FlagDef(key: "download-limit", title: "Download limit", kind: .stepper(0...1000, step: 10, unit: "Mbps", zero: "Unlimited"), def: "0"),
        FlagDef(key: "writeback", title: "Background uploads (writeback)",
                note: "Writes finish instantly and upload later. Faster, but S3 can lag behind your disk, and the local cache must stay intact until it catches up.",
                kind: .toggle, def: "false"),
        FlagDef(key: "upload-delay", title: "Delay uploads",
                note: "Wait before uploading, so files that are rewritten or deleted quickly never upload.",
                kind: .choice(dur([("0s", "No delay"), ("30s", "30 seconds"), ("1m", "1 minute"), ("10m", "10 minutes"), ("1h", "1 hour")]), segmented: false),
                def: "0s"),
        FlagDef(key: "upload-hours", title: "Upload delayed blocks only between",
                note: "Hours as start-end, for example 1-6 for night uploads. Empty means any time.",
                kind: .text(placeholder: "any time"), def: ""),
        FlagDef(key: "put-timeout", title: "Upload timeout",
                kind: .choice(dur([("30s", "30 s"), ("60s", "60 s"), ("120s", "2 min"), ("300s", "5 min")]), segmented: false), def: "60s"),
        FlagDef(key: "get-timeout", title: "Download timeout",
                kind: .choice(dur([("30s", "30 s"), ("60s", "60 s"), ("120s", "2 min"), ("300s", "5 min")]), segmented: false), def: "60s"),
        FlagDef(key: "io-retries", title: "Retries after a network failure", kind: .stepper(1...50, step: 1, unit: "", zero: nil), def: "10"),

        // Metadata
        FlagDef(key: "backup-meta", title: "Back up metadata to S3",
                note: "Each backup copies the whole file index and slows the drive while it runs. Daily is enough for one Mac.",
                kind: .choice(dur([("0", "Off"), ("1h", "Every hour"), ("6h", "Every 6 hours"), ("24h", "Every day")]), segmented: false),
                def: "1h"),
        FlagDef(key: "backup-skip-trash", title: "Leave trashed files out of backups", kind: .toggle, def: "false"),
        FlagDef(key: "attr-cache", title: "Attribute cache",
                kind: .choice(dur([("0s", "Off"), ("1s", "1 s"), ("5s", "5 s"), ("30s", "30 s"), ("60s", "60 s")]), segmented: true), def: "1s"),
        FlagDef(key: "entry-cache", title: "File entry cache",
                kind: .choice(dur([("0s", "Off"), ("1s", "1 s"), ("5s", "5 s"), ("30s", "30 s"), ("60s", "60 s")]), segmented: true), def: "1s"),
        FlagDef(key: "dir-entry-cache", title: "Folder entry cache",
                note: "Longer caches make browsing faster. Only one Mac uses this volume, so stale entries aren't a risk.",
                kind: .choice(dur([("0s", "Off"), ("1s", "1 s"), ("5s", "5 s"), ("30s", "30 s"), ("60s", "60 s")]), segmented: true), def: "1s"),
        FlagDef(key: "open-cache", title: "Reuse open files for",
                kind: .choice(dur([("0s", "Off"), ("1s", "1 s"), ("10s", "10 s"), ("60s", "60 s")]), segmented: true), def: "0s"),
        FlagDef(key: "atime-mode", title: "Access times",
                kind: .choice(dur([("noatime", "Never update"), ("relatime", "Relative"), ("strictatime", "Always")]), segmented: false),
                def: "noatime"),
        FlagDef(key: "no-bgjob", title: "Disable background jobs",
                note: "Turns off trash clean-up and backups on this Mac.", kind: .toggle, def: "false"),

        // Volume
        FlagDef(key: "subdir", title: "Mount a subfolder only", note: "Path inside the volume, for example /photos. Empty mounts everything.",
                kind: .text(placeholder: "whole volume"), def: ""),
        FlagDef(key: "read-only", title: "Read-only", kind: .toggle, def: "false"),

        // Advanced
        FlagDef(key: "enable-xattr", title: "Extended attributes",
                note: "Lets macOS store tags and Finder info on files.", kind: .toggle, def: "false"),
        FlagDef(key: "hide-internal", title: "Hide internal files", note: ".accesslog, .stats and similar.", kind: .toggle, def: "false"),
        FlagDef(key: "check-storage", title: "Test S3 before mounting", kind: .toggle, def: "false"),
        FlagDef(key: "no-usage-report", title: "Don't send usage reports to JuiceFS", kind: .toggle, def: "false"),
        FlagDef(key: "metrics", title: "Metrics address", note: "JuiceBar reads its status from here.",
                kind: .text(placeholder: "127.0.0.1:9567"), def: "127.0.0.1:9567"),
    ]

    static let byKey: [String: FlagDef] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
}

// MARK: - Mount settings (the launch agent)

struct MountSettings: Equatable {
    var binary = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/juicefs") ? "/opt/homebrew/bin/juicefs" : "/usr/local/bin/juicefs"
    var metaURL = ""
    var mountPoint = NSString(string: "~/JuiceFS").expandingTildeInPath
    var values: [String: String] = [:]   // flag name -> CLI value ("true" for switches)
    var fuse: [String] = []              // -o options
    var extra: [String] = []             // flags JuiceBar doesn't manage, kept verbatim
    var runAtLoad = true
    var keepAlive = true
    var exists = false                   // false until a launch agent has been written

    func get(_ key: String) -> String { values[key] ?? Flags.byKey[key]?.def ?? "" }
    func bool(_ key: String) -> Bool { get(key) == "true" }
    mutating func set(_ key: String, _ v: String) { values[key] = v }

    var cacheGB: Double { (Double(get("cache-size")) ?? 102400) / 1024 }

    static func readPlist() -> [String: Any]? { NSDictionary(contentsOfFile: agentPlist) as? [String: Any] }
    static func readArgs() -> [String]? { readPlist()?["ProgramArguments"] as? [String] }

    static func load() -> MountSettings {
        guard let d = readPlist(), let args = d["ProgramArguments"] as? [String], args.count >= 4 else { return MountSettings() }
        var s = parse(args)
        s.runAtLoad = d["RunAtLoad"] as? Bool ?? false
        s.keepAlive = d["KeepAlive"] as? Bool ?? false
        s.exists = true
        return s
    }

    static func parse(_ args: [String]) -> MountSettings {
        var s = MountSettings()
        s.binary = args[0]; s.metaURL = args[2]; s.mountPoint = args[3]
        var i = 4
        while i < args.count {
            var a = args[i]
            var inline: String?
            if a.hasPrefix("--"), let eq = a.firstIndex(of: "=") {
                inline = String(a[a.index(after: eq)...]); a = String(a[..<eq])
            }
            if a == "-o" {
                if i + 1 < args.count { s.fuse += args[i + 1].split(separator: ",").map(String.init) }
                i += 2; continue
            }
            let key = a.hasPrefix("--") ? String(a.dropFirst(2)) : a
            if let d = Flags.byKey[key] {
                if d.isToggle {
                    s.values[key] = inline ?? "true"; i += 1
                } else if let inline {
                    s.values[key] = inline; i += 1
                } else {
                    s.values[key] = i + 1 < args.count ? args[i + 1] : ""; i += 2
                }
            } else {
                s.extra.append(args[i]); i += 1
                if inline == nil, a.hasPrefix("-"), i < args.count, !args[i].hasPrefix("-") { s.extra.append(args[i]); i += 1 }
            }
        }
        return s
    }

    func arguments() -> [String] {
        var a = [binary, "mount", metaURL, mountPoint]
        for d in Flags.all {
            guard let v = values[d.key]?.trimmingCharacters(in: .whitespaces), !v.isEmpty, v != d.def else { continue }
            if d.isToggle {
                if v == "true" { a.append("--" + d.key) }
            } else {
                a += ["--" + d.key, v]
            }
        }
        let opts = fuse.filter { !$0.isEmpty }
        if !opts.isEmpty { a += ["-o", opts.joined(separator: ",")] }
        return a + extra
    }

    /// Writes the launch agent, creating it if needed. The first save keeps a .bak of the original.
    func save() throws {
        var d = Self.readPlist() ?? [
            "Label": agentLabel,
            "EnvironmentVariables": ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"],
            "StandardOutPath": metaDir + "/launchd.out.log",
            "StandardErrorPath": metaDir + "/launchd.err.log",
            "ThrottleInterval": 30,
        ]
        let bak = agentPlist + ".bak"
        if FileManager.default.fileExists(atPath: agentPlist), !FileManager.default.fileExists(atPath: bak) {
            try? FileManager.default.copyItem(atPath: agentPlist, toPath: bak)
        }
        d["ProgramArguments"] = arguments()
        d["RunAtLoad"] = runAtLoad
        d["KeepAlive"] = keepAlive
        try FileManager.default.createDirectory(atPath: metaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: (agentPlist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: agentPlist), options: .atomic)
    }

    // FUSE (-o) options
    func hasFuse(_ opt: String) -> Bool { fuse.contains(opt) }
    mutating func setFuse(_ opt: String, _ on: Bool) {
        fuse.removeAll { $0 == opt }
        if on { fuse.append(opt) }
    }
    var volname: String {
        get { fuse.first { $0.hasPrefix("volname=") }.map { String($0.dropFirst(8)) } ?? "" }
        set {
            fuse.removeAll { $0.hasPrefix("volname=") }
            let v = newValue.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { fuse.append("volname=" + v) }
        }
    }
    /// Path of the .icns Finder shows for the drive (macFUSE's volicon option). Empty uses the default.
    var volicon: String {
        get { fuse.first { $0.hasPrefix("volicon=") }.map { String($0.dropFirst(8)) } ?? "" }
        set {
            fuse.removeAll { $0.hasPrefix("volicon=") }
            if !newValue.isEmpty { fuse.append("volicon=" + newValue) }
        }
    }
}

/// The drive icon shipped inside JuiceBar.app.
var bundledVolumeIcon: String { Bundle.main.resourcePath.map { $0 + "/VolumeIcon.icns" } ?? "" }

@MainActor
final class SettingsModel: ObservableObject {
    @Published var s = MountSettings.load()
    @Published var error: String?
    private var original = MountSettings.load()
    var dirty: Bool { s != original }

    func reload() { s = MountSettings.load(); original = s; error = nil }

    /// Saves the launch agent and (re)starts the mount so the change takes effect.
    func apply(_ m: Monitor) {
        guard !s.metaURL.isEmpty else { error = "Enter the metadata URL first."; return }
        guard FileManager.default.isExecutableFile(atPath: s.binary) else { error = "No juicefs program at \(s.binary)."; return }
        let wasInstalled = original.exists
        do {
            try s.save()
            s.exists = true
            original = s
            error = nil
            m.reloadSettings()
            if wasInstalled { m.restart() } else { m.resume() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Open JuiceBar at login

@MainActor
final class LoginItemModel: ObservableObject {
    @Published var status = SMAppService.mainApp.status
    @Published var error: String?
    var enabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        status = SMAppService.mainApp.status
    }
}

// MARK: - Volume info (juicefs status)

@MainActor
final class VolumeInfoModel: ObservableObject {
    struct Row: Identifiable { let id: String; let value: String }
    @Published var rows: [Row] = []
    @Published var loading = false
    @Published var error: String?

    func load(binary: String, meta: String) {
        guard !meta.isEmpty, !loading else { return }
        loading = true
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = ["status", meta]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            var rows: [Row] = []
            var err: String?
            do {
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let st = obj["Setting"] as? [String: Any] {
                    func str(_ k: String) -> String? { (st[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
                    if let v = str("Name") { rows.append(Row(id: "Name", value: v)) }
                    if let v = str("Storage") { rows.append(Row(id: "Storage", value: v)) }
                    if let v = str("Bucket") { rows.append(Row(id: "Bucket", value: v)) }
                    if let v = st["BlockSize"] as? Int { rows.append(Row(id: "Block size", value: "\(v / 1024) MiB")) }
                    rows.append(Row(id: "Compression", value: str("Compression") ?? "none"))
                    if let v = st["TrashDays"] as? Int { rows.append(Row(id: "Trash", value: v == 0 ? "Off" : "\(v) days")) }
                    if let v = str("UUID") { rows.append(Row(id: "UUID", value: v)) }
                    if let sessions = obj["Sessions"] as? [Any] { rows.append(Row(id: "Connected Macs", value: "\(sessions.count)")) }
                } else {
                    err = "juicefs status returned no volume information."
                }
            } catch {
                err = error.localizedDescription
            }
            let result = rows, message = err
            await MainActor.run {
                self.rows = result; self.error = message; self.loading = false
            }
        }
    }
}

// MARK: - Folder picker

@MainActor
func chooseFolder(start: String) -> String? {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.canCreateDirectories = true
    p.allowsMultipleSelection = false
    p.directoryURL = URL(fileURLWithPath: NSString(string: start.isEmpty ? "~" : start).expandingTildeInPath)
    return p.runModal() == .OK ? p.url?.path : nil
}
