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

    /// Starts reading the current state in the background. Running git on the main thread while
    /// SwiftUI builds a view makes waitUntilExit spin the run loop mid-update, which aborts the app.
    init() { reload() }

    func reload() {
        let key = key, file = settingsFile
        Task.detached {
            let on = Self.isEnabled(key: key, file: file)
            await MainActor.run { self.enabled = on }
        }
    }

    nonisolated private static func isEnabled(key: String, file: String) -> Bool {
        let values = git(["config", "--global", "--get-all", key]).out
        return values.split(separator: "\n").contains { NSString(string: String($0)).expandingTildeInPath == file }
            && FileManager.default.fileExists(atPath: file)
    }

    func set(_ on: Bool) {
        error = nil
        enabled = on   // optimistic; corrected by the check below
        let key = key, file = settingsFile, contents = contents
        Task.detached {
            var failure: String?
            if on {
                if !FileManager.default.fileExists(atPath: file) {
                    do { try contents.write(toFile: file, atomically: true, encoding: .utf8) }
                    catch { failure = "Could not write \(file)." }
                }
                if failure == nil && !Self.isEnabled(key: key, file: file) {
                    let r = Self.git(["config", "--global", "--add", key, "~/.gitconfig-juicefs"])
                    if r.code != 0 { failure = "git config failed: \(r.err)" }
                }
            } else {
                // Remove only our include, matched literally; leave the settings file for reference.
                let r = Self.git(["config", "--global", "--fixed-value", "--unset-all", key, "~/.gitconfig-juicefs"])
                if r.code != 0 && r.code != 5 { failure = "git config failed: \(r.err)" }
            }
            let now = Self.isEnabled(key: key, file: file), message = failure
            await MainActor.run { self.error = message; self.enabled = now }
        }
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
