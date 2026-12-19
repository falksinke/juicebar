import SwiftUI

/// Sidebar + content, Drive style. On iPhone the split view collapses into a stack that starts at the sidebar.
struct RootView: View {
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var uploads: UploadManager
    @EnvironmentObject private var drive: DriveModel
    @State private var selection: SidebarItem? = .drive
    @State private var path: [DriveEntry] = []
    @State private var showSettings = false
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(selection: $selection, showSettings: $showSettings)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 320)
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .navigationDestination(for: DriveEntry.self) { entry in
                        FolderView(folder: entry.path, title: entry.name)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .overlay(alignment: .bottomTrailing) {
            if uploads.isVisible {
                UploadPanel()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: uploads.isVisible)
        .onChange(of: selection) { path.removeAll() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .task { await drive.refreshUsage(connection.api) }
        .onChange(of: uploads.completedCount) {
            Task { await drive.refreshUsage(connection.api) }
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection ?? .drive {
        case .drive: FolderView(folder: "/", title: "Drive")
        case .recents: RecentsView()
        case .shared: SharedView()
        case .trash: TrashView()
        }
    }
}

struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Binding var showSettings: Bool
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        List(selection: $selection) {
            ForEach(SidebarItem.allCases) { item in
                NavigationLink(value: item) {
                    Label {
                        Text(item.rawValue).font(.app(17, weight: selection == item ? .medium : .regular))
                    } icon: {
                        Image(systemName: selection == item ? item.selectedSymbol : item.symbol)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("JuiceDrive")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
        .safeAreaInset(edge: .bottom) {
            StorageMeter(usage: drive.usage)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .background(.bar)
        }
    }
}

/// "2.81 GB of 4 GB" with a thin bar. JuiceFS volumes usually have no quota, so without a total it shows usage only.
struct StorageMeter: View {
    let usage: Usage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.app(14))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(Palette.accent).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 4)
            .opacity(usage == nil ? 0.4 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var fraction: CGFloat {
        guard let usage else { return 0 }
        guard let total = usage.totalBytes, total > 0 else { return 1 }
        return min(1, max(0.02, CGFloat(usage.usedBytes) / CGFloat(total)))
    }

    private var label: String {
        guard let usage else { return "Checking storage…" }
        let used = ByteCountFormatter.string(fromByteCount: usage.usedBytes, countStyle: .file)
        if let total = usage.totalBytes, total > 0 {
            return "\(used) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        }
        if let files = usage.files { return "\(used) · \(files.formatted()) files" }
        return "\(used) used"
    }
}
