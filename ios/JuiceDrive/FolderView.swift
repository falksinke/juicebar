import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Loads a list of entries and tracks loading / error state.
@MainActor
final class EntryLoader: ObservableObject {
    @Published var entries: [DriveEntry] = []
    @Published var error: String?
    @Published var loading = false
    private(set) var loaded = false

    func load(_ fetch: () async throws -> [DriveEntry]) async {
        loading = true
        defer { loading = false }
        do {
            entries = try await fetch()
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch let e as URLError where e.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One folder of the drive: a sortable list, search, upload and file actions.
struct FolderView: View {
    let folder: String
    let title: String

    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var uploads: UploadManager
    @EnvironmentObject private var drive: DriveModel
    @StateObject private var loader = EntryLoader()
    @StateObject private var results = EntryLoader()

    @State private var query = ""
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showImporter = false
    @State private var newFolderName = ""
    @State private var showNewFolder = false
    @State private var actionError: String?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        FileList(
            entries: searching ? results.entries : loader.entries,
            loading: searching ? results.loading : loader.loading && !loader.loaded,
            error: searching ? results.error : loader.error,
            emptyTitle: searching ? "No results" : "This folder is empty",
            emptyMessage: searching ? "Nothing matches “\(query)”." : "Tap + to upload photos or files.",
            showsLocation: searching,
            reload: reload
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(folder == "/" ? .large : .inline)
        .searchable(text: $query, prompt: "Search in Drive")
        .task(id: query) {
            guard searching, let api = connection.api else { return }
            try? await Task.sleep(for: .milliseconds(250))     // debounce typing
            guard !Task.isCancelled else { return }
            await results.load { try await api.search(query) }
        }
        .task { if !loader.loaded { await reload() } }
        .refreshable { await reload() }
        .onChange(of: uploads.completedCount) {
            Task { await reload() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showPhotos = true } label: { Label("Upload Photos & Videos", systemImage: "photo.on.rectangle") }
                    Button { showImporter = true } label: { Label("Upload Files", systemImage: "doc.badge.arrow.up") }
                    Divider()
                    Button { newFolderName = ""; showNewFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
                .accessibilityLabel("Add")
            }
            ToolbarItem(placement: .topBarTrailing) { SortMenu() }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, matching: .any(of: [.images, .videos]), photoLibrary: .shared())
        .onChange(of: photoItems) { Task { await uploadPhotos() } }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { uploadFiles(urls) }
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { await createFolder() } }
        }
        .alert("Something went wrong", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(actionError ?? "") }
    }

    private func reload() async {
        guard let api = connection.api else { return }
        await loader.load { try await api.list(folder) }
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let api = connection.api else { return }
        do { try await api.mkdir(folder.appendingPathItem(name)); await reload() }
        catch { actionError = error.localizedDescription }
    }

    /// Copies picked files into the app's temp folder (the picker's URLs are only readable briefly) and queues them.
    private func uploadFiles(_ urls: [URL]) {
        guard let api = connection.api else { return }
        var staged: [URL] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let copy = try? Staging.copy(url) { staged.append(copy) }
        }
        uploads.enqueue(staged, into: folder, api: api)
    }

    private func uploadPhotos() async {
        guard !photoItems.isEmpty, let api = connection.api else { return }
        let items = photoItems
        photoItems = []
        var staged: [URL] = []
        for item in items {
            if let file = try? await item.loadTransferable(type: PickedMedia.self) { staged.append(file.url) }
        }
        if staged.count < items.count { actionError = "\(items.count - staged.count) item(s) couldn't be read from Photos." }
        uploads.enqueue(staged, into: folder, api: api)
    }
}

/// Copies files into a private staging folder so uploads can read them later.
enum Staging {
    static func copy(_ url: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Uploads/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }
}

/// A photo or video from the Photos picker, received as a file so large videos aren't loaded into memory.
struct PickedMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            PickedMedia(url: try Staging.copy(received.file))
        }
    }
}

struct SortMenu: View {
    @EnvironmentObject private var drive: DriveModel

    var body: some View {
        Menu {
            Picker("Sort by", selection: $drive.sortKey) {
                ForEach(DriveModel.SortKey.allCases, id: \.self) { Text($0.rawValue) }
            }
            Picker("Order", selection: $drive.ascending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down.circle")
        }
        .accessibilityLabel("Sort")
    }
}
