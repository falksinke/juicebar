import SwiftUI
import AppKit

struct FileRow: View {
    let name: String
    let state: String
    var body: some View {
        HStack(spacing: 5.5) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 10.5)
            if state == "Synced" {
                SyncedCheck()
            }
            Text(state).foregroundStyle(state == "Synced" ? .secondary : .primary)
                .contentTransition(.interpolate)
        }
        .font(.app(size: 10.5))
        .animation(Motion.smooth, value: state)
    }
}

/// The checkmark pops in with a bouncy spring and a short green flash whenever it appears:
/// when a row turns Synced, and when a freshly synced row slides in. Busy uploads look busy.
struct SyncedCheck: View {
    final class Box: ObservableObject { @Published var popped = false; @Published var flash = false }
    @StateObject private var b = Box()
    var body: some View {
        Image(systemName: "checkmark").font(.app(size: 8, weight: .bold))
            .foregroundStyle(b.flash ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tertiary))
            .scaleEffect(b.popped ? 1 : 0.1)
            .background(Circle().fill(Color.green.opacity(b.flash ? 0.22 : 0)).frame(width: 14.5, height: 14.5)
                .scaleEffect(b.flash ? 1 : 0.4))
            .onAppear {
                guard !Motion.reduce else { b.popped = true; return }
                b.flash = true
                withAnimation(.spring(response: 0.28, dampingFraction: 0.42)) { b.popped = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    withAnimation(.easeOut(duration: 0.5)) { b.flash = false }
                }
            }
    }
}

/// Lightens the menu bar window in light mode: about 22% white turns its #8C8C8C grey into #A6A6A6.
struct PanelTint: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { Color.white.opacity(scheme == .light ? 0.22 : 0) }
}

/// Slightly rounder corners for the menu bar window than the system's default.
enum PanelShape {
    static let radius: CGFloat = 20

    @MainActor static func round(_ window: NSWindow?) {
        guard let window, let frame = window.contentView?.superview else { return }
        for case let fx as NSVisualEffectView in [frame] + frame.subviews {
            fx.maskImage = mask(radius)
        }
        frame.wantsLayer = true
        frame.layer?.cornerRadius = radius
        frame.layer?.cornerCurve = .continuous
        frame.layer?.masksToBounds = true
        window.invalidateShadow()
    }

    private static func mask(_ r: CGFloat) -> NSImage {
        let size = NSSize(width: r * 2 + 1, height: r * 2 + 1)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }
}

/// Reports the window a view lives in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    final class V: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); found?(window) }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.found = found; return v }
    func updateNSView(_ v: V, context: Context) { v.found = found }
}

/// Feeds the recent-files list like a ticker: the list scrolls up one row at a time, the top row
/// leaves over the top edge and the new file enters at the bottom. Files that finish together are
/// queued and shown one after another, faster when the queue is long, so the list never jumps by
/// several rows. Plays regardless of Reduce Motion, by request.
@MainActor
final class RollingFeed: ObservableObject {
    /// Visible rows plus, during a scroll step, the one leaving at the top.
    @Published private(set) var rows: [FileEntry] = []
    /// Scroll position of the list, 0 at rest and -rowHeight at the end of a step.
    @Published private(set) var offset: CGFloat = 0
    private var pending: [FileEntry] = []       // oldest first
    private var seen = Set<String>()
    private var timer: Timer?
    static let visible = 3
    static let rowHeight: CGFloat = 21

    /// `files` is newest first, as the monitor keeps it.
    func update(_ files: [FileEntry]) {
        let byId = Dictionary(files.prefix(200).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if rows.isEmpty && pending.isEmpty {
            rows = Array(files.prefix(Self.visible).reversed())   // newest at the bottom
            files.prefix(200).forEach { seen.insert($0.id) }
            return
        }
        let fresh = files.prefix(80).filter { !seen.contains($0.id) }
        for f in fresh.reversed() { pending.append(f); seen.insert(f.id) }
        if pending.count > 80 { pending.removeFirst(pending.count - 80) }   // never fall far behind
        if seen.count > 20_000 { seen = Set(files.prefix(200).map(\.id)) }
        // keep names and sizes of visible rows current
        let refreshed = rows.map { byId[$0.id] ?? $0 }
        if refreshed.map(\.modified) != rows.map(\.modified) { rows = refreshed }
        step()
    }

    private func step() {
        guard timer == nil, !pending.isEmpty else { return }
        let next = pending.removeFirst()
        rows.removeAll { $0.id == next.id }
        // How long this row gets: calm when little is waiting, quicker with a backlog.
        let interval = max(0.12, min(0.7, 1.6 / Double(max(1, pending.count + 1))))
        if rows.count < Self.visible {
            // Still filling up: no scroll needed, just let it appear in place.
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { rows.append(next) }
        } else {
            rows.append(next)                                   // enters below the visible window
            let duration = min(0.45, interval * 0.95)
            // Fast steps run linearly so consecutive steps read as one continuous scroll.
            let curve: Animation = interval < 0.3 ? .linear(duration: duration) : .easeInOut(duration: duration)
            withAnimation(curve, completionCriteria: .logicallyComplete) {
                offset = -Self.rowHeight
            } completion: { [weak self] in
                guard let self else { return }
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) {
                    self.rows.removeFirst(max(0, self.rows.count - Self.visible))
                    self.offset = 0
                }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.timer = nil; self?.step() }
        }
    }
}

struct Panel: View {
    @ObservedObject var m: Monitor
    @ObservedObject var winUI: WindowUI
    @StateObject private var ui = PanelUI()
    @StateObject private var recentReveal = RecentFileReveal()
    @StateObject private var finder = FileSearch()
    @StateObject private var feed = RollingFeed()
    @Environment(\.openWindow) private var openWindow

    private func open(_ page: WindowUI.Page) {
        winUI.page = page
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private var shown: [FileEntry] { m.files }
    private var hasQuery: Bool { ui.searching && !ui.query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var showsBar: Bool { m.state == .uploading || m.state == .error }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            DriveWarningBanners(warnings: m.warnings)
            Divider().opacity(0.3)
            if ui.searching {
                VStack(spacing: 0) {
                    PanelSearchField(ui: ui).frame(height: 20.5)
                        .padding(.horizontal, 16.5).padding(.top, 9).padding(.bottom, 5.5)
                    filterChips
                    HStack {
                        Text(searchStatus).contentTransition(.numericText())
                        Spacer(minLength: 5.5)
                        if hasQuery && !finder.hits.isEmpty { Text("↩ open  ⌘Y preview") }
                    }
                    .font(.app(size: 8.5)).foregroundStyle(.tertiary).lineLimit(1)
                    .padding(.horizontal, 20).padding(.bottom, 7.5)
                    Divider().opacity(0.3)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if hasQuery {
                results.transition(.opacity)
            } else {
                Group {
                    Text(m.sectionTitle)
                        .font(.app(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .padding(.horizontal, 16.5).padding(.top, 13).padding(.bottom, 5.5)
                    driveCard
                    if !shown.isEmpty && m.snap.reachable { fileList }
                }
                .transition(.opacity)
            }
            Divider().opacity(0.3)
            footer
        }
        .frame(width: 285)
        .font(.app(size: 12))
        .background(PanelTint())
        .animation(Motion.smooth, value: m.state)
        .animation(Motion.smooth, value: ui.searching)
        .animation(Motion.smooth, value: hasQuery)
        .background {
            if !CommandLine.arguments.contains("--render-ui") {
                WindowReader { [ui] w in ui.window = w; ui.preview.attach(to: w); PanelShape.round(w) }
            }
        }
        .onReceive(m.$files) { feed.update($0) }
        .onChange(of: ui.query) { _, q in finder.search(q) }
        .onChange(of: ui.searching) { _, on in
            if on { finder.refresh(force: finder.indexed == 0) }
        }
        .onAppear { watchKeys() }
        .onDisappear { stopKeys() }
    }

    /// The local monitor only routes keys originating in this panel's window.
    private func watchKeys() {
        guard ui.keyMonitor == nil else { return }
        ui.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [ui, finder] e in
            guard e.window != nil, e.window === ui.window else { return e }
            if MainActor.assumeIsolated({ ui.bufferPendingInput(e) }) { return nil }
            let handled = MainActor.assumeIsolated { () -> Bool in
                let flags = e.modifierFlags
                let action = PanelSearchKey.route(code: e.keyCode, characters: e.charactersIgnoringModifiers ?? "",
                    command: flags.contains(.command), control: flags.contains(.control),
                    option: flags.contains(.option), shift: flags.contains(.shift),
                    searching: ui.searching, composing: ui.composing,
                    editing: ui.window?.firstResponder is NSTextView, resultsFocused: ui.resultsFocused)
                switch action {
                case .focus: ui.beginSearch()
                case .close: if !ui.preview.close() { ui.endSearch() }
                case .preview:
                    guard let hit = finder.selectedHit else { return false }
                    ui.preview.show(hit, from: ui.window)
                case .move(let delta): finder.move(delta)
                case .open(let reveal):
                    guard let hit = finder.selectedHit else { return false }
                    if reveal { finder.reveal(hit) } else { finder.open(hit) }
                case .results:
                    guard !finder.hits.isEmpty, let target = ui.resultFocus else { return false }
                    ui.window?.makeFirstResponder(target)
                case .editor: ui.beginSearch()
                case .type: ui.beginSearch(typing: e)
                case .none: return false
                }
                return true
            }
            return handled ? nil : e
        }
    }

    private func stopKeys() {
        if let k = ui.keyMonitor { NSEvent.removeMonitor(k); ui.keyMonitor = nil }
    }

    @ViewBuilder private var filterChips: some View {
        let query = SearchQuery(ui.query)
        if !query.filters.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                SearchFilterChips(query: query) { token in
                    ui.query = query.removing(token)
                    ui.beginSearch()
                }
            }
            .padding(.horizontal, 15).padding(.bottom, 4.5)
        }
    }

    private var searchStatus: String {
        if let u = finder.unavailable { return u }
        if finder.loading { return "Indexing files…" }
        let files = "\(finder.indexed.formatted()) files"
        return hasQuery ? "\(finder.total.formatted()) matches in \(files)" : "Fuzzy search across \(files)"
    }

    private var results: some View {
        Group {
            if finder.hits.isEmpty {
                Text(finder.loading ? "Indexing…" : "No matches")
                    .font(.app(size: 10.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 16.5)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(finder.hits.enumerated()), id: \.element.id) { i, h in
                                SearchRow(hit: h, selected: i == finder.selected,
                                          open: { finder.open(h) }, reveal: { finder.reveal(h) },
                                          preview: { finder.selected = i; ui.preview.show(h, from: ui.window) })
                                    .id(h.id)
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 9)
                    }
                    .onChange(of: finder.selected) { _, i in
                        if finder.hits.indices.contains(i) { proxy.scrollTo(finder.hits[i].id) }
                    }
                }
                .frame(height: min(CGFloat(finder.hits.count) * 40 + 14.5, 327.5))
                .background(SearchResultFocus(ui: ui))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7.5) {
            Milkshake(state: m.state, size: 16.5)
                .help("Shake it")
            VStack(alignment: .leading, spacing: 0) {
                Text("JuiceBar").font(.app(size: 13, weight: .medium))
                Text(m.subtitle).font(.app(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(Motion.quick, value: m.subtitle)
            }
            Spacer()
            Button {
                if ui.searching { ui.endSearch() } else { ui.beginSearch() }
            } label: {
                Image(systemName: ui.searching ? "xmark" : "magnifyingglass").font(.app(size: 10.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(IconButtonStyle())
            .help(ui.searching ? "Close search (Esc)" : "Search all files (⌘F)")
            Button { open(.general) } label: {
                Image(systemName: "gearshape").font(.app(size: 10.5))
            }
            .buttonStyle(IconButtonStyle())
            .help("Settings")
        }
        .padding(.leading, 16.5).padding(.trailing, 13).padding(.vertical, 13)
    }

    private var driveCard: some View {
        VStack(alignment: .leading, spacing: 6.5) {
            HStack(spacing: 11) {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: mountPath)) } label: {
                    Image(systemName: m.snap.reachable ? "folder" : "externaldrive.badge.xmark")
                        .font(.app(size: 11))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(FolderButtonStyle())
                .disabled(!m.snap.reachable)
                .help(m.snap.reachable ? "Open myspace in Finder" : "Not mounted")
                Button { open(.overview) } label: {
                    HStack(spacing: 9) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("myspace").font(.app(size: 11))
                            Text(m.driveDetail).font(.app(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                                .contentTransition(.numericText())
                                .animation(Motion.quick, value: m.driveDetail)
                        }
                        Spacer(minLength: 3.5)
                    }
                }
                .buttonStyle(RowButtonStyle(inset: 5.5))
                .help("Open overview")

                if m.busy {
                    ProgressView().controlSize(.small).frame(width: 22, height: 22)
                        .transition(.opacity)
                } else {
                    // Notify-when-done lives here as a bell, so the card stays symmetrical.
                    if showsBar || m.batch.notifyArmed {
                        Button { m.toggleQueueNotification() } label: {
                            Image(systemName: m.batch.notifyArmed ? "bell.fill" : "bell").font(.app(size: 9.5))
                                .contentTransition(.symbolEffect(.replace))
                                .symbolEffect(.bounce, value: m.batch.notifyArmed)
                        }
                        .buttonStyle(IconButtonStyle())
                        .disabled(m.notificationRequestPending || (!m.batch.notifyArmed && !m.canNotifyWhenClear))
                        .help(m.batch.notifyArmed ? "Notification armed: you'll hear when uploads are done. Click to cancel."
                                                  : "Notify me when uploads are done")
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                    Button { m.snap.reachable ? m.pause() : m.resume() } label: {
                        Image(systemName: m.snap.reachable ? "pause.fill" : "play.fill").font(.app(size: 9.5))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(m.snap.reachable ? "Pause: unmounts after flushing pending uploads" : "Mount ~/JuiceFS")
                    .transition(.opacity)
                }
            }
            DriveSafetyFacts(warnings: m.warnings)
            if m.state == .idle, let receipt = m.batch.receipt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if receipt.visible(at: context.date) {
                        HStack(spacing: 5.5) {
                            Text(receipt.detail(at: context.date)).font(.app(size: 9.5)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.9)
                            InfoButton(text: Explain.text["last-batch"]!, title: "last batch")
                        }
                    }
                }
                .transition(.opacity)
            }
            if let eta = m.batch.eta {
                HStack(spacing: 5.5) {
                    Text("About \(batchDuration(eta)) remaining")
                        .font(.app(size: 9.5)).foregroundStyle(.secondary)
                    InfoButton(text: Explain.text["upload-eta"]!, title: "upload time remaining")
                }
                .transition(.opacity)
            }
            if let message = m.notificationMessage {
                Text(message).font(.app(size: 8.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsBar {
                VolumeBar(value: m.progress, active: m.state == .uploading)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            }
        }
        .padding(.horizontal, 16.5).padding(.bottom, 10.5)
    }

    private var fileList: some View {
        let h = RollingFeed.rowHeight
        return VStack(alignment: .leading, spacing: 1.5) {
            // A window of exactly three rows; the content scrolls up through it like a ticker.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(feed.rows) { f in
                    Button { recentReveal.reveal(f) } label: { FileRow(name: f.name, state: m.fileState(f)) }
                        .buttonStyle(RowButtonStyle(radius: 5.5, inset: 4.5))
                        .help("Show \(f.name) in Finder")
                        .frame(height: h)
                }
            }
            .offset(y: feed.offset)
            .padding(.horizontal, 5)
            .frame(height: h * CGFloat(min(RollingFeed.visible, max(1, feed.rows.count))), alignment: .top)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                         .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .padding(.horizontal, -5)
            if let feedback = recentReveal.feedback {
                Text(feedback).font(.app(size: 9.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(feedback)
                    .transition(.opacity)
            }
            if shown.count > 3 {
                Button { open(.uploads) } label: {
                    Text("\(shown.count - 3) more · Show All")
                        .font(.app(size: 10.5))
                        .contentTransition(.numericText())
                }
                .buttonStyle(TextLinkStyle())
                .padding(.top, 3.5)
            }
        }
        .animation(Motion.quick, value: shown.count)
        .clipped()
        .padding(.horizontal, 16.5).padding(.top, 3.5).padding(.bottom, 13)
    }

    private var footer: some View {
        HStack {
            Text("Version \(appVersion)").font(.app(size: 9.5)).foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(TextLinkStyle()).font(.app(size: 9.5))
        }
        .padding(.horizontal, 16.5).padding(.vertical, 10.5)
    }
}

/// The round folder badge on the drive card: tinted on hover, pressed in on click.
struct FolderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { FolderButtonBody(configuration: configuration) }
}

private struct FolderButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @StateObject private var h = HoverBox()
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        configuration.label
            .foregroundStyle(h.on && enabled ? .primary : .secondary)
            .frame(width: 24.5, height: 24.5)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : h.on && enabled ? 0.12 : 0.07)))
            .scaleEffect(configuration.isPressed && !Motion.reduce ? 0.88 : h.on && enabled && !Motion.reduce ? 1.06 : 1)
            .contentShape(Circle())
            .onHover { v in withAnimation(Motion.hover) { h.on = v } }
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// One search result: name with its folder underneath. Click opens; the arrow reveals it in Finder.
struct SearchRow: View {
    let hit: SearchHit
    var selected = false
    let open: () -> Void
    let reveal: () -> Void
    var preview: () -> Void = {}
    @StateObject private var h = HoverBox()

    private var symbol: String {
        if hit.isFolder { return "folder" }
        switch (hit.name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg": return "photo"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "wav", "m4a": return "waveform"
        case "pdf": return "doc.richtext"
        case "json", "js", "ts", "tsx", "jsx", "swift", "py", "rs", "go", "html", "css", "sh", "yml", "yaml", "toml":
            return "chevron.left.forwardslash.chevron.right"
        case "zip", "gz", "tar", "7z": return "doc.zipper"
        default: return "doc"
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.app(size: 10.5)).foregroundStyle(.secondary).frame(width: 16.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(hit.name).font(.app(size: 10.5)).lineLimit(1).truncationMode(.middle)
                    Text(hit.folder.isEmpty ? "myspace" : hit.folder)
                        .font(.app(size: 8.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 3.5)
                Button(action: reveal) {
                    Image(systemName: "arrow.up.forward.app").font(.app(size: 9.5))
                }
                .buttonStyle(IconButtonStyle(size: 18))
                .help("Show in Finder (⌘↩)")
                .opacity(h.on || selected ? 1 : 0)
            }
            .frame(height: 32.5)
        }
        .buttonStyle(RowButtonStyle(radius: 7.5, inset: 9, vInset: 1.5, selected: selected))
        .onHover { v in withAnimation(Motion.hover) { h.on = v } }
        .contextMenu {
            Button("Open", action: open)
            Button("Show in Finder", action: reveal)
            Button("Quick Look", action: preview)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hit.url.path, forType: .string)
            }
        }
        .padding(.vertical, 1.5)
    }
}


/// Check on a worker because probing a FUSE path can block. Finder receives the exact row URL.
@MainActor
final class RecentFileReveal: ObservableObject {
    @Published private(set) var feedback: String?
    @Published private(set) var checking = false
    private var request = UUID()
    private let exists: @Sendable (String) -> Bool
    private let select: (URL) -> Void

    init(exists: @escaping @Sendable (String) -> Bool = { path in
        var info = stat()
        return lstat(path, &info) == 0
    }, select: @escaping (URL) -> Void = { url in
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }) {
        self.exists = exists
        self.select = select
    }

    func reveal(_ file: FileEntry) {
        let token = UUID()
        request = token
        feedback = nil
        checking = true
        let path = file.id, probe = exists
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { probe(path) }.value
            guard let self, self.request == token else { return }
            self.checking = false
            if found {
                self.select(URL(fileURLWithPath: path, isDirectory: false))
            } else {
                self.feedback = "\(file.name) moved or was removed."
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard self.request == token else { return }
                self.feedback = nil
            }
        }
    }
}
