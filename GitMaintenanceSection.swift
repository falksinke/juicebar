import SwiftUI

@MainActor
final class GitMaintenanceModel: ObservableObject {
    static let shared = GitMaintenanceModel()
    @Published private(set) var state = GitMaintenanceState()
    @Published var confirmEnable = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private let store = GitMaintenanceStore()

    private init() { reload() }

    private func reload() {
        do { state = try store.load() }
        catch { message = "The maintenance ownership record could not be read: \(error.localizedDescription)" }
    }

    func apply(_ enabled: Bool) {
        guard !busy else { return }
        busy = true; message = nil
        let settings = MountSettings.load(), store = store
        Task.detached {
            do {
                let result = try GitMaintenanceWork.apply(enable: enabled, settings: settings, store: store)
                await MainActor.run { self.state = result.state; self.message = result.message; self.busy = false }
            } catch {
                let failure = error.localizedDescription
                await MainActor.run { self.reload(); self.message = failure; self.busy = false }
            }
        }
    }
}

struct GitMaintenanceSection: View {
    @ObservedObject private var model = GitMaintenanceModel.shared

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                InlineRow(title: "Background git maintenance for repos on this drive",
                          note: model.message ?? (model.state.enabled ? "Enabled. Rescan to find new repositories on this drive." : "Off by default. Discover standalone repositories from the metadata index."),
                          info: Explain.text["git-maintenance"]) {
                    HStack(spacing: 8) {
                        if model.busy { ProgressView().controlSize(.small) }
                        Toggle("Background git maintenance", isOn: Binding(
                            get: { model.state.enabled },
                            set: { if $0 { model.confirmEnable = true } else { model.apply(false) } }
                        )).labelsHidden().developerSwitchStyle().controlSize(.small)
                            .disabled(model.busy)
                    }
                }
                if model.state.enabled || !model.state.owned.isEmpty {
                    Divider()
                    InlineRow(title: "\(model.state.owned.count) repositories managed by JuiceBar",
                              note: "Existing registrations stay yours. Turning this off keeps Git's shared scheduler running.") {
                        if model.state.enabled {
                            Button("Rescan") { model.apply(true) }.disabled(model.busy)
                        } else {
                            Button("Retry Cleanup") { model.apply(false) }.disabled(model.busy)
                        }
                    }
                }
            }
        }
        .alert("Enable background Git maintenance?", isPresented: $model.confirmEnable) {
            Button("Enable") { model.apply(true) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Git will update each newly registered repository's local configuration and add it to your global maintenance.repo list. Git maintenance start installs or updates Git's shared hourly, daily and weekly macOS schedule, which can replace existing Git scheduler customizations. Maintenance may fetch from remotes. Disable removes only registrations added by JuiceBar; local maintenance tuning and the shared scheduler remain. Linked worktrees, submodules and redirected repositories are skipped.")
        }
    }
}
