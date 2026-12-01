import Foundation

/// Every command runs without inherited Git overrides or an ambient repository.
struct GitMaintenanceGit {
    let executable: String
    init() throws {
        executable = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/git") ? "/opt/homebrew/bin/git" : "/usr/bin/git"
        let version = try run(["--version"]).split(separator: " ").dropFirst(2).first?.split(separator: ".").prefix(2).compactMap { Int($0) } ?? []
        guard version.count == 2, version[0] > 2 || (version[0] == 2 && version[1] >= 31) else {
            throw DriveError("Background maintenance requires Git 2.31 or newer.")
        }
    }

    func run(_ arguments: [String], absentOK: Bool = false) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]) { _, new in new }
        process.standardOutput = pipe; process.standardError = pipe; process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 || (absentOK && [1, 5].contains(process.terminationStatus)) else {
            throw DriveError(String(output.suffix(900)).trimmingCharacters(in: .newlines))
        }
        return output
    }

    func registrations() throws -> [String] {
        try run(["config", "--global", "--includes", "--null", "--get-all", "maintenance.repo"], absentOK: true)
            .split(separator: "\0").map(String.init)
    }

    /// Exact-value removal works even after a repository was deleted or the drive unmounted.
    func unregister(_ path: String) throws {
        _ = try run(["config", "--global", "--fixed-value", "--unset-all", "maintenance.repo", path], absentOK: true)
        guard !(try registrations()).contains(path) else {
            throw DriveError("A registration for \(path) remains in an included Git configuration. Remove it there, then retry cleanup.")
        }
    }
}

struct GitMaintenanceState: Codable {
    var enabled = false
    var schedulerStarted = false
    var owned: [String] = []
}

/// The write-ahead ownership file survives failures between register and UI updates.
struct GitMaintenanceStore {
    let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/JuiceBar/git-maintenance.json")

    func load() throws -> GitMaintenanceState {
        guard FileManager.default.fileExists(atPath: url.path) else { return GitMaintenanceState() }
        return try JSONDecoder().decode(GitMaintenanceState.self, from: Data(contentsOf: url))
    }

    func save(_ state: GitMaintenanceState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}

enum GitMaintenanceWork {
    struct Result { let state: GitMaintenanceState; let message: String }

    static func apply(enable: Bool, settings: MountSettings, store: GitMaintenanceStore) throws -> Result {
        var state = try store.load()
        let git = try GitMaintenanceGit()
        state.enabled = enable
        if !enable { state.schedulerStarted = false }
        try store.save(state)
        if !enable {
            var failures: [String] = []
            for path in state.owned {
                do {
                    try git.unregister(path)
                    state.owned.removeAll { $0 == path }; try store.save(state)
                } catch { failures.append(error.localizedDescription) }
            }
            return Result(state: try store.load(), message: failures.isEmpty
                ? "Disabled. JuiceBar's registrations were removed; Git's shared scheduler and local repository tuning are retained."
                : "Disabled, but cleanup needs a retry: " + failures.joined(separator: "\n"))
        }
        let mount = try BadgeMetadata.lexicalPath(settings.mountPoint)
        try GitMaintenanceMetadata.requireMounted(mount)
        let scan = try GitMaintenanceMetadata.repositories(settings: settings)
        var valid: [String] = [], skipped = 0
        for path in scan.paths {
            do { try GitMaintenanceMetadata.validate(path, mount: mount, git: git); valid.append(path) }
            catch { skipped += 1 }
        }
        // A missing or temporarily invalid repository is retained until explicit Disable.
        var existing = try git.registrations()
        var preserved = 0
        for path in valid {
            let ours = state.owned.contains(path)
            if existing.contains(where: { canonical($0) == path || canonical($0) == path + "/.git" }) {
                if !ours { preserved += 1 }
                continue
            }
            if !ours {
                state.owned.append(path)
                try store.save(state) // Save intent before Git can write either configuration.
            }
            // Revalidate immediately before each repository-local write.
            try GitMaintenanceMetadata.validate(path, mount: mount, git: git)
            try scan.verifyMount()
            _ = try git.run(["-C", path, "maintenance", "register"])
            existing = try git.registrations()
            guard existing.contains(path) else { throw DriveError("Git did not retain the registration for \(path).") }
        }
        if !state.schedulerStarted, let first = valid.first(where: { state.owned.contains($0) }) {
            try GitMaintenanceMetadata.validate(first, mount: mount, git: git)
            try scan.verifyMount()
            _ = try git.run(["-C", first, "maintenance", "start"])
            state.schedulerStarted = true
            try store.save(state)
        }
        return Result(state: state, message: "\(state.owned.count) repositories managed by JuiceBar. \(preserved) existing registrations preserved. \(skipped) unsupported or unavailable repositories skipped.")
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).resolvingSymlinksInPath().path
    }
}
