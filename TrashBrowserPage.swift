import SwiftUI
import AppKit

struct TrashBrowserRecoveryRequest {
    let item: TrashBrowserItem
    let destination: String
}

@MainActor
final class TrashBrowserModel: ObservableObject {
    @Published private(set) var listing: TrashBrowserListing?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published var showCopyPrompt = false
    @Published var filter = ""
    private(set) var recovery: TrashBrowserRecoveryRequest?
    private var meta = ""
    private var mount = ""
    let sample: Bool

    init(sample: Bool = false) {
        self.sample = sample
        if sample {
            listing = TrashBrowserListing(items: [
                TrashBrowserItem(bucket: "2026-12-01-09", bucketInode: 0x7FFFFFFF10000001,
                    trashName: "42-108-notes.md", inode: 108, kind: 1, size: 12_288,
                    originalParent: 42, name: "notes.md", parentPath: "Projects/JuiceBar", truncated: false),
                TrashBrowserItem(bucket: "2026-12-01-08", bucketInode: 0x7FFFFFFF10000002,
                    trashName: "67-109-design.png", inode: 109, kind: 1, size: 1_658_880,
                    originalParent: 67, name: "design.png", parentPath: nil, truncated: false)
            ], volumeID: "00000000-0000-0000-0000-000000000001", limited: false, unsupported: 0, next: nil)
        }
    }

    func load() {
        guard !sample, !busy else { return }
        let saved = MountSettings.load()
        meta = saved.metaURL; mount = saved.mountPoint
        listing = nil; notice = nil; recovery = nil; showCopyPrompt = false
        guard saved.get("subdir").trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty else {
            error = "Trash browsing is unavailable for subdirectory mounts. No volume-wide trash information is shown."
            return
        }
        readListing()
    }

    func loadMore() {
        guard !sample, !busy, listing?.next != nil else { return }
        readListing(append: true)
    }

    private func readListing(append: Bool = false) {
        busy = true; error = nil
        let metadataURL = meta, mountPoint = mount, existing = append ? listing : nil
        let cursor = existing?.next
        Task {
            defer { busy = false }
            do {
                let page = try await Task.detached(priority: .utility) {
                    let metadata = try TrashBrowserMetadata(meta: metadataURL, mount: mountPoint)
                    try TrashBrowserRestore.validateMount(mount: mountPoint, volumeID: metadata.volumeID())
                    return try metadata.list(after: cursor)
                }.value
                if let existing {
                    guard existing.volumeID == page.volumeID else {
                        listing = nil
                        throw TrashBrowserError.message("The volume changed. Refresh the list.")
                    }
                    let known = Set(existing.items.map(\.id))
                    listing = TrashBrowserListing(items: existing.items + page.items.filter { !known.contains($0.id) },
                        volumeID: page.volumeID, limited: page.limited, unsupported: existing.unsupported + page.unsupported, next: page.next)
                } else { listing = page }
            } catch { listing = nil; self.error = error.localizedDescription }
        }
    }

    func chooseDestination(_ item: TrashBrowserItem) {
        guard !sample, !busy, listing != nil else { return }
        let panel = NSSavePanel()
        panel.title = "Restore \(item.name)"
        panel.prompt = "Restore"
        panel.nameFieldLabel = "Restore as:"
        panel.message = "Choose a location on this JuiceFS volume. Existing files are never replaced."
        panel.canCreateDirectories = false
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = item.truncated ? "Recovered file" : item.name
        let directory = item.parentPath.map { mount + ($0.isEmpty ? "" : "/" + $0) } ?? mount
        panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform(item, destination: url.path, copy: false)
    }

    func confirmCopy() {
        guard let recovery else { return }
        self.recovery = nil
        perform(recovery.item, destination: recovery.destination, copy: true)
    }

    func dismissCopy() { recovery = nil }

    private func perform(_ item: TrashBrowserItem, destination: String, copy: Bool) {
        guard !sample, !busy, let current = listing else { return }
        busy = true; error = nil; notice = nil
        let metadataURL = meta, mountPoint = mount, uuid = current.volumeID
        Task {
            defer { busy = false }
            do {
                let outcome = try await Task.detached(priority: .utility) {
                    try TrashBrowserRestore.run(item: item, destination: destination, meta: metadataURL,
                        mount: mountPoint, volumeID: uuid, copy: copy)
                }.value
                if outcome == .moved {
                    listing = TrashBrowserListing(items: current.items.filter { $0.id != item.id },
                        volumeID: uuid, limited: current.limited, unsupported: current.unsupported, next: current.next)
                }
                switch outcome {
                case .moved: notice = "Restored to \(destination)."
                case .copied: notice = "Recovered a copy to \(destination). The original remains in JuiceFS trash."
                }
            } catch let failure as TrashBrowserError {
                if !copy, failure.canRecoverCopy {
                    recovery = TrashBrowserRecoveryRequest(item: item, destination: destination)
                    showCopyPrompt = true
                } else if failure.permissionDenied {
                    error = copy ? "This file cannot be read with your current permissions. The original remains in trash."
                                 : "JuiceFS requires root privileges to move items out of trash. No item was restored."
                } else { error = failure.localizedDescription }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct TrashBrowserPage: View {
    @StateObject private var model: TrashBrowserModel

    init(sample: Bool = false) { _model = StateObject(wrappedValue: TrashBrowserModel(sample: sample)) }

    private var shown: [TrashBrowserItem] {
        let query = model.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = model.listing?.items ?? []
        return query.isEmpty ? items : items.filter {
            $0.name.localizedCaseInsensitiveContains(query) || ($0.originalPath?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                PageHeader(title: "Trash", sub: "Recover deleted files before JuiceFS removes them permanently.")
                Spacer()
                Button("Refresh") { model.load() }.disabled(model.busy || model.sample)
            }
            if let error = model.error { Banner(text: error) }
            if let notice = model.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.listing.map { "\($0.items.count) recent items\($0.limited ? " · more available" : "")" } ?? "JuiceFS trash")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                if model.sample {
                    Text("Filter trash").foregroundStyle(.secondary)
                        .padding(.horizontal, 6).frame(width: 170, height: 22, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                } else {
                    TextField("Filter trash", text: $model.filter).textFieldStyle(.roundedBorder).frame(width: 170)
                }
            }
            Card {
                if shown.isEmpty {
                    Text(emptyMessage)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 100).padding(16)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().padding(.leading, 16) }
                            row(item)
                        }
                    }
                }
            }
            if model.listing?.next != nil {
                Button("Load More") { model.loadMore() }.disabled(model.busy || model.sample)
            }
            if let listing = model.listing, listing.unsupported > 0 {
                Text("\(listing.unsupported) entries with unsupported names or metadata could not be shown.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text("Deletion times are UTC hourly ranges. Parent paths reflect the current metadata; deleted or renamed parents may be unavailable or different. Folder sizes are not totals; deleted children may appear separately.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Text("JuiceFS or macFUSE may deny a safe move. Recover a Copy keeps the original in trash and recovers readable files and folders without following symbolic links. Extended attributes, resource forks, ownership and original timestamps are not copied. If a folder copy stops, its partial destination is kept.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .onAppear { model.load() }
        .alert("Recover a copy instead?", isPresented: $model.showCopyPrompt) {
            Button("Recover a Copy") { model.confirmCopy() }
            Button("Cancel", role: .cancel) { model.dismissCopy() }
        } message: {
            Text("A safe move is unavailable. Recover a copy to the chosen destination without replacing existing files? The original stays in trash. Symbolic links are copied without following them. Extended attributes, resource forks, ownership and original timestamps are not copied. If a folder copy stops, its partial destination is kept.")
        }
    }

    private var emptyMessage: String {
        if model.busy && model.listing == nil { return "Reading trash metadata…" }
        if model.error != nil && model.listing == nil { return "Trash is unavailable. Check the message above." }
        return model.filter.isEmpty ? "No recoverable items in this trash listing." : "No matching items in this listing."
    }

    private func row(_ item: TrashBrowserItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind == 2 ? "folder" : item.kind == 3 ? "link" : "doc")
                .font(.system(size: 20, weight: .light)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name + (item.truncated ? "…" : "")).font(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                Text(item.originalPath.map { "/" + $0 } ?? "Original parent path unavailable")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Text("\(item.sizeLabel) · deleted during \(item.hour)")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                if item.truncated {
                    Text("JuiceFS truncated this name. Choose the recovery name yourself.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Restore…") { model.chooseDestination(item) }.disabled(model.busy || model.sample)
                .accessibilityLabel("Restore \(item.name)")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
