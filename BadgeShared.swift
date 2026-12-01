import Foundation
import Darwin

enum BadgeState: String, Codable, CaseIterable, Sendable {
    case synced, pending, uploading
}

struct BadgeSnapshot: Codable {
    var generation = UUID()
    var publisherPID = getpid()
    var mount: String
    var enabled: Bool
    var complete: Bool
    var states: [String: BadgeState]

    static let notification = Notification.Name("com.falksinke.juicebar.finder-status")

    static let fileURL: URL? = {
        // Foundation's home directory inside a Finder extension is its container.
        var user = passwd()
        var entry: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: max(16384, sysconf(_SC_GETPW_R_SIZE_MAX)))
        let home = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(getuid(), &user, bytes.baseAddress!, bytes.count, &entry) == 0,
                  entry != nil, let path = user.pw_dir else { return nil }
            return String(cString: path)
        }
        guard let home else { return nil }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/JuiceBar", isDirectory: true)
            .appendingPathComponent("finder-status.json", isDirectory: false)
    }()
}
