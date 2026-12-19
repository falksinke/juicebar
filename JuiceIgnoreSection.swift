import SwiftUI
import AppKit

/// Developer page section: turn juice ignore on, see which folders live on this Mac, edit the rules.
struct JuiceIgnoreSection: View {
    @ObservedObject var model: JuiceIgnoreModel
    let sample: Bool
    init(sample: Bool = false) {
        self.sample = sample
        _model = ObservedObject(wrappedValue: sample ? JuiceIgnoreModel(sample: true) : JuiceIgnoreModel.shared)
    }

    var body: some View {
        SettingsGroup(title: "Juice ignore") {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    InlineRow(title: "Keep re-downloadable folders off S3",
                              note: model.enabled
                                ? summary
                                : "node_modules, Python environments, Rust and other build output and caches stay in your projects but live on this Mac. They are never uploaded or downloaded.",
                              info: Explain.text["juice-ignore"]) {
                        Toggle("", isOn: Binding(get: { model.enabled }, set: { model.set($0) }))
                            .labelsHidden().developerSwitchStyle().controlSize(.small)
                    }
                    .padding(.horizontal, -16)
                    if model.enabled {
                        if let error = model.error {
                            Text(error).font(.app(size: 11)).foregroundStyle(.red).textSelection(.enabled)
                        }
                        ForEach(model.items) { item in
                            if item.id != model.items.first?.id { Divider() }
                            row(item)
                        }
                        Divider()
                        HStack {
                            Text("Add folder names or paths to a .juiceignore file; start a line with ! to keep a folder on JuiceFS.")
                                .font(.app(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Edit Rules") { editRules() }
                            Button("Show on Mac") {
                                try? FileManager.default.createDirectory(atPath: JuiceIgnoreStore.defaultRoot, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(URL(fileURLWithPath: JuiceIgnoreStore.defaultRoot))
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .onAppear { if !sample && model.enabled { JuiceIgnoreEngine.shared.measure() } }
    }

    private var summary: String {
        let on = model.items.filter { $0.status == .onMac }
        guard !on.isEmpty else { return "Watching the drive. No re-downloadable folders found yet." }
        let size = model.total > 0 ? " · " + bytes(Double(model.total)) : ""
        return "\(on.count) \(on.count == 1 ? "folder" : "folders") on this Mac\(size). New ones are picked up as tools create them."
    }

    private func row(_ item: JuiceIgnoreItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.id).font(.app(size: 11, weight: .medium)).lineLimit(1).truncationMode(.head)
                Text(item.kind + " · " + item.status.label).font(.app(size: 10)).foregroundStyle(statusColor(item.status))
            }
            Spacer()
            if let size = item.size, size > 0 { Text(bytes(Double(size))).font(.app(size: 11)).foregroundStyle(.secondary) }
            switch item.status {
            case .needsSpace:
                Button("Delete Instead") { JuiceIgnoreEngine.shared.discard(item.id) }
                    .help("Deletes the folder from the drive without copying it. Reinstall or rebuild to recreate it.")
            case .failed:
                Button("Retry") { JuiceIgnoreEngine.shared.retry(item.id) }
            default: EmptyView()
            }
            if item.status == .onMac || item.status.isProblem {
                Button("Keep on JuiceFS") { JuiceIgnoreEngine.shared.stopIgnoring(item.id) }
                    .help("Copies the folder back to the drive and adds it to .juiceignore with ! so it stays there.")
            }
        }
    }

    private func statusColor(_ s: JuiceIgnoreItem.Status) -> Color { s.isProblem ? .orange : .secondary }

    private func editRules() {
        let file = MountSettings.load().mountPoint + "/.juiceignore"
        if !FileManager.default.fileExists(atPath: file) {
            try? JuiceIgnoreMatcher.template.write(toFile: file, atomically: false, encoding: .utf8)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: file))
    }
}

extension JuiceIgnoreItem.Status {
    var isProblem: Bool {
        switch self {
        case .needsSpace, .failed: return true
        default: return false
        }
    }
}

extension JuiceIgnoreMatcher {
    static let template = """
    # Juice ignore: folders listed here stay in place but live on this Mac, never in S3.
    # JuiceBar already recognises node_modules, Python environments, Rust target,
    # .next, __pycache__ and other caches. This file adds to or overrides that.
    #
    #   dist             any folder named dist below this file's folder
    #   app/build        exactly this path, relative to this file's folder
    #   !target          keep folders named target on JuiceFS
    #
    # A .juiceignore in a project folder applies to that project only.

    """
}
