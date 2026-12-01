import SwiftUI
import AppKit

struct FileRow: View {
    let name: String
    let state: String
    var body: some View {
        HStack(spacing: 6) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            if state == "Synced" {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            Text(state).foregroundStyle(.secondary)
                .contentTransition(.interpolate)
        }
        .font(.system(size: 12))
        .animation(Motion.smooth, value: state)
    }
}

final class PanelUI: ObservableObject {
    @Published var searching = false
    @Published var query = ""
}

struct Panel: View {
    @ObservedObject var m: Monitor
    @ObservedObject var winUI: WindowUI
    @StateObject private var ui = PanelUI()
    @Environment(\.openWindow) private var openWindow

    private func open(_ page: WindowUI.Page) {
        winUI.page = page
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private var shown: [FileEntry] {
        let q = ui.query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? m.files : m.files.filter { $0.name.lowercased().contains(q) }
    }

    private var showsBar: Bool { m.state == .uploading || m.state == .error }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.3)
            if ui.searching {
                VStack(spacing: 0) {
                    TextField("Search recent files", text: $ui.query)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                    Divider().opacity(0.3)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Text(m.sectionTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            driveCard
            if !shown.isEmpty && m.snap.reachable { fileList }
            Divider().opacity(0.3)
            footer
        }
        .frame(width: 280)
        .animation(Motion.smooth, value: m.state)
        .animation(Motion.smooth, value: ui.searching)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Milkshake(state: m.state, size: 20)
                .help("Shake it")
            VStack(alignment: .leading, spacing: 0) {
                Text("JuiceBar").font(.system(size: 14, weight: .medium))
                Text(m.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(Motion.quick, value: m.subtitle)
            }
            Spacer()
            Button {
                ui.searching.toggle()
                if !ui.searching { ui.query = "" }
            } label: {
                Image(systemName: ui.searching ? "xmark" : "magnifyingglass").font(.system(size: 12))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(IconButtonStyle())
            .help(ui.searching ? "Close search" : "Search recent files")
            Button { open(.general) } label: {
                Image(systemName: "gearshape").font(.system(size: 12))
            }
            .buttonStyle(IconButtonStyle())
            .help("Settings")
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
    }

    private var driveCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button { open(.overview) } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(Color.primary.opacity(0.07)).frame(width: 30, height: 30)
                            Image(systemName: m.snap.reachable ? "folder" : "externaldrive.badge.xmark")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("myspace").font(.system(size: 13))
                            Text(m.driveDetail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                .contentTransition(.numericText())
                                .animation(Motion.quick, value: m.driveDetail)
                        }
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(RowButtonStyle(inset: 6))
                .help("Open overview")

                if m.busy {
                    ProgressView().controlSize(.small).frame(width: 24, height: 24)
                        .transition(.opacity)
                } else {
                    Button { m.snap.reachable ? m.pause() : m.resume() } label: {
                        Image(systemName: m.snap.reachable ? "pause.fill" : "play.fill").font(.system(size: 11))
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
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var fileList: some View {
        let items = Array(shown.prefix(3))
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { f in
                Button { open(.uploads) } label: { FileRow(name: f.name, state: m.fileState(f)) }
                    .buttonStyle(RowButtonStyle(radius: 6, inset: 5))
                    .padding(.vertical, 2)
                    .transition(Motion.rowTransition)
            }
            if shown.count > 3 {
                Button { open(.uploads) } label: {
                    Text("\(shown.count - 3) more · Show All")
                        .font(.system(size: 12))
                        .contentTransition(.numericText())
                }
                .buttonStyle(TextLinkStyle())
                .padding(.top, 4)
            }
        }
        .animation(Motion.smooth, value: items.map(\.id))
        .animation(Motion.quick, value: shown.count)
        .padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 10)
    }

    private var footer: some View {
        HStack {
            Text("Version \(appVersion)").font(.system(size: 11)).foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(TextLinkStyle()).font(.system(size: 11))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}
