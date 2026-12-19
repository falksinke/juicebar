import SwiftUI

@main
struct JuiceDriveApp: App {
    @StateObject private var connection = Connection()
    @StateObject private var uploads = UploadManager()
    @StateObject private var drive = DriveModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if connection.api == nil {
                    ConnectView()
                } else {
                    RootView()
                }
            }
            .environmentObject(connection)
            .environmentObject(uploads)
            .environmentObject(drive)
            .tint(Palette.accent)
            .font(.app(16))
        }
    }
}

/// Sidebar sections. Drive, Recents, Shared and Trash map onto the JuiceFS volume;
/// the reference design's Backups and Desktop have no JuiceFS equivalent and are left out.
enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case drive = "Drive"
    case recents = "Recents"
    case shared = "Shared"
    case trash = "Trash"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .drive: return "folder"
        case .recents: return "clock"
        case .shared: return "person.2"
        case .trash: return "trash"
        }
    }
    var selectedSymbol: String {
        switch self {
        case .drive: return "folder.fill"
        case .recents: return "clock.fill"
        case .shared: return "person.2.fill"
        case .trash: return "trash.fill"
        }
    }
}

/// App-wide state that isn't tied to one screen: storage usage and the sort order.
@MainActor
final class DriveModel: ObservableObject {
    enum SortKey: String, CaseIterable { case name = "Name", modified = "Modified", size = "Size" }

    @Published var usage: Usage?
    @Published var sortKey: SortKey = .name
    @Published var ascending = true

    func refreshUsage(_ api: DriveAPI?) async {
        guard let api else { return }
        if let u = try? await api.usage() { usage = u }
    }

    func sorted(_ entries: [DriveEntry]) -> [DriveEntry] {
        entries.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }          // folders first, like Finder and Drive
            let ordered: Bool
            switch sortKey {
            case .name:
                ordered = a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .modified:
                ordered = (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
            case .size:
                ordered = (a.size ?? 0) < (b.size ?? 0)
            }
            return ascending ? ordered : !ordered
        }
    }
}
