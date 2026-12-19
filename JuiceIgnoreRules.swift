import Foundation

/// A kind of folder that tools can download or rebuild, so it never needs to be in S3.
struct JuiceIgnoreRule: Equatable, Sendable {
    /// Folder name, or "*" for any folder that holds one of `inside`.
    let name: String
    /// At least one of these must sit next to the folder. Empty means no requirement.
    var sibling: [String] = []
    /// The rule does not apply when one of these sits next to the folder.
    var unlessSibling: [String] = []
    /// At least one of these must be inside the folder. Empty means no requirement.
    var inside: [String] = []
    let kind: String
    /// Packages and environments are copied to this Mac when moved; build output and caches are
    /// deleted instead, because the next build recreates them and copying would download them from S3.
    var copy = false
}

/// What `.juiceignore` and the built-in rules say about one folder.
enum JuiceIgnoreDecision: Equatable, Sendable {
    case ignore(String)
    case keep
}

/// Recognises re-downloadable folders. Pure logic: the file system is reached only through `exists`.
///
/// `.juiceignore` files work like a small `.gitignore` for folders. Each line is a folder name
/// (any depth below the file), a path with a slash (relative to the file's folder), or either one
/// with a leading `!` to keep that folder on JuiceFS. Deeper files and later lines win.
struct JuiceIgnoreMatcher: Sendable {
    struct Line: Equatable, Sendable {
        let pattern: String
        let negated: Bool
        var anchored: Bool { pattern.contains("/") }
    }

    static let defaults: [JuiceIgnoreRule] = [
        // pnpm removes the linked folder's target and then fails, so pnpm projects stay as they are.
        .init(name: "node_modules", sibling: ["package.json"], unlessSibling: ["pnpm-lock.yaml", "pnpm-workspace.yaml"], kind: "Node packages", copy: true),
        .init(name: "*", inside: ["pyvenv.cfg"], kind: "Python environment", copy: true),
        .init(name: "__pycache__", kind: "Python bytecode"),
        .init(name: ".pytest_cache", kind: "Test cache"),
        .init(name: ".mypy_cache", kind: "Type checker cache"),
        .init(name: ".ruff_cache", kind: "Linter cache"),
        .init(name: ".tox", kind: "Python test environments"),
        .init(name: ".nox", kind: "Python test environments"),
        .init(name: "target", sibling: ["Cargo.toml"], kind: "Rust build output"),
        .init(name: ".next", sibling: ["package.json"], kind: "Next.js build output"),
        .init(name: ".nuxt", sibling: ["package.json"], kind: "Nuxt build output"),
        .init(name: ".svelte-kit", sibling: ["package.json"], kind: "SvelteKit build output"),
        .init(name: ".turbo", kind: "Turborepo cache"),
        .init(name: ".parcel-cache", kind: "Parcel cache"),
        .init(name: ".angular", sibling: ["angular.json"], kind: "Angular cache"),
        .init(name: ".build", sibling: ["Package.swift"], kind: "Swift build output"),
        .init(name: "DerivedData", kind: "Xcode build output"),
        .init(name: "Pods", sibling: ["Podfile"], kind: "CocoaPods", copy: true),
        .init(name: ".gradle", kind: "Gradle cache"),
        .init(name: "build", sibling: ["build.gradle", "build.gradle.kts"], kind: "Gradle build output"),
        .init(name: ".dart_tool", sibling: ["pubspec.yaml"], kind: "Dart tool cache"),
        .init(name: ".terraform", kind: "Terraform providers", copy: true),
    ]

    /// Whether a folder of this kind is copied when moved (true for anything not built in).
    static func copies(_ kind: String) -> Bool {
        defaults.first { $0.kind == kind }?.copy ?? true
    }

    /// Folder names worth a look, before any file check. Python environments are found by `pyvenv.cfg`.
    static let defaultNames: Set<String> = Set(defaults.map(\.name).filter { $0 != "*" })
    static let venvMarker = "pyvenv.cfg"

    /// Parsed `.juiceignore` files by folder, relative to the mount ("" is the mount itself).
    var files: [String: [Line]] = [:]

    static func parse(_ text: String) -> [Line] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            let negated = line.hasPrefix("!")
            if negated { line.removeFirst() }
            while line.hasPrefix("/") { line.removeFirst() }
            while line.hasSuffix("/") { line.removeLast() }
            let parts = line.split(separator: "/")
            guard !line.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
            return Line(pattern: parts.joined(separator: "/"), negated: negated)
        }
    }

    /// Every name a `.juiceignore` line could match, to widen the event filter and the metadata scan.
    var names: Set<String> {
        var out = Self.defaultNames
        for lines in files.values { for l in lines where !l.negated { out.insert(String(l.pattern.split(separator: "/").last!)) } }
        return out
    }

    /// Never touch the drive's own folders or JuiceBar's temporary names.
    static func eligible(_ relative: String) -> Bool {
        let parts = relative.split(separator: "/")
        guard let first = parts.first, first != ".trash", first != ".juicebar", !parts.isEmpty else { return false }
        return !parts.contains { $0.hasPrefix(".juiceignore-") || $0.hasPrefix(".juicebar-") || $0 == ".git" }
    }

    /// `exists` takes a path relative to the mount and must not follow a final symbolic link.
    func decision(for relative: String, exists: (String) -> Bool) -> JuiceIgnoreDecision? {
        guard Self.eligible(relative) else { return nil }
        let name = (relative as NSString).lastPathComponent
        let parent = (relative as NSString).deletingLastPathComponent

        // Explicit lines, shallow to deep, so the deepest last match wins.
        var explicit: Line?
        var folder = ""
        let folders = parent.isEmpty ? [""] : [""] + parent.split(separator: "/").indices.map {
            parent.split(separator: "/")[...$0].joined(separator: "/")
        }
        for dir in folders {
            folder = dir
            for line in files[folder] ?? [] {
                if line.anchored {
                    if (folder.isEmpty ? line.pattern : folder + "/" + line.pattern) == relative { explicit = line }
                } else if line.pattern == name {
                    explicit = line
                }
            }
        }
        if let explicit { return explicit.negated ? .keep : .ignore("Listed in .juiceignore") }

        let join: (String) -> String = { parent.isEmpty ? $0 : parent + "/" + $0 }
        for rule in Self.defaults where rule.name == name || rule.name == "*" {
            if !rule.sibling.isEmpty, !rule.sibling.contains(where: { exists(join($0)) }) { continue }
            if rule.unlessSibling.contains(where: { exists(join($0)) }) { continue }
            if !rule.inside.isEmpty, !rule.inside.contains(where: { exists(relative + "/" + $0) }) { continue }
            return .ignore(rule.kind)
        }
        return nil
    }

    /// Keep only the outermost folders: anything inside an ignored folder moves with it.
    static func outermost(_ paths: [String]) -> [String] {
        var kept: [String] = []
        for p in Set(paths).sorted() where !kept.contains(where: { p.hasPrefix($0 + "/") }) { kept.append(p) }
        return kept
    }
}

/// Rewrites relative links that leave a moved folder, so they keep pointing at the same place.
enum JuiceIgnoreLinks {
    static func normalize(_ path: String) -> String {
        var out: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(part)
        }
        return "/" + out.joined(separator: "/")
    }

    /// `linkPath` is relative to the moved folder; `logical` is where that folder appears on the drive.
    /// Returns the absolute target to use instead, or nil when the link stays inside the folder or is absolute.
    static func rewrite(target: String, linkPath: String, logical: String) -> String? {
        guard !target.hasPrefix("/") else { return nil }
        let dir = (linkPath as NSString).deletingLastPathComponent
        let resolved = normalize(logical + "/" + (dir.isEmpty ? "" : dir + "/") + target)
        return resolved == logical || resolved.hasPrefix(logical + "/") ? nil : resolved
    }
}
