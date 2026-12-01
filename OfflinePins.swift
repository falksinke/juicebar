import SwiftUI
import CryptoKit

struct OfflinePin: Codable, Identifiable {
    let id: UUID
    let path: String
    let mount: String
    let metadata: String
    var refreshed: Date?
    var attempted: Date?
    var size: Double?
    var status: String
}

@MainActor
final class OfflinePins: ObservableObject {
    static let shared = OfflinePins()
    @Published private(set) var pins: [OfflinePin] = []
    @Published private(set) var active: UUID?
    @Published private(set) var message: String?
    @Published private(set) var cacheSummary: String?
    @Published private(set) var confirmation: Confirmation?
    @Published var daily: Bool {
        didSet { defaults.set(daily, forKey: "offlineDaily") }
    }
    struct Confirmation: Identifiable {
        let id: UUID
        let text: String
    }
    private let defaults: UserDefaults
    private var timer: Timer?
    private var accepted: UUID?

    init(defaults: UserDefaults = .standard, sample: Bool = false) {
        self.defaults = defaults
        if sample {
            daily = false
            pins = [OfflinePin(id: UUID(), path: "~/JuiceFS/Projects/atlas", mount: "", metadata: "",
                               size: 187_000_000, status: "JuiceFS reported 100.0% cached (rounded) at last check")]
            cacheSummary = "8.2 GB cache headroom · 12 GB limit"
            return
        }
        daily = defaults.bool(forKey: "offlineDaily")
        if let data = defaults.data(forKey: "offlinePins") {
            do {
                pins = try JSONDecoder().decode([OfflinePin].self, from: data)
                for index in pins.indices where pins[index].status.hasSuffix("…") {
                    pins[index].status = "Refresh interrupted. Try again."
                }
            }
            catch { message = "Saved offline projects could not be read. They have been left unchanged." }
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDue() }
        }
        refreshDue()
    }

    func pin(path: String) {
        guard active == nil, confirmation == nil else { message = "Finish the current cache operation or confirmation first."; return }
        let settings = MountSettings.load()
        active = UUID(); message = nil
        Task {
            do {
                let selected = try await Task.detached { try OfflineWork.folder(path, settings: settings) }.value
                active = nil
                if let old = pins.first(where: { $0.path == selected && $0.mount == settings.mountPoint && $0.metadata == Self.identity(settings.metaURL) }) {
                    refresh(old.id)
                    return
                }
                let item = OfflinePin(id: UUID(), path: selected, mount: settings.mountPoint, metadata: Self.identity(settings.metaURL),
                                      status: "Not downloaded yet")
                pins.append(item)
                guard save() else { return }
                refresh(item.id)
            } catch { active = nil; message = error.localizedDescription }
        }
    }

    func refresh(_ id: UUID, automatic: Bool = false) {
        guard active == nil, confirmation == nil, let pin = pins.first(where: { $0.id == id }) else { return }
        let settings = MountSettings.load()
        guard settings.mountPoint == pin.mount, Self.identity(settings.metaURL) == pin.metadata else {
            update(id, "This project belongs to a different drive configuration.")
            return
        }
        let allowOversize = accepted == id
        active = id; message = nil
        update(id, "Checking project size and cached files…")
        Task {
            defer { active = nil; accepted = nil }
            do {
                let coverage = try await Task.detached { try OfflineWork.check(pin.path, settings: settings) }.value
                let budget = try await OfflineWork.budget(settings: settings)
                cacheSummary = "\(bytes(budget.headroom)) cache headroom · \(bytes(budget.capacity)) limit"
                let totalPinned = pins.filter { $0.id != id && $0.mount == pin.mount && $0.metadata == pin.metadata }
                    .reduce(0) { $0 + ($1.size ?? 0) } + coverage.total
                let oversized = totalPinned * 1.01 > budget.capacity || coverage.missing * 1.01 > budget.headroom
                if let index = pins.firstIndex(where: { $0.id == id }) { pins[index].size = coverage.total }
                if oversized && !allowOversize {
                    let warning = "Pinned projects need about \(bytes(totalPinned)). The cache limit is \(bytes(budget.capacity)), with \(bytes(budget.headroom)) available before disk reserve. Warming this folder may evict other files or leave it partly cached."
                    update(id, "Needs confirmation: project exceeds cache headroom.")
                    if automatic { return }
                    confirmation = Confirmation(id: id, text: warning)
                    return
                }
                // Recheck identity after awaiting network metrics and before the download command.
                guard MountSettings.load() == settings else { throw OfflineWork.Failure("Drive settings changed. Try again after the mount restarts.") }
                update(id, "Downloading up to \(bytes(coverage.missing)) of \(bytes(coverage.total))…")
                _ = try await Task.detached {
                    let path = try OfflineWork.folder(pin.path, settings: settings)
                    return try OfflineWork.command(["warmup", "--threads", "8", path], binary: settings.binary)
                }.value
                update(id, "Checking downloaded files…")
                let result = try await Task.detached { try OfflineWork.check(pin.path, settings: settings) }.value
                if let index = pins.firstIndex(where: { $0.id == id }) {
                    pins[index].size = result.total
                    if result.percent >= 100 || result.total == 0 {
                        pins[index].refreshed = Date()
                        update(id, result.total == 0 ? "No data blocks to download" : "JuiceFS reported 100.0% cached (rounded) at last check")
                    } else {
                        update(id, "Only \(Int(result.percent))% cached. Free cache space and try again.")
                    }
                }
            } catch { update(id, error.localizedDescription) }
        }
    }

    func confirm() {
        guard let pending = confirmation else { return }
        confirmation = nil; accepted = pending.id
        refresh(pending.id)
    }

    func dismissConfirmation() { confirmation = nil; accepted = nil }

    func remove(_ id: UUID) {
        guard active == nil else { return }
        pins.removeAll { $0.id == id }
        if confirmation?.id == id { dismissConfirmation() }
        _ = save()
    }

    private static func identity(_ metadata: String) -> String {
        SHA256.hash(data: Data(metadata.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func refreshDue() {
        guard daily, active == nil, confirmation == nil else { return }
        let settings = MountSettings.load()
        guard Monitor.inMountTable(settings.mountPoint) else { return }
        if let pin = pins.first(where: {
            $0.mount == settings.mountPoint && $0.metadata == Self.identity(settings.metaURL) &&
            Date().timeIntervalSince($0.attempted ?? .distantPast) >= 86_400
        }) { refresh(pin.id, automatic: true) }
    }

    private func update(_ id: UUID, _ status: String) {
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return }
        pins[index].status = status; pins[index].attempted = Date()
        _ = save()
    }

    @discardableResult private func save() -> Bool {
        do {
            defaults.set(try JSONEncoder().encode(pins), forKey: "offlinePins")
            return true
        } catch { message = "Could not save offline projects: " + error.localizedDescription; return false }
    }
}
