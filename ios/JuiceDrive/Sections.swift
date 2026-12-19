import SwiftUI
import UIKit

/// Most recently changed files anywhere on the volume.
struct RecentsView: View {
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var uploads: UploadManager
    @StateObject private var loader = EntryLoader()

    var body: some View {
        FileList(entries: loader.entries, loading: loader.loading && !loader.loaded, error: loader.error,
                 emptyTitle: "No recent files", emptyMessage: "Files you add or change show up here.",
                 showsLocation: true, reload: reload)
            .navigationTitle("Recents")
            .task { if !loader.loaded { await reload() } }
            .refreshable { await reload() }
            .onChange(of: uploads.completedCount) { Task { await reload() } }
    }

    private func reload() async {
        guard let api = connection.api else { return }
        await loader.load { try await api.recents(limit: 100) }
    }
}

/// Files in the JuiceFS trash, with Restore.
struct TrashView: View {
    @EnvironmentObject private var connection: Connection
    @StateObject private var loader = EntryLoader()
    @State private var actionError: String?

    var body: some View {
        List {
            ForEach(loader.entries.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }) { entry in
                HStack(spacing: 14) {
                    FileIcon(entry: entry, size: 40).saturation(0.3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(.app(17)).lineLimit(1).truncationMode(.middle)
                        Text(detail(entry)).font(.app(13)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
                .swipeActions(edge: .trailing) {
                    Button { Task { await restore(entry) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                        .tint(Palette.accent)
                }
                .contextMenu {
                    Button { Task { await restore(entry) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if loader.entries.isEmpty {
                if loader.loading { ProgressView() }
                else if let error = loader.error {
                    ContentUnavailableView("Can't reach your Mac", systemImage: "wifi.exclamationmark", description: Text(error))
                } else {
                    ContentUnavailableView("Trash is empty", systemImage: "trash",
                                           description: Text("Deleted files stay here for as long as the volume's trash setting keeps them."))
                }
            }
        }
        .navigationTitle("Trash")
        .task { if !loader.loaded { await reload() } }
        .refreshable { await reload() }
        .alert("Couldn't restore", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
    }

    private func detail(_ entry: DriveEntry) -> String {
        var parts: [String] = []
        if let original = entry.originalPath { parts.append("From " + (original.parentPath == "/" ? "Drive" : String(original.parentPath.dropFirst()))) }
        if let deleted = entry.deletedAt { parts.append("Deleted " + deleted.formatted(.relative(presentation: .named))) }
        return parts.isEmpty ? "Deleted" : parts.joined(separator: " · ")
    }

    private func reload() async {
        guard let api = connection.api else { return }
        await loader.load { try await api.trash() }
    }

    private func restore(_ entry: DriveEntry) async {
        guard let api = connection.api else { return }
        do { try await api.restore(entry); await reload() }
        catch { actionError = error.localizedDescription }
    }
}

/// Files and folders with a share link.
struct SharedView: View {
    @EnvironmentObject private var connection: Connection
    @State private var shares: [Share] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var copied: String?

    var body: some View {
        List {
            ForEach(shares) { share in
                let path = share.path ?? "/" + share.id
                let entry = DriveEntry(name: (path as NSString).lastPathComponent, path: path, isDir: (path as NSString).pathExtension.isEmpty)
                HStack(spacing: 14) {
                    FileIcon(entry: entry, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(.app(17)).lineLimit(1).truncationMode(.middle)
                        Text(copied == share.id ? "Link copied" : share.url)
                            .font(.app(13)).foregroundStyle(copied == share.id ? Palette.accent : .secondary).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        UIPasteboard.general.string = share.url
                        copied = share.id
                    } label: { Image(systemName: "link") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy link")
                }
                .padding(.vertical, 4)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { Task { await unshare(share) } } label: { Label("Stop Sharing", systemImage: "xmark") }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if shares.isEmpty {
                if !loaded && error == nil { ProgressView() }
                else if let error { ContentUnavailableView("Can't load shared links", systemImage: "link", description: Text(error)) }
                else { ContentUnavailableView("Nothing shared yet", systemImage: "person.2", description: Text("Long-press a file and choose Copy Share Link.")) }
            }
        }
        .navigationTitle("Shared")
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        guard let api = connection.api else { return }
        do { shares = try await api.shares(); error = nil } catch { self.error = error.localizedDescription }
        loaded = true
    }

    private func unshare(_ share: Share) async {
        guard let api = connection.api else { return }
        try? await api.unshare(share.id)
        await reload()
    }
}
