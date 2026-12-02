import SwiftUI
import AppKit

// MARK: - Building blocks

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.app(size: 12, weight: .medium)).foregroundStyle(.secondary)
            .padding(.leading, 2)
    }
}

/// Title and optional note on the left, control on the right.
struct InlineRow<Control: View>: View {
    let title: String
    var note: String? = nil
    var info: String? = nil
    @ViewBuilder var control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title).font(.app(size: 13))
                    if let info { InfoButton(text: info) }
                }
                if let note { Text(note).font(.app(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }
}

/// One editable `juicefs mount` flag, drawn from its definition.
struct FlagRow: View {
    let d: FlagDef
    @ObservedObject var sm: SettingsModel

    private var text: Binding<String> {
        Binding(get: { sm.s.get(d.key) }, set: { sm.s.set(d.key, $0) })
    }
    private var int: Binding<Int> {
        Binding(get: { Int(sm.s.get(d.key)) ?? Int(d.def) ?? 0 }, set: { sm.s.set(d.key, String($0)) })
    }

    var body: some View {
        switch d.kind {
        case .toggle:
            InlineRow(title: d.title, note: d.note, info: Explain.text[d.key]) {
                Toggle("", isOn: Binding(get: { sm.s.bool(d.key) }, set: { sm.s.set(d.key, $0 ? "true" : "false") }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        case let .stepper(range, step, unit, zero):
            let v = int.wrappedValue
            InlineRow(title: d.title, note: d.note, info: Explain.text[d.key]) {
                HStack(spacing: 8) {
                    Text(v == 0 && zero != nil ? zero! : unit.isEmpty ? "\(v)" : "\(v) \(unit)")
                        .font(.app(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText()).animation(Motion.quick, value: v)
                    Stepper("", value: int, in: range, step: step).labelsHidden()
                }
            }
        case let .choice(options, segmented):
            if segmented {
                SettingRow(title: d.title, value: options.first { $0.value == text.wrappedValue }?.label ?? text.wrappedValue, note: d.note, info: Explain.text[d.key]) {
                    Picker("", selection: text) {
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                        if !options.contains(where: { $0.value == text.wrappedValue }) { Text(text.wrappedValue).tag(text.wrappedValue) }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                }
            } else {
                InlineRow(title: d.title, note: d.note, info: Explain.text[d.key]) {
                    Picker("", selection: text) {
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                        if !options.contains(where: { $0.value == text.wrappedValue }) { Text(text.wrappedValue).tag(text.wrappedValue) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        case let .text(placeholder):
            InlineRow(title: d.title, note: d.note, info: Explain.text[d.key]) {
                TextField(placeholder, text: text).textFieldStyle(.roundedBorder).frame(width: 200)
            }
        case .folder:
            InlineRow(title: d.title, note: d.note, info: Explain.text[d.key]) {
                HStack(spacing: 8) {
                    Text(text.wrappedValue.isEmpty ? "Default" : (text.wrappedValue as NSString).abbreviatingWithTildeInPath)
                        .font(.app(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: 220, alignment: .trailing)
                    Button("Choose…") { if let p = chooseFolder(start: text.wrappedValue) { text.wrappedValue = p } }
                    if !text.wrappedValue.isEmpty {
                        Button { text.wrappedValue = "" } label: { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(IconButtonStyle()).help("Back to default")
                    }
                }
            }
        case let .gb(range):
            let gb = Binding<Double>(get: { sm.s.cacheGB.rounded() }, set: { sm.s.set(d.key, String(Int($0) * 1024)) })
            SettingRow(title: d.title, value: "\(Int(gb.wrappedValue)) GB", note: d.note, info: Explain.text[d.key]) {
                Slider(value: gb, in: range, step: 1)
            }
        }
    }
}

/// A card of flag rows, by key.
struct FlagCard: View {
    let keys: [String]
    @ObservedObject var sm: SettingsModel
    var body: some View {
        Card {
            ForEach(Array(keys.enumerated()), id: \.offset) { i, k in
                if i > 0 { Divider().padding(.leading, 16) }
                if let d = Flags.byKey[k] { FlagRow(d: d, sm: sm) }
            }
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: title)
            content
        }
    }
}

/// Sticky bar at the bottom of the window while there are unapplied changes.
struct ApplyBar: View {
    @ObservedObject var sm: SettingsModel
    @ObservedObject var m: Monitor
    var body: some View {
        if sm.dirty || sm.error != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let e = sm.error {
                    Text(e).font(.app(size: 12)).foregroundStyle(.red).transition(.opacity)
                }
                HStack(spacing: 10) {
                    Text(sm.s.exists
                         ? "Applying restarts the mount after flushing pending uploads. Close files in the mount first."
                         : "Creates the launch agent and mounts the volume.")
                        .font(.app(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Revert") { sm.reload() }.disabled(!sm.dirty)
                    Button(sm.s.exists ? "Apply & Restart Mount" : "Create & Mount") { sm.apply(m) }
                        .buttonStyle(.borderedProminent).disabled(m.busy || !sm.dirty)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Pages

struct CachePage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Cache", sub: "Recently read blocks are kept on this Mac so reopening is instant.")
            HStack(spacing: 10) {
                Tile(label: "In use", value: gib(m.snap.cacheBytes), sub: "of \(gib(m.cacheLimit))")
                Tile(label: "Disk free", value: String(format: "%.0f GB", diskFreeGB()), sub: "on this Mac")
            }
            SettingsGroup(title: "Size") { FlagCard(keys: ["cache-size", "free-space-ratio", "cache-dir"], sm: sm) }
            SettingsGroup(title: "Reading") { FlagCard(keys: ["prefetch", "buffer-size", "cache-partial-only", "cache-large-write"], sm: sm) }
            SettingsGroup(title: "Housekeeping") { FlagCard(keys: ["cache-eviction", "cache-expire", "verify-cache-checksum"], sm: sm) }
        }
    }
}

struct NetworkPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Network", sub: "How JuiceFS talks to S3.")
            SettingsGroup(title: "Uploads") { FlagCard(keys: ["writeback", "max-uploads", "upload-limit", "upload-delay", "upload-hours"], sm: sm) }
            SettingsGroup(title: "Downloads") { FlagCard(keys: ["max-downloads", "download-limit"], sm: sm) }
            SettingsGroup(title: "Reliability") { FlagCard(keys: ["put-timeout", "get-timeout", "io-retries"], sm: sm) }
        }
    }
}

struct MetadataPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Metadata", sub: "The file index: names, folders and where each file's blocks live.")
            SettingsGroup(title: "Backups") { FlagCard(keys: ["backup-meta", "backup-skip-trash"], sm: sm) }
            SettingsGroup(title: "Caching") { FlagCard(keys: ["attr-cache", "entry-cache", "dir-entry-cache", "open-cache"], sm: sm) }
            SettingsGroup(title: "Behaviour") { FlagCard(keys: ["atime-mode", "no-bgjob"], sm: sm) }
        }
    }
}

struct VolumePage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    @StateObject private var info = VolumeInfoModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Volume", sub: "Which JuiceFS volume is mounted, and where.")
            SettingsGroup(title: "Connection") {
                Card {
                    InlineRow(title: "Metadata URL", note: "Where the file index lives, for example sqlite3:///path/to/db or redis://host/1.", info: Explain.text["meta-url"]) {
                        TextField("sqlite3:///…", text: $sm.s.metaURL).textFieldStyle(.roundedBorder).frame(width: 300)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Mount point", info: Explain.text["mount-point"]) {
                        HStack(spacing: 8) {
                            Text((sm.s.mountPoint as NSString).abbreviatingWithTildeInPath)
                                .font(.app(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            Button("Choose…") { if let p = chooseFolder(start: sm.s.mountPoint) { sm.s.mountPoint = p } }
                        }
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "juicefs program", info: Explain.text["binary"]) {
                        HStack(spacing: 8) {
                            TextField("/opt/homebrew/bin/juicefs", text: $sm.s.binary).textFieldStyle(.roundedBorder).frame(width: 240)
                            Image(systemName: FileManager.default.isExecutableFile(atPath: sm.s.binary) ? "checkmark.circle" : "xmark.circle")
                                .foregroundStyle(.secondary)
                                .help(FileManager.default.isExecutableFile(atPath: sm.s.binary) ? "Found" : "Not found")
                        }
                    }
                }
            }
            SettingsGroup(title: "Access") { FlagCard(keys: ["subdir", "read-only"], sm: sm) }
            SettingsGroup(title: "Bucket") {
                Card {
                    InlineRow(title: "Open bucket in AWS", note: "Opens the S3 console in your browser at this volume's folder. You sign in to AWS there.",
                              info: Explain.text["s3-console"]) {
                        Button("Open in Browser") { S3Console.open(meta: sm.s.metaURL) }
                            .disabled(S3Console.url(meta: sm.s.metaURL) == nil)
                    }
                }
            }
            SettingsGroup(title: "Volume details") {
                Card {
                    if info.loading && info.rows.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Reading volume…").foregroundStyle(.secondary) }
                            .font(.app(size: 13)).padding(16)
                    } else if let e = info.error, info.rows.isEmpty {
                        Text(e).font(.app(size: 12)).foregroundStyle(.secondary).padding(16)
                    } else {
                        ForEach(Array(info.rows.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { Divider().padding(.leading, 16) }
                            HStack {
                                Text(r.id).font(.app(size: 13))
                                Spacer()
                                Text(r.value).font(.app(size: 12)).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                    }
                }
            }
        }
        .onAppear { info.load(binary: sm.s.binary, meta: sm.s.metaURL) }
    }
}

struct GeneralPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    @ObservedObject var ap = AppearanceModel.shared
    @StateObject private var login = LoginItemModel()
    @AppStorage("speedWindow") private var speedWindow = -1.0

    private var mountStatus: String {
        if !sm.s.exists { return "Not set up" }
        return m.snap.reachable ? "Mounted at \((mountPath as NSString).abbreviatingWithTildeInPath)" : "Not mounted"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "General")

            if !sm.s.exists {
                Banner(text: "No JuiceFS mount is set up yet. Enter the metadata URL on the Volume page, then choose Create & Mount.", tint: .blue)
            }

            SettingsGroup(title: "Mount") {
                Card {
                    InlineRow(title: "Status", note: mountStatus) {
                        HStack(spacing: 8) {
                            if m.busy { ProgressView().controlSize(.small) }
                            if m.snap.reachable {
                                Button("Open in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: mountPath)) }
                                Button("Unmount") { m.pause() }
                                Button("Restart") { m.restart() }
                            } else {
                                Button("Mount") { m.resume() }.buttonStyle(.borderedProminent).disabled(!sm.s.exists || m.busy)
                            }
                        }
                    }
                }
            }

            SettingsGroup(title: "Startup") {
                Card {
                    InlineRow(title: "Open JuiceBar at login",
                              note: login.needsApproval ? "Allow JuiceBar in System Settings › General › Login Items." : login.error, info: Explain.text["login-item"]) {
                        Toggle("", isOn: Binding(get: { login.enabled || login.needsApproval }, set: { login.set($0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Mount at login", note: "Mounts the volume when you log in, even if JuiceBar isn't running.", info: Explain.text["run-at-load"]) {
                        Toggle("", isOn: $sm.s.runAtLoad).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Restart the mount if it stops", note: "Uses launchd's KeepAlive. Unmount from JuiceBar still works.", info: Explain.text["keep-alive"]) {
                        Toggle("", isOn: $sm.s.keepAlive).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }

            SettingsGroup(title: "Appearance") {
                Card {
                    SettingRow(title: "Theme", value: ap.mode.rawValue, info: Explain.text["theme"]) {
                        Picker("", selection: $ap.mode) {
                            ForEach(AppearanceModel.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Speed averaging",
                              note: speedWindow < 0 ? "Auto: averaging over \(Int(m.speedWindow)) s, matched to the upload delay." : "Upload and download speeds are averaged so pauses between upload bursts don't show as 0.",
                              info: Explain.text["speed-window"]) {
                        Picker("", selection: $speedWindow) {
                            Text("Auto").tag(-1.0); Text("Off").tag(0.0); Text("5 s").tag(5.0); Text("10 s").tag(10.0); Text("30 s").tag(30.0); Text("60 s").tag(60.0)
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
        }
    }
}

struct AdvancedPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Advanced")
            SettingsGroup(title: "Finder") {
                Card {
                    InlineRow(title: "Show upload badges in Finder", info: Explain.text["finder-badges"]) {
                        Toggle("Show upload badges in Finder", isOn: $m.finderBadges)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Don't create ._ files", note: "macOS writes these AppleDouble sidecars on drives that lack extended attributes.", info: Explain.text["noappledouble"]) {
                        Toggle("", isOn: Binding(get: { sm.s.hasFuse("noappledouble") }, set: { sm.s.setFuse("noappledouble", $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Show as a local drive", note: "Finder lists it under Locations and indexes it like an internal disk.", info: Explain.text["local"]) {
                        Toggle("", isOn: Binding(get: { sm.s.hasFuse("local") }, set: { sm.s.setFuse("local", $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Name in Finder", note: "Empty uses the volume name.", info: Explain.text["volname"]) {
                        TextField("JuiceFS", text: $sm.s.volname).textFieldStyle(.roundedBorder).frame(width: 200)
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Milkshake drive icon", note: "A folder with the milkshake, in your accent colour, instead of the plain macFUSE icon.", info: Explain.text["volicon"]) {
                        HStack(spacing: 10) {
                            Image(nsImage: NSImage(size: NSSize(width: 28, height: 28), flipped: false) { r in
                                drawVolumeIcon(px: r.width); return true
                            })
                            Toggle("", isOn: Binding(get: { DriveIcon.shared.enabled && sm.s.volicon.isEmpty },
                                                     set: { on in
                                                         DriveIcon.shared.enabled = on
                                                         if !sm.s.volicon.isEmpty { sm.s.volicon = "" }
                                                     }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
            }
            SettingsGroup(title: "File system") { FlagCard(keys: ["enable-xattr", "hide-internal", "check-storage"], sm: sm) }
            SettingsGroup(title: "Monitoring") { FlagCard(keys: ["metrics", "no-usage-report"], sm: sm) }
            SettingsGroup(title: "Other flags") {
                Card {
                    InlineRow(title: "Extra command-line flags", note: "Passed to juicefs mount as typed, separated by spaces.", info: Explain.text["extra"]) {
                        TextField("--flag value", text: Binding(get: { sm.s.extra.joined(separator: " ") },
                                                                set: { sm.s.extra = $0.split(separator: " ").map(String.init) }))
                            .textFieldStyle(.roundedBorder).frame(width: 260)
                    }
                }
            }
            SettingsGroup(title: "Files") {
                Card {
                    InlineRow(title: "Logs and metadata", info: Explain.text["logs"]) {
                        Button("Open ~/.juicefs") { NSWorkspace.shared.open(URL(fileURLWithPath: metaDir)) }
                    }
                    Divider().padding(.leading, 16)
                    InlineRow(title: "Launch agent", info: Explain.text["agent"]) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agentPlist)]) }
                            .disabled(!sm.s.exists)
                    }
                }
            }
            SettingsGroup(title: sm.dirty ? "Mount command after applying" : "Mount command") {
                Card {
                    Text(sm.s.arguments().joined(separator: " "))
                        .font(.app(size: 11, design: .monospaced)).textSelection(.enabled)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(sm.s.arguments().joined(separator: " "), forType: .string)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
        }
    }
}
