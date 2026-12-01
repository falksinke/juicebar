import Foundation

/// "Fast git on this drive": an includeIf in the user's global git config that, for repos under the
/// mount only, turns on git's fsmonitor (ask macOS what changed instead of checking every file through
/// FUSE) and the untracked cache. Repos elsewhere are untouched.
@MainActor
final class GitSpeedup: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var error: String?

    private var settingsFile: String { NSHomeDirectory() + "/.gitconfig-juicefs" }
    /// includeIf key for the mount, e.g. `includeIf.gitdir:~/JuiceFS/.path`.
    private var key: String {
        let m = (mountPath as NSString).abbreviatingWithTildeInPath
        return "includeIf.gitdir:\(m.hasSuffix("/") ? m : m + "/").path"
    }
    private let contents = """
    # Repos on the JuiceFS mount: let git ask macOS which files changed
    # instead of checking every file through FUSE. Managed by JuiceBar.
    [core]
    \tfsmonitor = true
    \tuntrackedCache = true
    [fsmonitor]
    \tallowRemote = true

    """

    init() { reload() }

    func reload() {
        let values = Self.git(["config", "--global", "--get-all", key]).out
        enabled = values.split(separator: "\n").contains { NSString(string: String($0)).expandingTildeInPath == settingsFile }
            && FileManager.default.fileExists(atPath: settingsFile)
    }

    func set(_ on: Bool) {
        error = nil
        if on {
            if !FileManager.default.fileExists(atPath: settingsFile) {
                do { try contents.write(toFile: settingsFile, atomically: true, encoding: .utf8) }
                catch { self.error = "Could not write \(settingsFile)."; return }
            }
            reload()
            if !enabled {
                let r = Self.git(["config", "--global", "--add", key, "~/.gitconfig-juicefs"])
                if r.code != 0 { error = "git config failed: \(r.err)" }
            }
        } else {
            // Remove only our include, matched literally; leave the settings file for reference.
            let r = Self.git(["config", "--global", "--fixed-value", "--unset-all", key, "~/.gitconfig-juicefs"])
            if r.code != 0 && r.code != 5 { error = "git config failed: \(r.err)" }
        }
        reload()
    }

    nonisolated static func git(_ args: [String]) -> (code: Int32, out: String, err: String) {
        let p = Process()
        let brew = "/opt/homebrew/bin/git"
        p.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: brew) ? brew : "/usr/bin/git")
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        p.waitUntilExit()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, o.trimmingCharacters(in: .whitespacesAndNewlines), e.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
