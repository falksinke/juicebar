import SwiftUI
import SQLite3

/// Trash retention is a volume setting (juicefs config --trash-days), not a mount flag: it applies at once.
@MainActor
final class TrashModel: ObservableObject {
    @Published private(set) var days: Int?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    func load(meta: String) {
        guard meta.hasPrefix("sqlite3://") else { days = nil; return }
        let db = String(meta.dropFirst("sqlite3://".count).split(separator: "?").first ?? "")
        var h: OpaquePointer?, st: OpaquePointer?
        guard sqlite3_open_v2(db, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        defer { sqlite3_close(h) }
        guard sqlite3_prepare_v2(h, "SELECT value FROM jfs_setting WHERE name='format'", -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        if sqlite3_step(st) == SQLITE_ROW, let raw = sqlite3_column_blob(st, 0) {
            let data = Data(bytes: raw, count: Int(sqlite3_column_bytes(st, 0)))
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { days = obj["TrashDays"] as? Int ?? 1 }
        }
    }

    func set(_ n: Int, binary: String, meta: String) {
        busy = true; error = nil
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = ["config", meta, "--trash-days", String(n), "--yes"]
            let err = Pipe(); p.standardError = err; p.standardOutput = Pipe()
            var status: Int32 = -1
            if (try? p.run()) != nil { p.waitUntilExit(); status = p.terminationStatus }
            let ok = status == 0
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            await MainActor.run {
                self.busy = false
                if !ok { self.error = msg.split(separator: "\n").last.map(String.init) ?? "juicefs config failed" }
                self.load(meta: meta)
            }
        }
    }
}

/// Settings for code repos and agents on the drive, gathered in one place.
struct DeveloperPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    var sample = false
    @StateObject private var gitFast = GitSpeedup()
    @StateObject private var trash = TrashModel()
    @StateObject private var agents = AgentInstructions()
    @StateObject private var copied = HoverBox()

    /// The development preset: values that suit many small, short-lived files on a single-user volume.
    static let preset: [(key: String, value: String)] = [
        ("upload-delay", "30s"), ("attr-cache", "30s"), ("entry-cache", "30s"), ("dir-entry-cache", "30s"),
    ]
    private var presetApplied: Bool {
        Self.preset.allSatisfy { sm.s.get($0.key) == $0.value } && gitFast.enabled && (trash.days ?? 1) <= 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Developer", sub: "Settings for code repos and agents working on this drive.")

            Card {
                InlineRow(title: "Recommended for development",
                          note: presetApplied ? "All recommended settings are on."
                              : "Fast git, a 30 s upload delay, 30 s name caches and 1 day of trash. Mount settings take effect after Apply & Restart Mount.",
                          info: Explain.text["dev-preset"]) {
                    Button(presetApplied ? "Applied" : "Use Recommended") {
                        for p in Self.preset { sm.s.set(p.key, p.value) }
                        if !gitFast.enabled { gitFast.set(true) }
                        if (trash.days ?? 1) > 1 { trash.set(1, binary: sm.s.binary, meta: sm.s.metaURL) }
                    }
                    .disabled(presetApplied)
                }
            }

            SettingsGroup(title: "Git") {
                GitMaintenanceSection()
                Card {
                    InlineRow(title: "Fast git on this drive",
                              note: gitFast.error ?? "git asks macOS what changed instead of checking every file. git status: 16.5 s → 1.2 s.",
                              info: Explain.text["git-fsmonitor"]) {
                        Toggle("", isOn: Binding(get: { gitFast.enabled }, set: { gitFast.set($0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }

            SettingsGroup(title: "Instructions for coding agents") {
                Card {
                    ForEach(Array(AgentInstructions.Tool.allCases.enumerated()), id: \.element) { i, t in
                        if i > 0 { Divider().padding(.leading, 16) }
                        InlineRow(title: t.rawValue,
                                  note: agents.installed(t) || agents.enabled.contains(t) ? t.how : "Not installed on this Mac.",
                                  info: i == 0 ? Explain.text["agent-instructions"] : nil) {
                            Toggle("", isOn: Binding(get: { agents.enabled.contains(t) }, set: { agents.set(t, $0) }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .disabled(!agents.installed(t) && !agents.enabled.contains(t))
                        }
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Cursor", note: "Cursor has no global instructions file. Paste the passage into Cursor Settings › Rules › User Rules.") {
                        Button(copied.on ? "Copied" : "Copy for Cursor") {
                            agents.copyForCursor()
                            copied.on = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied.on = false }
                        }
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "The passage", note: agents.error ?? "One shared text in ~/.config/juicebar/AGENTS-juicefs.md, updated with JuiceBar.") {
                        Button("Show") {
                            agents.sync()
                            if !FileManager.default.fileExists(atPath: AgentInstructions.passagePath) {
                                try? FileManager.default.createDirectory(atPath: (AgentInstructions.passagePath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                                try? (AgentInstructions.begin + "\n" + AgentInstructions.passage + "\n" + AgentInstructions.end + "\n")
                                    .write(toFile: AgentInstructions.passagePath, atomically: true, encoding: .utf8)
                            }
                            NSWorkspace.shared.open(URL(fileURLWithPath: AgentInstructions.passagePath))
                        }
                    }
                }
            }

            JuiceIgnoreSection(sample: sample)

            LocalFoldersSection(sample: sample)

            OfflineSection(sample: sample)

            SettingsGroup(title: "Uploads") { FlagCard(keys: ["upload-delay"], sm: sm) }

            SettingsGroup(title: "Name caches") { FlagCard(keys: ["attr-cache", "entry-cache", "dir-entry-cache"], sm: sm) }

            SettingsGroup(title: "Trash") {
                Card {
                    InlineRow(title: "Keep deleted files for", note: trash.error, info: Explain.text["trash-days"]) {
                        HStack(spacing: 8) {
                            if trash.busy { ProgressView().controlSize(.small) }
                            Picker("", selection: Binding(get: { trash.days ?? 1 },
                                                          set: { trash.set($0, binary: sm.s.binary, meta: sm.s.metaURL) })) {
                                Text("Off").tag(0); Text("1 day").tag(1); Text("3 days").tag(3); Text("7 days").tag(7)
                                if let d = trash.days, ![0, 1, 3, 7].contains(d) { Text("\(d) days").tag(d) }
                            }
                            .labelsHidden().fixedSize().disabled(trash.busy || trash.days == nil)
                        }
                    }
                }
            }
        }
        .onAppear { trash.load(meta: sm.s.metaURL); gitFast.reload(); agents.refresh() }
    }
}

extension View {
    /// NSSwitch needs a WindowServer connection even when drawn into an ImageRenderer.
    /// Use a SwiftUI switch in headless previews; interactive settings use AppKit's switch.
    @ViewBuilder func developerSwitchStyle() -> some View {
        if CommandLine.arguments.contains("--render-ui") {
            toggleStyle(PreviewSwitch())
        } else {
            toggleStyle(.switch)
        }
    }
}

private struct PreviewSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Capsule().fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.35))
            .frame(width: 26, height: 15)
            .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                Circle().fill(.white).padding(2)
            }
    }
}
