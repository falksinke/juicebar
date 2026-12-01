import SwiftUI
import AppKit

struct OfflineSection: View {
    @ObservedObject private var model: OfflinePins

    init(sample: Bool = false) {
        model = sample ? OfflinePins(sample: true) : OfflinePins.shared
    }

    var body: some View {
        SettingsGroup(title: "Offline projects") {
            Card {
                VStack(spacing: 0) {
                    InlineRow(title: "Keep projects in this Mac's cache", note: model.cacheSummary, info: Explain.text["offline-projects"]) {
                        Button("Add Folder…") { chooseProject() }.disabled(model.active != nil || model.confirmation != nil)
                    }
                    if let message = model.message {
                        Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 10)
                    }
                    ForEach(model.pins) { pin in
                        Divider()
                        InlineRow(title: (pin.path as NSString).lastPathComponent,
                                  note: "\((pin.path as NSString).abbreviatingWithTildeInPath)\n\(pin.status)") {
                            HStack(spacing: 8) {
                                if model.active == pin.id { ProgressView().controlSize(.small) }
                                Button("Refresh") { model.refresh(pin.id) }.disabled(model.active != nil)
                                Button { model.remove(pin.id) } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless).help("Remove pin; cached files are kept")
                                    .accessibilityLabel("Remove offline pin for \((pin.path as NSString).lastPathComponent)")
                                    .disabled(model.active != nil)
                            }
                        }
                    }
                    Divider()
                    InlineRow(title: "Refresh daily while JuiceBar is running", info: Explain.text["offline-daily"]) {
                        Toggle("Refresh offline projects daily", isOn: $model.daily)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        }
        .alert("Project exceeds available cache", isPresented: Binding(
            get: { model.confirmation != nil },
            set: { if !$0 { model.dismissConfirmation() } }
        )) {
            Button("Warm Anyway") { model.confirm() }
            Button("Cancel", role: .cancel) { model.dismissConfirmation() }
        } message: { Text(model.confirmation?.text ?? "") }
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: MountSettings.load().mountPoint)
        panel.prompt = "Pin Project"
        if panel.runModal() == .OK, let path = panel.url?.path { model.pin(path: path) }
    }
}
