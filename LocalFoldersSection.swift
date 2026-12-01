import SwiftUI
import AppKit

@MainActor
final class LocalFoldersModel: ObservableObject {
    @Published var project = ""
    @Published var rows: [LocalFolderRow] = []
    @Published var journals: [LocalFolderRecord] = []
    @Published var selected = Set(LocalFolderKind.allCases.filter { $0 != .dist && $0.exclusion == nil })
    struct ProjectSize: Identifiable {
        let id: String
        let count: Int
        let size: UInt64
    }
    @Published var managedProjects: [ProjectSize] = []
    @Published var stoppedTools = false
    @Published private(set) var busy = false
    @Published var error: String?
    private var preferencesKey: String { "local-folders.project." + project }

    init(sample: Bool = false) {
        if sample {
            project = "~/JuiceFS/Projects/atlas"
            rows = [.init(kind: .target, status: "On this Mac", size: 242_000_000, managed: true),
                    .init(kind: .turbo, status: "Not created", size: nil, managed: false),
                    .init(kind: .dist, status: "On JuiceFS", size: 7_000_000, managed: false)]
            managedProjects = [.init(id: project, count: 1, size: 242_000_000)]
        }
    }

    func choose() {
        guard let chosen = chooseFolder(start: project.isEmpty ? MountSettings.load().mountPoint : project) else { return }
        chooseProject(chosen)
    }
    func chooseProject(_ chosen: String) {
        project = chosen; rows = []; journals = []; stoppedTools = false; error = nil
        let preferences = UserDefaults.standard.dictionary(forKey: preferencesKey)
        if let kinds = preferences?["kinds"] as? [String] {
            selected = Set(kinds.compactMap(LocalFolderKind.init(rawValue:)).filter { $0.exclusion == nil })
        } else { selected = Set(LocalFolderKind.allCases.filter { $0 != .dist && $0.exclusion == nil }) }
        refresh()
    }
    func savePreferences() {
        guard !project.isEmpty else { return }
        UserDefaults.standard.set(["kinds": selected.map(\.rawValue)], forKey: preferencesKey)
    }
    func refreshOverview() {
        Task.detached {
            let store = LocalFoldersStore()
            do {
                let records = try store.records().filter { $0.phase == "local" }
                var totals: [String: (Int, UInt64)] = [:]
                for record in records {
                    guard UUID(uuidString: record.id) != nil, record.local == store.root + "/" + record.id else { continue }
                    try LocalFoldersFiles.directory(record.local)
                    let size = try LocalFoldersFiles.size(record.local)
                    let prior = totals[record.project] ?? (0, 0)
                    totals[record.project] = (prior.0 + 1, prior.1 + size)
                }
                let result = totals.map { ProjectSize(id: $0.key, count: $0.value.0, size: $0.value.1) }.sorted { $0.id < $1.id }
                await MainActor.run { self.managedProjects = result }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { if self.error == nil { self.error = message } }
            }
        }
    }
    func refresh() { perform(nil) }
    func recover(_ id: String) { perform(nil, recovery: id) }
    func perform(_ action: (LocalFolderKind, Bool)?, recovery: String? = nil) {
        guard !busy, !project.isEmpty else { return }
        guard (action == nil && recovery == nil) || stoppedTools else {
            error = "Stop running tools before changing folders."
            return
        }
        let path = project
        busy = true; error = nil
        Task.detached {
            let store = LocalFoldersStore()
            var message: String?
            do {
                if let recovery { try store.recover(path, id: recovery) }
                if let (kind, bringingBack) = action {
                    if bringingBack { try store.bringBack(path, kind: kind) }
                    else { try store.makeLocal(path, kind: kind) }
                }
            } catch { message = error.localizedDescription }
            var rows: [LocalFolderRow] = []
            var journals: [LocalFolderRecord] = []
            do { rows = try store.scan(path) }
            catch { if message == nil { message = error.localizedDescription } }
            do { journals = try store.records().filter { $0.project == path }.sorted { $0.updated > $1.updated } }
            catch { if message == nil { message = error.localizedDescription } }
            let result = rows, records = journals, failure = message
            await MainActor.run {
                self.rows = result; self.journals = records; self.error = failure; self.busy = false
                self.refreshOverview()
            }
        }
    }
}

/// Opt-in, project-local links. Merely opening Developer settings never scans or modifies the drive.
struct LocalFoldersSection: View {
    @StateObject private var model: LocalFoldersModel
    let sample: Bool
    init(sample: Bool = false) {
        self.sample = sample
        _model = StateObject(wrappedValue: LocalFoldersModel(sample: sample))
    }

    var body: some View {
        SettingsGroup(title: "Local tool folders") {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    InlineRow(title: "Keep these folders on this Mac",
                              note: "Choose a project, stop its tools, then create local folders or move existing contents. Original contents and recovery copies are retained.",
                              info: Explain.text["local-folders"]) {
                        Button("Choose Project…") { model.choose() }.disabled(model.busy)
                    }
                    .padding(.horizontal, -16)
                    if !model.project.isEmpty {
                        HStack {
                            if sample {
                                Text(model.project).font(.system(size: 11))
                            } else {
                                Text(model.project).font(.system(size: 11)).textSelection(.enabled)
                            }
                            Spacer()
                            if model.busy { ProgressView().controlSize(.small) }
                            Button("Refresh") { model.refresh() }.disabled(model.busy)
                        }
                            Toggle("Builds, package managers and other tools using these folders are stopped", isOn: $model.stoppedTools)
                                .font(.system(size: 11)).disabled(model.busy)
                            ForEach(model.rows) { row in
                                folderRow(row)
                            }
                            Text(".venv and venv are excluded: Python scripts use absolute interpreter paths. node_modules stays on the drive because npm ci can replace a symlink and pnpm uses store links. dist starts off.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    ForEach(model.managedProjects) { project in
                        HStack {
                            Button(project.id) { model.chooseProject(project.id) }.disabled(model.busy)
                            Spacer()
                            Text("\(project.count) \(project.count == 1 ? "folder" : "folders") · \(bytes(Double(project.size)))").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    if let error = model.error {
                        Text(error).font(.system(size: 11)).foregroundStyle(.red).textSelection(.enabled)
                    }
                    if !model.journals.isEmpty {
                        Divider()
                        HStack {
                            Text("Hidden .juicebar-recovery-* and .juicebar-restore-* folders stay in the project; git clean can delete them. Local copies and journals stay in Application Support.").font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Open Local Storage") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: LocalFoldersStore().root))
                            }
                        }
                        ForEach(model.journals) { record in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(record.kind.rawValue + " · " + record.phase).font(.system(size: 11, weight: .medium))
                                    if let message = record.message {
                                        Text(message).font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                                Spacer()
                                if record.phase != "local" && record.phase != "restored" {
                                    Button("Recover") { model.recover(record.id) }
                                        .disabled(model.busy || !model.stoppedTools)
                                }
                                if LocalFoldersFiles.exists(record.recovery) {
                                    Button("Show Original") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.recovery)]) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .onAppear { if !sample { model.refreshOverview() } }
    }
    private func folderRow(_ row: LocalFolderRow) -> some View {
        HStack(spacing: 10) {
            Toggle(row.kind.rawValue, isOn: Binding(get: { model.selected.contains(row.kind) }, set: { on in
                if on { model.selected.insert(row.kind) } else { model.selected.remove(row.kind) }
                model.savePreferences()
            }))
            .toggleStyle(.checkbox).frame(width: 135, alignment: .leading)
            .disabled(model.busy || row.kind.exclusion != nil)
            InfoButton(text: row.kind.exclusion ?? Explain.text["local-folder-kind"]!)
            Text(row.status).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if let size = row.size { Text(bytes(Double(size))).font(.system(size: 11)).foregroundStyle(.secondary) }
            Button(row.managed ? "Bring Back" : row.status == "Not created" ? "Create Local" : "Move Local") {
                model.perform((row.kind, row.managed))
            }
            .disabled(model.busy || !model.stoppedTools || (!row.managed && (!model.selected.contains(row.kind) || row.kind.exclusion != nil)) || row.status.hasPrefix("Existing link"))
        }
    }
}
