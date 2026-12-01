import SwiftUI
import AppKit
import Charts

final class WindowUI: ObservableObject {
    enum Page: String, CaseIterable, Identifiable {
        case overview = "Overview", uploads = "Uploads"
        case cache = "Cache", network = "Network"
        case general = "General", advanced = "Advanced", about = "About"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .overview: return "gauge.with.dots.needle.33percent"
            case .uploads: return "arrow.up.circle"
            case .cache: return "internaldrive"
            case .network: return "network"
            case .general: return "gearshape"
            case .advanced: return "wrench.and.screwdriver"
            case .about: return "info.circle"
            }
        }
        var keywords: String {
            switch self {
            case .overview: return "status stored uploaded downloaded throughput chart"
            case .uploads: return "files queued synced recent"
            case .cache: return "cache size disk free buffer prefetch read"
            case .network: return "parallel uploads limit bandwidth writeback background mbps"
            case .general: return "appearance light dark mode theme mount finder"
            case .advanced: return "restart pause logs launch agent flags metadata"
            case .about: return "version juicefs"
            }
        }
    }
    @Published var page: Page = .overview
    @Published var query = ""

    static let sections: [(String, [Page])] = [
        ("JuiceFS", [.overview, .uploads]),
        ("Storage", [.cache, .network]),
        ("System", [.general, .advanced, .about]),
    ]
}

// MARK: - Colours

enum Palette {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func c(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light)
        })
    }
    /// Window content area: #F6F6F6 in light mode.
    static let contentBackground = dynamic(light: 0xF6F6F6, dark: 0x232323)
    /// Sidebar labels: #494949 in light mode.
    static let sidebarText = dynamic(light: 0x494949, dark: 0xD4D4D4)
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))
    }
}

struct Banner: View {
    let text: String
    var tint: Color = .orange
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
            Text(text).font(.system(size: 13))
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.14)))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct Tile: View {
    let label: String
    let value: String
    var sub: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 18, weight: .medium)).monospacedDigit()
                .contentTransition(.numericText())
                .animation(Motion.quick, value: value)
            if let sub { Text(sub).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))
        .hoverLift()
    }
}

struct SettingRow<Content: View>: View {
    let title: String
    let value: String
    var note: String? = nil
    @ViewBuilder var control: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                Text(value).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit()
            }
            control
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

struct PageHeader: View {
    let title: String
    var sub: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 20, weight: .semibold))
            if let sub { Text(sub).font(.system(size: 13)).foregroundStyle(.secondary) }
        }
    }
}

struct StatusBanner: View {
    @ObservedObject var m: Monitor
    var body: some View {
        switch m.state {
        case .notMounted:
            Banner(text: "JuiceFS isn't mounted. Files in ~/JuiceFS aren't available until it's resumed.")
        case .error:
            Banner(text: "JuiceFS is retrying uploads. Pending blocks are kept on this Mac.")
        default:
            EmptyView()
        }
    }
}

struct ApplyBar: View {
    @ObservedObject var sm: SettingsModel
    @ObservedObject var m: Monitor
    var body: some View {
        if sm.dirty || sm.error != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let e = sm.error { Text(e).font(.system(size: 12)).foregroundStyle(.red).transition(.opacity) }
                HStack {
                    Text("Applying restarts the mount after flushing pending uploads. Close files in ~/JuiceFS first.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { sm.reload() }
                    Button("Apply & Restart Mount") { sm.apply(m) }
                        .buttonStyle(.borderedProminent).disabled(m.busy)
                }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Pages

struct OverviewPage: View {
    @ObservedObject var m: Monitor
    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    private func uptime(_ s: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: s) ?? "–"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StatusBanner(m: m)
            HStack(spacing: 12) {
                Milkshake(state: m.state, size: 30).help("Shake it")
                PageHeader(title: "myspace", sub: m.subtitle)
                Spacer()
                Button("Open in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: mountPath)) }
            }
            if (m.state == .uploading || m.state == .error) && m.batchTotal > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    VolumeBar(value: m.progress)
                    Text("\(bytes(m.batchDone)) of \(bytes(m.batchTotal)) uploaded · \(m.percent)%")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(Motion.quick, value: m.percent)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            LazyVGrid(columns: cols, spacing: 10) {
                Tile(label: "Stored", value: bytes(m.snap.usedSpace), sub: "in this volume")
                Tile(label: "Uploaded", value: bytes(m.snap.putBytes), sub: "since mount · \(uptime(m.snap.uptime))")
                Tile(label: "Downloaded", value: bytes(m.snap.getBytes), sub: "since mount")
                Tile(label: "Cache", value: gib(m.snap.cacheBytes), sub: "of \(gib(m.cacheLimit))")
                Tile(label: "Upload speed", value: "\(bytes(m.upRate))/s", sub: m.writeback ? "writeback on" : "direct")
                Tile(label: "Errors", value: "\(Int(m.snap.errors))", sub: "request errors")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Throughput").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Card {
                    ThroughputChart(history: m.history).padding(14)
                }
            }
        }
        .animation(Motion.smooth, value: m.state)
    }
}

struct ThroughputChart: View {
    let history: [RatePoint]
    var body: some View {
        Chart {
            ForEach(history) { p in
                LineMark(x: .value("Time", p.t), y: .value("MB/s", p.up / 1_048_576),
                         series: .value("Direction", "Upload"))
                    .foregroundStyle(by: .value("Direction", "Upload"))
                LineMark(x: .value("Time", p.t), y: .value("MB/s", p.down / 1_048_576),
                         series: .value("Direction", "Download"))
                    .foregroundStyle(by: .value("Direction", "Download"))
            }
        }
        .chartYAxisLabel("MB/s")
        .frame(height: 140)
    }
}

struct UploadRow: View {
    let file: FileEntry
    let state: String
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Text("\(bytes(Double(file.size))) · \(file.folder)")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text(state).font(.system(size: 13)).foregroundStyle(.secondary)
                    .contentTransition(.interpolate)
                    .animation(Motion.smooth, value: state)
                Text(ago(file.modified)).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .hoverHighlight(radius: 0)
    }
}

final class TextBox: ObservableObject { @Published var text = "" }

struct UploadsPage: View {
    @ObservedObject var m: Monitor
    @StateObject private var filterBox = TextBox()

    private var shown: [FileEntry] {
        let q = filterBox.text.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? m.files : m.files.filter { $0.name.lowercased().contains(q) || $0.folder.lowercased().contains(q) }
    }

    private var summary: String {
        let n = m.files.count
        switch m.state {
        case .uploading, .error:
            var s = "In Progress · \(n) recent files"
            if m.batchTotal > 0 { s += " · \(bytes(m.remaining)) remaining" }
            if m.upRate > 1024 { s += " · \(bytes(m.upRate))/s" }
            if m.state == .error { s += " · Retrying" }
            return s
        case .notMounted: return "Not mounted"
        default: return "Up to date · \(n) recent files"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusBanner(m: m)
            HStack {
                Text(summary).font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                TextField("Filter", text: $filterBox.text).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            if (m.state == .uploading || m.state == .error) && m.batchTotal > 0 {
                VolumeBar(value: m.progress, active: m.state == .uploading).transition(.opacity)
            }
            Card {
                if shown.isEmpty {
                    Text(m.files.isEmpty ? "No files written since JuiceBar started. New and changed files in ~/JuiceFS show up here." : "No matches.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    ForEach(Array(shown.prefix(300).enumerated()), id: \.element.id) { i, f in
                        VStack(spacing: 0) {
                            if i > 0 { Divider().padding(.leading, 16) }
                            UploadRow(file: f, state: m.fileState(f))
                        }
                        .transition(Motion.rowTransition)
                    }
                }
            }
            .animation(Motion.smooth, value: shown.prefix(300).map(\.id))
        }
        .animation(Motion.smooth, value: m.state)
    }
}

struct CachePage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    private func ib(_ v: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Cache", sub: "Recently read blocks are kept on this Mac so reopening is instant.")
            HStack(spacing: 10) {
                Tile(label: "In use", value: gib(m.snap.cacheBytes), sub: "of \(gib(m.cacheLimit))")
                Tile(label: "Disk free", value: String(format: "%.0f GB", diskFreeGB()), sub: "on this Mac")
            }
            Card {
                SettingRow(title: "Cache size", value: "\(sm.s.cacheGB) GB",
                           note: "The cache also stops growing when free disk space drops below the reserve.") {
                    Slider(value: ib($sm.s.cacheGB), in: 1...100, step: 1)
                }
                Divider().padding(.leading, 16)
                SettingRow(title: "Keep disk free", value: "\(Int(sm.s.freeRatio * 100))%") {
                    Picker("", selection: $sm.s.freeRatio) {
                        ForEach([0.05, 0.1, 0.15, 0.2, 0.3], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Divider().padding(.leading, 16)
                SettingRow(title: "Read/write buffer", value: "\(sm.s.bufferMiB) MiB") {
                    Picker("", selection: $sm.s.bufferMiB) {
                        ForEach([128, 300, 512, 1024, 2048], id: \.self) { Text("\($0)").tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Divider().padding(.leading, 16)
                SettingRow(title: "Prefetch blocks", value: "\(sm.s.prefetch)",
                           note: "Blocks read ahead in parallel. Higher is faster for big sequential reads.") {
                    Stepper("", value: $sm.s.prefetch, in: 0...8).labelsHidden()
                }
            }
            ApplyBar(sm: sm, m: m)
        }
        .animation(Motion.smooth, value: sm.dirty)
        .animation(Motion.smooth, value: sm.error)
    }
}

struct NetworkPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    private func limit(_ v: Int) -> String { v == 0 ? "Unlimited" : "\(v) Mbps" }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Network", sub: "How JuiceFS talks to S3.")
            Card {
                SettingRow(title: "Parallel uploads", value: "\(sm.s.maxUploads)") {
                    Stepper("", value: $sm.s.maxUploads, in: 1...100).labelsHidden()
                }
                Divider().padding(.leading, 16)
                SettingRow(title: "Upload limit", value: limit(sm.s.uploadLimit)) {
                    Stepper("", value: $sm.s.uploadLimit, in: 0...1000, step: 10).labelsHidden()
                }
                Divider().padding(.leading, 16)
                SettingRow(title: "Download limit", value: limit(sm.s.downloadLimit)) {
                    Stepper("", value: $sm.s.downloadLimit, in: 0...1000, step: 10).labelsHidden()
                }
                Divider().padding(.leading, 16)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Background uploads (writeback)", isOn: $sm.s.writeback).font(.system(size: 13))
                    Text("Writes finish instantly and upload later. Faster, but S3 can lag behind your disk, and the local cache must stay intact until it catches up.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            ApplyBar(sm: sm, m: m)
        }
        .animation(Motion.smooth, value: sm.dirty)
        .animation(Motion.smooth, value: sm.error)
    }
}

struct GeneralPage: View {
    @ObservedObject var m: Monitor
    @ObservedObject var ap = AppearanceModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "General")
            Card {
                SettingRow(title: "Appearance", value: ap.mode.rawValue) {
                    Picker("", selection: $ap.mode) {
                        ForEach(AppearanceModel.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Divider().padding(.leading, 16)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mount location").font(.system(size: 13))
                        Text("~/JuiceFS").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: mountPath)) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 16)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mount at login").font(.system(size: 13))
                        Text("Handled by the launch agent \(agentLabel)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(FileManager.default.fileExists(atPath: agentPlist) ? "On" : "Off").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
    }
}

struct AdvancedPage: View {
    @ObservedObject var m: Monitor
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Advanced")
            Card {
                HStack {
                    Text("Mount").font(.system(size: 13))
                    Spacer()
                    if m.busy { ProgressView().controlSize(.small) }
                    if m.snap.reachable {
                        Button("Pause") { m.pause() }
                        Button("Restart") { m.restart() }
                    } else {
                        Button("Resume") { m.resume() }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 16)
                HStack {
                    Text("Logs and metadata").font(.system(size: 13))
                    Spacer()
                    Button("Open ~/.juicefs") { NSWorkspace.shared.open(URL(fileURLWithPath: metaDir)) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider().padding(.leading, 16)
                HStack {
                    Text("Launch agent").font(.system(size: 13))
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agentPlist)]) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Mount command").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Card {
                    Text((MountSettings.readArgs() ?? ["(launch agent not found)"]).joined(separator: " "))
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

struct AboutPage: View {
    @ObservedObject var m: Monitor
    var body: some View {
        VStack(spacing: 10) {
            Milkshake(state: .idle, size: 64, tint: .secondary).help("Go on, shake it")
            Text("JuiceBar").font(.system(size: 22, weight: .semibold))
            Text("Version \(appVersion)").foregroundStyle(.secondary)
            Text("A tiny companion for JuiceFS").foregroundStyle(.secondary)
            if !m.snap.version.isEmpty {
                Text("JuiceFS \(m.snap.version)").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 60)
    }
}

// MARK: - Window

struct SidebarAccount: View {
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.12)).frame(width: 40, height: 40)
                Milkshake(state: .idle, size: 22, tint: .secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("myspace").font(.system(size: 13, weight: .medium))
                Text("Amazon S3 · eu-north-1").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

struct PageContent: View {
    let page: WindowUI.Page
    @ObservedObject var m: Monitor
    @ObservedObject var sm: SettingsModel
    var body: some View {
        switch page {
        case .overview: OverviewPage(m: m)
        case .uploads: UploadsPage(m: m)
        case .cache: CachePage(m: m, sm: sm)
        case .network: NetworkPage(m: m, sm: sm)
        case .general: GeneralPage(m: m)
        case .advanced: AdvancedPage(m: m)
        case .about: AboutPage(m: m)
        }
    }
}

struct MainWindow: View {
    @ObservedObject var m: Monitor
    @ObservedObject var winUI: WindowUI
    @ObservedObject var sm: SettingsModel

    private func matches(_ p: WindowUI.Page) -> Bool {
        let q = winUI.query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || p.rawValue.lowercased().contains(q) || p.keywords.contains(q)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(winUI.page) }, set: { if let p = $0 { winUI.page = p } })) {
                SidebarAccount().selectionDisabled()
                ForEach(WindowUI.sections, id: \.0) { section in
                    let pages = section.1.filter(matches)
                    if !pages.isEmpty {
                        Section(section.0) {
                            ForEach(pages) { p in
                                HStack(spacing: 12) {
                                    Image(systemName: p.icon)
                                        .font(.system(size: 15, weight: .light))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20)
                                    Text(p.rawValue).font(.system(size: 13)).foregroundStyle(Palette.sidebarText)
                                }
                                .padding(.vertical, 5)
                                .tag(p)
                            }
                        }
                    }
                }
            }
            .searchable(text: $winUI.query, placement: .sidebar, prompt: "Search settings…")
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            ScrollView {
                ZStack(alignment: .topLeading) {
                    PageContent(page: winUI.page, m: m, sm: sm)
                        .padding(.vertical, 40).padding(.leading, 80).padding(.trailing, 48)
                        .frame(maxWidth: 840, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(winUI.page)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)),
                                                removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
                .animation(Motion.smooth ?? .easeOut(duration: 0.15), value: winUI.page)
            }
            .background(Palette.contentBackground)
            .toolbarBackground(Palette.contentBackground, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
        }
        .onAppear { sm.reload(); AppearanceModel.shared.apply() }
    }
}
