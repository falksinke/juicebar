import SwiftUI
import UIKit

/// The file list from the reference design: a "Name ↑" header and rows with a large icon and the file name.
/// Folders push into the navigation stack; files open in Quick Look.
struct FileList: View {
    let entries: [DriveEntry]
    let loading: Bool
    let error: String?
    var emptyTitle = "This folder is empty"
    var emptyMessage = ""
    var showsLocation = false
    var reload: () async -> Void

    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var drive: DriveModel
    @State private var preview: DriveEntry?
    @State private var renaming: DriveEntry?
    @State private var newName = ""
    @State private var deleting: DriveEntry?
    @State private var actionError: String?
    @State private var exporting: ExportItem?
    @State private var busy = false

    var body: some View {
        List {
            if !entries.isEmpty {
                SortHeader()
                    .listRowSeparator(.hidden, edges: .top)
            }
            ForEach(drive.sorted(entries)) { entry in
                row(entry)
            }
        }
        .listStyle(.plain)
        .overlay { overlay }
        .overlay { if busy { ProgressView().controlSize(.large).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .fullScreenCover(item: $preview) { entry in
            FilePreview(entry: entry)
        }
        .sheet(item: $exporting) { item in
            ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let e = renaming { Task { await rename(e) } } }
        }
        .confirmationDialog(deleting.map { "Move “\($0.name)” to the Trash?" } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { if let e = deleting { Task { await delete(e) } } }
        } message: {
            Text("JuiceFS keeps it in the Trash for the number of days set on the volume.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
    }

    @ViewBuilder private func row(_ entry: DriveEntry) -> some View {
        Group {
            if entry.isDir {
                NavigationLink(value: entry) { FileRow(entry: entry, showsLocation: showsLocation) }
            } else {
                Button { preview = entry } label: { FileRow(entry: entry, showsLocation: showsLocation) }
                    .buttonStyle(.plain)
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleting = entry } label: { Label("Delete", systemImage: "trash") }
            Button { newName = entry.name; renaming = entry } label: { Label("Rename", systemImage: "pencil") }
                .tint(.gray)
        }
        .contextMenu {
            if !entry.isDir {
                Button { preview = entry } label: { Label("Open", systemImage: "eye") }
                Button { Task { await export(entry) } } label: { Label("Save or Send…", systemImage: "square.and.arrow.up") }
                Button { Task { await shareLink(entry) } } label: { Label("Copy Share Link", systemImage: "link") }
            }
            Button { newName = entry.name; renaming = entry } label: { Label("Rename", systemImage: "pencil") }
            Divider()
            Button(role: .destructive) { deleting = entry } label: { Label("Move to Trash", systemImage: "trash") }
        }
    }

    @ViewBuilder private var overlay: some View {
        if entries.isEmpty {
            if loading {
                ProgressView()
            } else if let error {
                ContentUnavailableView {
                    Label("Can't reach your Mac", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await reload() } }.buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView(emptyTitle, systemImage: "folder", description: Text(emptyMessage))
            }
        }
    }

    // MARK: Actions

    private func rename(_ entry: DriveEntry) async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != entry.name, let api = connection.api else { return }
        do {
            try await api.move(from: entry.path, to: entry.path.parentPath.appendingPathItem(name))
            await reload()
        } catch { actionError = error.localizedDescription }
    }

    private func delete(_ entry: DriveEntry) async {
        deleting = nil
        guard let api = connection.api else { return }
        do {
            try await api.delete(entry.path)
            await reload()
            await drive.refreshUsage(api)
        } catch { actionError = error.localizedDescription }
    }

    private func export(_ entry: DriveEntry) async {
        guard let api = connection.api else { return }
        busy = true
        defer { busy = false }
        do { exporting = ExportItem(url: try await api.download(entry)) }
        catch { actionError = error.localizedDescription }
    }

    private func shareLink(_ entry: DriveEntry) async {
        guard let api = connection.api else { return }
        do {
            let share = try await api.share(entry.path)
            UIPasteboard.general.string = share.url
        } catch { actionError = error.localizedDescription }
    }
}

struct ExportItem: Identifiable {
    let url: URL
    var id: URL { url }
}

/// "☐ Name ↑" — tapping toggles the order, or switches back to sorting by name.
struct SortHeader: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        Button {
            if drive.sortKey == .name { drive.ascending.toggle() } else { drive.sortKey = .name; drive.ascending = true }
        } label: {
            HStack(spacing: 6) {
                Text(drive.sortKey.rawValue)
                Image(systemName: drive.ascending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .font(.app(15, weight: .medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sorted by \(drive.sortKey.rawValue), \(drive.ascending ? "ascending" : "descending")")
    }
}

struct FileRow: View {
    let entry: DriveEntry
    var showsLocation = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        HStack(spacing: 14) {
            FileIcon(entry: entry, size: sizeClass == .regular ? 44 : 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.app(17))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .font(.app(13, relativeTo: .caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if sizeClass == .regular, !entry.isDir {
                if let modified = entry.modified {
                    Text(modified, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                        .font(.app(14)).foregroundStyle(.secondary).frame(width: 170, alignment: .leading)
                }
                Text(entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                    .font(.app(14)).foregroundStyle(.secondary).monospacedDigit().frame(width: 80, alignment: .trailing)
            }
            if entry.synced == false {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Still uploading from the Mac")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var detail: String? {
        var parts: [String] = []
        if showsLocation { parts.append(entry.path.parentPath == "/" ? "Drive" : String(entry.path.parentPath.dropFirst())) }
        if sizeClass != .regular || showsLocation {
            if !entry.isDir, let size = entry.size { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
            if let modified = entry.modified { parts.append(modified.formatted(.relative(presentation: .named))) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
