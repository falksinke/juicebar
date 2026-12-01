import AppKit

/// Keeps a short passage about myspace in the global instruction files of coding agents.
/// The passage lives in one file (~/.config/juicebar/AGENTS-juicefs.md). Each tool gets either an
/// include pointing at it or a copy between `juicebar:begin`/`juicebar:end` markers, so JuiceBar can
/// update or remove its part without touching anything else. Every file is backed up once before
/// JuiceBar first changes it (`<file>.bak-juicebar`).
@MainActor
final class AgentInstructions: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case claude = "Claude Code", codex = "Codex", gemini = "Antigravity and Gemini CLI", opencode = "OpenCode"
        var id: String { rawValue }
        var path: String {
            let h = AgentInstructions.root
            switch self {
            case .claude: return h + "/.claude/CLAUDE.md"
            case .codex: return h + "/.codex/AGENTS.md"
            case .gemini: return h + "/.gemini/GEMINI.md"
            case .opencode: return h + "/.config/opencode/opencode.json"
            }
        }
        /// The folder whose presence shows the tool is installed.
        var home: String { (path as NSString).deletingLastPathComponent }
        var how: String {
            switch self {
            case .claude: return "Adds an @include of the passage to ~/.claude/CLAUDE.md."
            case .codex: return "Adds the passage to ~/.codex/AGENTS.md."
            case .gemini: return "Adds the passage to ~/.gemini/GEMINI.md, which both tools read."
            case .opencode: return "Adds the passage to \"instructions\" in ~/.config/opencode/opencode.json."
            }
        }
    }

    @Published private(set) var enabled: Set<Tool> = []
    @Published private(set) var error: String?

    static let begin = "<!-- juicebar:begin (managed by JuiceBar › Developer; edits here are overwritten) -->"
    static let end = "<!-- juicebar:end -->"
    /// Home folder the files live in; the headless test points this at a temp copy.
    nonisolated(unsafe) static var root = NSHomeDirectory()
    static var passagePath: String { root + "/.config/juicebar/AGENTS-juicefs.md" }
    private var claudeInclude: String { "@" + (Self.root == NSHomeDirectory() ? (Self.passagePath as NSString).abbreviatingWithTildeInPath : Self.passagePath) }

    init() { refresh() }

    func installed(_ t: Tool) -> Bool { FileManager.default.fileExists(atPath: t.home) }

    func refresh() {
        var on = Set<Tool>()
        for t in Tool.allCases {
            guard let text = try? String(contentsOfFile: t.path, encoding: .utf8) else { continue }
            switch t {
            case .opencode: if text.contains(Self.passagePath) { on.insert(t) }
            default: if text.contains(Self.begin) { on.insert(t) }
            }
        }
        enabled = on
    }

    func set(_ t: Tool, _ on: Bool) {
        error = nil
        do {
            if on { try writePassage() }
            switch t {
            case .claude: try editBlock(t.path, body: on ? claudeInclude : nil)
            case .codex, .gemini: try editBlock(t.path, body: on ? Self.passage : nil)
            case .opencode: try editOpenCode(t.path, add: on)
            }
        } catch {
            self.error = "\(t.rawValue): \(error.localizedDescription)"
        }
        refresh()
    }

    /// Rewrites the shared passage and refreshes copies in enabled tools (after a JuiceBar update).
    func sync() {
        guard !enabled.isEmpty else { return }
        try? writePassage()
        for t in enabled where t == .codex || t == .gemini { try? editBlock(t.path, body: Self.passage) }
    }

    func copyForCursor() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.passage, forType: .string)
    }

    // MARK: File edits

    private func writePassage() throws {
        let dir = (Self.passagePath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let text = Self.begin + "\n" + Self.passage + "\n" + Self.end + "\n"
        if (try? String(contentsOfFile: Self.passagePath, encoding: .utf8)) != text {
            try text.write(toFile: Self.passagePath, atomically: true, encoding: .utf8)
        }
    }

    private func backup(_ path: String) {
        let b = path + ".bak-juicebar"
        if FileManager.default.fileExists(atPath: path), !FileManager.default.fileExists(atPath: b) {
            try? FileManager.default.copyItem(atPath: path, toPath: b)
        }
    }

    /// Replaces the marked block in place, adds it at the end, or removes it (with the blank line
    /// JuiceBar put before it). Text outside the markers is kept byte for byte.
    private func editBlock(_ path: String, body: String?) throws {
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var text = old
        let block = body.map { Self.begin + "\n" + $0 + "\n" + Self.end }
        if let r = text.range(of: Self.begin), let e = text.range(of: Self.end, range: r.upperBound..<text.endIndex) {
            if let block {
                text.replaceSubrange(r.lowerBound..<e.upperBound, with: block)
            } else {
                var lo = r.lowerBound, hi = e.upperBound
                if hi < text.endIndex, text[hi] == "\n" { hi = text.index(after: hi) }
                let before = text[text.startIndex..<lo]
                if before.hasSuffix("\n\n") { lo = text.index(before: lo) }
                text.removeSubrange(lo..<hi)
            }
        } else if let block {
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            if !text.isEmpty { text += "\n" }
            text += block + "\n"
        }
        guard text != old else { return }
        backup(path)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Adds or removes the passage path in opencode.json's "instructions" array; everything else is kept.
    private func editOpenCode(_ path: String, add: Bool) throws {
        var json: [String: Any] = ["$schema": "https://opencode.ai/config.json"]
        if let data = FileManager.default.contents(atPath: path) {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "JuiceBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "opencode.json is not plain JSON; left unchanged."])
            }
            json = obj
        }
        var list = json["instructions"] as? [String] ?? []
        let had = list.contains(Self.passagePath)
        if add && !had { list.append(Self.passagePath) }
        if !add { list.removeAll { $0 == Self.passagePath } }
        guard add != had else { return }
        if list.isEmpty { json.removeValue(forKey: "instructions") } else { json["instructions"] = list }
        backup(path)
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    // MARK: The passage

    static let passage = """
    ## Storage on this Mac: myspace (JuiceFS)

    Projects live in `~/JuiceFS`, a JuiceFS volume called myspace. File contents are stored in S3; names and folders in a local SQLite database. Writes land on this Mac first and upload in the background. It behaves like a normal folder, with a few differences that matter for you:

    - Every file operation is slower than on the local SSD, and every new file becomes an upload. Many tiny, short-lived files are the worst case.
    - Read mount and upload status with `/Applications/JuiceBar.app/Contents/MacOS/JuiceBar --status --json`. It returns JSON without scanning the drive. A null value means unknown.
    - Only this Mac uses the volume, so files don't change underneath you.
    - git repos here have git's fsmonitor turned on, so `git status` is fast after its first run. Creating a worktree or a clone with thousands of files is still slow. For a full copy of a project, run `/Applications/JuiceBar.app/Contents/Resources/juicebar-clone <project>`: it copies only metadata, finishes in seconds and prints the new path (a sibling named `<project> clone N`). It refuses checkouts that share git metadata, such as linked worktrees.

    ### Where to put files

    - Work inside the project folder in `~/JuiceFS/<project>`.
    - Put temporary and scratch files in `~/JuiceFS/.scratch/<project>/`, not in `/tmp` or elsewhere on the local disk, so everything about a project stays together. Delete scratch files when you no longer need them.
    - Never store secrets (keys, tokens, `.env` contents) in scratch files: everything in myspace is uploaded to S3.

    ### Dependencies and downloads

    - Dependency and build folders (`node_modules`, `.venv`, `target`, `.next`, `__pycache__`, `DerivedData` and similar) contain tens of thousands of small files, which are slow here and all get uploaded. Don't create them where the task doesn't need them, and don't reinstall dependencies that are already present.
    - Don't download things the task doesn't need: no extra model weights, datasets, SDKs or caches "just in case". Install only what you use, and remove what you added once the task is done.

    ### Per-project settings (JuiceBar)

    The user's menu bar app JuiceBar has per-project settings. You can't change them from the command line; suggest them to the user when they fit the project, and don't ask for them otherwise.

    - **Keep folders on this Mac** (JuiceBar › Settings › Developer): moves a project's rebuildable build folders (for example `target`, `.next`, `.turbo`, `DerivedData`, `.build`) to the local SSD and leaves a link in the project, so they never upload. Not for `node_modules` or `.venv`: npm and Python replace or depend on those paths. Suggest it for projects you build often.
    - **Make Available Offline** (Finder right-click, or the Developer page): keeps a whole project in the local cache. Only suggest it for small projects the user works in daily or needs without internet; it takes local disk space.
    - **Recently deleted files** stay in the drive's trash for 1 day; JuiceBar's Trash page can recover them.
    """
}
