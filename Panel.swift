import SwiftUI
import AppKit

struct FileRow: View {
    let name: String
    let state: String
    var body: some View {
        HStack(spacing: 5) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 10)
            if state == "Synced" {
                SyncedCheck()
            }
            Text(state).foregroundStyle(state == "Synced" ? .secondary : .primary)
                .contentTransition(.interpolate)
        }
        .font(.app(size: 9.5))
        .animation(Motion.smooth, value: state)
    }
}

/// The checkmark pops in with a bouncy spring and a short green flash whenever it appears:
/// when a row turns Synced, and when a freshly synced row slides in. Busy uploads look busy.
struct SyncedCheck: View {
    final class Box: ObservableObject { @Published var popped = false; @Published var flash = false }
    @StateObject private var b = Box()
    var body: some View {
        Image(systemName: "checkmark").font(.app(size: 7, weight: .bold))
            .foregroundStyle(b.flash ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tertiary))
            .scaleEffect(b.popped ? 1 : 0.1)
            .background(Circle().fill(Color.green.opacity(b.flash ? 0.22 : 0)).frame(width: 13.5, height: 13.5)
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

final class PanelUI: ObservableObject {
    @Published var searching = false
    @Published var query = ""
    /// The panel's window, so the key monitor ignores keys typed in other windows.
    weak var window: NSWindow?
    var keyMonitor: Any?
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

struct Panel: View {
    @ObservedObject var m: Monitor
    @ObservedObject var winUI: WindowUI
    @StateObject private var ui = PanelUI()
    @StateObject private var finder = FileSearch()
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
                    TextField("Search all files", text: $ui.query)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .onSubmit { if let h = finder.selectedHit { finder.open(h) } }
                        .padding(.horizontal, 15.5).padding(.top, 8.5).padding(.bottom, 5)
                    HStack {
                        Text(searchStatus).contentTransition(.numericText())
                        Spacer(minLength: 5)
                        if hasQuery && !finder.hits.isEmpty { Text("↩ open  ⌘↩ show") }
                    }
                    .font(.app(size: 7.5)).foregroundStyle(.tertiary).lineLimit(1)
                    .padding(.horizontal, 18.5).padding(.bottom, 7)
                    Divider().opacity(0.3)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if hasQuery {
                results.transition(.opacity)
            } else {
                Group {
                    Text(m.sectionTitle)
                        .font(.app(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .padding(.horizontal, 15.5).padding(.top, 12).padding(.bottom, 5)
                    driveCard
                    if !shown.isEmpty && m.snap.reachable { fileList }
                }
                .transition(.opacity)
            }
            Divider().opacity(0.3)
            footer
        }
        .frame(width: 246)
        .font(.app(size: 10))
        .background(PanelTint())
        .animation(Motion.smooth, value: m.state)
        .animation(Motion.smooth, value: ui.searching)
        .animation(Motion.smooth, value: hasQuery)
        .background(WindowReader { [ui] w in ui.window = w; PanelShape.round(w) })
        .onChange(of: ui.query) { _, q in finder.search(q) }
        .onChange(of: ui.searching) { _, on in
            if on { finder.refresh(force: finder.indexed == 0); watchKeys() } else { stopKeys() }
        }
        .onAppear { if ui.searching { watchKeys() } }
        .onDisappear { stopKeys() }
    }

    /// ↑ and ↓ move the selection, ↩ opens it, ⌘↩ shows it in Finder.
    private func watchKeys() {
        guard ui.keyMonitor == nil else { return }
        ui.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [ui, finder] e in
            guard ui.searching, e.window != nil, e.window === ui.window else { return e }
            let code = e.keyCode, command = e.modifierFlags.contains(.command)
            let handled = MainActor.assumeIsolated { () -> Bool in
                switch code {
                case 125: finder.move(1); return true                 // down
                case 126: finder.move(-1); return true                // up
                case 36, 76:                                          // return, enter
                    guard let h = finder.selectedHit else { return false }
                    if command { finder.reveal(h) } else { finder.open(h) }
                    return true
                default: return false
                }
            }
            return handled ? nil : e
        }
    }

    private func stopKeys() {
        if let k = ui.keyMonitor { NSEvent.removeMonitor(k); ui.keyMonitor = nil }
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
                    .font(.app(size: 9.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 15.5)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(finder.hits.enumerated()), id: \.element.id) { i, h in
                                SearchRow(hit: h, selected: i == finder.selected,
                                          open: { finder.open(h) }, reveal: { finder.reveal(h) })
                                    .id(h.id)
                            }
                        }
                        .padding(.horizontal, 18.5).padding(.vertical, 8.5)
                    }
                    .onChange(of: finder.selected) { _, i in
                        if finder.hits.indices.contains(i) { proxy.scrollTo(finder.hits[i].id) }
                    }
                }
                .frame(height: min(CGFloat(finder.hits.count) * 37.5 + 13.5, 306))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Milkshake(state: m.state, size: 15.5)
                .help("Shake it")
            VStack(alignment: .leading, spacing: 0) {
                Text("JuiceBar").font(.app(size: 11, weight: .medium))
                Text(m.subtitle).font(.app(size: 8.5)).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(Motion.quick, value: m.subtitle)
            }
            Spacer()
            Button {
                ui.searching.toggle()
                if !ui.searching { ui.query = "" }
            } label: {
                Image(systemName: ui.searching ? "xmark" : "magnifyingglass").font(.app(size: 9.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(IconButtonStyle())
            .help(ui.searching ? "Close search" : "Search all files")
            Button { open(.general) } label: {
                Image(systemName: "gearshape").font(.app(size: 9.5))
            }
            .buttonStyle(IconButtonStyle())
            .help("Settings")
        }
        .padding(.leading, 15.5).padding(.trailing, 12).padding(.vertical, 12)
    }

    private var driveCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: mountPath)) } label: {
                    Image(systemName: m.snap.reachable ? "folder" : "externaldrive.badge.xmark")
                        .font(.app(size: 10))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(FolderButtonStyle())
                .disabled(!m.snap.reachable)
                .help(m.snap.reachable ? "Open myspace in Finder" : "Not mounted")
                Button { open(.overview) } label: {
                    HStack(spacing: 8.5) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("myspace").font(.app(size: 10))
                            Text(m.driveDetail).font(.app(size: 8.5)).foregroundStyle(.secondary).lineLimit(1)
                                .contentTransition(.numericText())
                                .animation(Motion.quick, value: m.driveDetail)
                        }
                        Spacer(minLength: 3.5)
                    }
                }
                .buttonStyle(RowButtonStyle(inset: 5))
                .help("Open overview")

                if m.busy {
                    ProgressView().controlSize(.small).frame(width: 20.5, height: 20.5)
                        .transition(.opacity)
                } else {
                    Button { m.snap.reachable ? m.pause() : m.resume() } label: {
                        Image(systemName: m.snap.reachable ? "pause.fill" : "play.fill").font(.app(size: 8.5))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(IconButtonStyle())
                    .help(m.snap.reachable ? "Pause: unmounts after flushing pending uploads" : "Mount ~/JuiceFS")
                    .transition(.opacity)
                }
            }
            if showsBar {
                VolumeBar(value: m.progress, active: m.state == .uploading)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
            }
        }
        .padding(.horizontal, 15.5).padding(.bottom, 10)
    }

    private var fileList: some View {
        let items = Array(shown.prefix(3))
        return VStack(alignment: .leading, spacing: 1.5) {
            ForEach(items) { f in
                Button { open(.uploads) } label: { FileRow(name: f.name, state: m.fileState(f)) }
                    .buttonStyle(RowButtonStyle(radius: 5, inset: 4))
                    .padding(.vertical, 1.5)
                    .transition(Motion.rowTransition)
            }
            if shown.count > 3 {
                Button { open(.uploads) } label: {
                    Text("\(shown.count - 3) more · Show All")
                        .font(.app(size: 9.5))
                        .contentTransition(.numericText())
                }
                .buttonStyle(TextLinkStyle())
                .padding(.top, 3.5)
            }
        }
        .animation(Motion.smooth, value: items.map(\.id))
        .animation(Motion.quick, value: shown.count)
        .padding(.horizontal, 15.5).padding(.top, 3.5).padding(.bottom, 12)
    }

    private var footer: some View {
        HStack {
            Text("Version \(appVersion)").font(.app(size: 8.5)).foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(TextLinkStyle()).font(.app(size: 8.5))
        }
        .padding(.horizontal, 15.5).padding(.vertical, 10)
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
            .frame(width: 23, height: 23)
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
            HStack(spacing: 7.5) {
                Image(systemName: symbol).font(.app(size: 9.5)).foregroundStyle(.secondary).frame(width: 15.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(hit.name).font(.app(size: 9.5)).lineLimit(1).truncationMode(.middle)
                    Text(hit.folder.isEmpty ? "myspace" : hit.folder)
                        .font(.app(size: 7.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 3.5)
                Button(action: reveal) {
                    Image(systemName: "arrow.up.forward.app").font(.app(size: 8.5))
                }
                .buttonStyle(IconButtonStyle(size: 17))
                .help("Show in Finder (⌘↩)")
                .opacity(h.on || selected ? 1 : 0)
            }
            .frame(height: 30.5)
        }
        .buttonStyle(RowButtonStyle(radius: 7, inset: 8.5, vInset: 1.5, selected: selected))
        .onHover { v in withAnimation(Motion.hover) { h.on = v } }
        .contextMenu {
            Button("Open", action: open)
            Button("Show in Finder", action: reveal)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hit.url.path, forType: .string)
            }
        }
        .padding(.vertical, 1.5)
    }
}
