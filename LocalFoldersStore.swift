import Foundation
import Darwin

enum LocalFolderKind: String, CaseIterable, Identifiable, Codable {
    case nodeModules = "node_modules", dotVenv = ".venv", venv, target, next = ".next", turbo = ".turbo"
    case pycache = "__pycache__", pytest = ".pytest_cache", derived = "DerivedData", build = ".build", dist
    var id: String { rawValue }
    var exclusion: String? {
        switch self {
        case .nodeModules: return "npm ci can replace the link and upload the new installation. pnpm and workspace packages may also depend on links to their store or workspace."
        case .dotVenv, .venv: return "Python environments embed absolute interpreter paths. Create the environment on this Mac and select it in your tool."
        default: return nil
        }
    }
}

struct LocalFolderRecord: Codable, Identifiable {
    let id: String
    let project: String
    let kind: LocalFolderKind
    let local: String
    let recovery: String
    var phase: String
    var original: LocalFoldersFiles.Identity?
    var restoredCopy: LocalFoldersFiles.Identity?
    var message: String?
    var updated = Date()
    var source: String { project + "/" + kind.rawValue }
}
struct LocalFolderRow: Identifiable {
    let kind: LocalFolderKind
    let status: String
    let size: UInt64?
    let managed: Bool
    var id: String { kind.rawValue }
}

/// One journal per operation survives crashes, copies and failed reversals. No data cleanup is automatic.
struct LocalFoldersStore {
    typealias Files = LocalFoldersFiles
    let root: String
    let mount: String
    init(root: String = NSHomeDirectory() + "/Library/Application Support/JuiceBar/LocalFolders",
         mount: String = MountSettings.load().mountPoint) {
        self.root = URL(fileURLWithPath: root).standardizedFileURL.path
        self.mount = URL(fileURLWithPath: mount).standardizedFileURL.path
    }
    func validateProject(_ input: String) throws -> String {
        let project = URL(fileURLWithPath: input).standardizedFileURL.path
        _ = try DriveCommand.checkedPath(project, mount: mount)
        try Files.directory(project)
        return project
    }
    private func prepareRoot() throws {
        guard !Files.inside(root, mount), root != mount,
              URL(fileURLWithPath: root).resolvingSymlinksInPath().path == root else {
            try Files.fail("Local storage must be a real folder outside JuiceFS.")
        }
        try Files.fm.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Files.directory(root)
        var disk = statfs()
        guard statfs(root, &disk) == 0 else { try Files.fail("Cannot identify local storage volume.") }
        let type = withUnsafeBytes(of: disk.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard type == "apfs" || type == "hfs" else { try Files.fail("Local folders require an APFS or HFS disk.") }
    }
    func records() throws -> [LocalFolderRecord] {
        guard Files.exists(root) else { return [] }
        try Files.directory(root)
        return try Files.fm.contentsOfDirectory(atPath: root).filter { $0.hasSuffix(".json") }.map {
            let url = URL(fileURLWithPath: root + "/" + $0)
            guard !Files.isLink(url.path) else { try Files.fail("A recovery journal is a symbolic link.") }
            return try JSONDecoder().decode(LocalFolderRecord.self, from: Data(contentsOf: url))
        }
    }
    private func save(_ record: LocalFolderRecord) throws {
        var record = record; record.updated = Date()
        try JSONEncoder().encode(record).write(to: URL(fileURLWithPath: root + "/" + record.id + ".json"), options: .atomic)
    }
    private func validate(_ r: LocalFolderRecord, project: String) throws {
        guard UUID(uuidString: r.id) != nil, r.project == project,
              r.local == root + "/" + r.id,
              r.recovery == project + "/.juicebar-recovery-" + r.id + "-" + r.kind.rawValue else {
            try Files.fail("Journal does not belong to this exact project. Review recovery files.")
        }
        try Files.directory(r.local)
    }
    private func ownsLink(_ r: LocalFolderRecord, project: String) throws -> Bool {
        try validate(r, project: project)
        guard Files.isLink(r.source) else { return false }
        return try Files.fm.destinationOfSymbolicLink(atPath: r.source) == r.local
    }
    func scan(_ input: String) throws -> [LocalFolderRow] {
        let project = try validateProject(input)
        let saved = try records()
        return try LocalFolderKind.allCases.map { kind in
            let source = project + "/" + kind.rawValue
            if Files.isLink(source) {
                if let r = saved.last(where: { $0.project == project && $0.kind == kind && $0.phase == "local" }),
                   try ownsLink(r, project: project) {
                    return LocalFolderRow(kind: kind, status: "On this Mac", size: try Files.size(r.local), managed: true)
                }
                return LocalFolderRow(kind: kind, status: "Existing link · left unchanged", size: nil, managed: false)
            }
            if Files.exists(source) {
                try Files.directory(source)
                return LocalFolderRow(kind: kind, status: "On JuiceFS", size: try Files.size(source), managed: false)
            }
            return LocalFolderRow(kind: kind, status: "Not created", size: nil, managed: false)
        }
    }
    func makeLocal(_ input: String, kind: LocalFolderKind) throws {
        let project = try validateProject(input)
        try prepareRoot()
        let lock = open(root + "/operation.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { try Files.fail("Could not open operation lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { try Files.fail("Another local-folder operation is running.") }
        defer { flock(lock, LOCK_UN) }
        if let exclusion = kind.exclusion { try Files.fail(exclusion) }
        let source = project + "/" + kind.rawValue
        guard !Files.isLink(source) else { try Files.fail("Existing links are never adopted or redirected, including links copied from another project.") }
        guard !(try records()).contains(where: { $0.project == project && $0.kind == kind && $0.phase != "restored" }) else {
            try Files.fail("This folder has an existing journal. Open recovery files before starting another operation.")
        }
        let existing = Files.exists(source)
        if existing { try Files.directory(source) }
        let id = UUID().uuidString
        var r = LocalFolderRecord(id: id, project: project, kind: kind, local: root + "/" + id,
            recovery: project + "/.juicebar-recovery-" + id + "-" + kind.rawValue, phase: "planned")
        r.original = Files.identity(source)
        try save(r)
        do {
            if let original = r.original {
                r.phase = "copying-local"; try save(r)
                try Files.copyVerified(source, r.local)
                _ = try validateProject(project)
                try Files.link(r.local, at: r.recovery)
                guard let link = Files.identity(r.recovery) else { try Files.fail("The staged link is unavailable.") }
                r.phase = "publishing-link"; try save(r)
                try Files.exchange(source, r.recovery, expecting: original, and: link)
            } else {
                try Files.fm.createDirectory(atPath: r.local, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                _ = try validateProject(project)
                try Files.link(r.local, at: source)
            }
            guard try ownsLink(r, project: project) else { try Files.fail("The installed link changed. Check recovery files.") }
            r.phase = "local"; try save(r)
        } catch {
            r.message = error.localizedDescription
            r.phase = Files.identity(source) == r.original ? "restored" : "needs-review"
            try? save(r)
            throw error
        }
    }
    /// Reconcile an interrupted operation only when ownership and the recoverable state are unambiguous.
    func recover(_ input: String, id: String) throws {
        let project = try validateProject(input)
        try prepareRoot()
        let lock = open(root + "/operation.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { try Files.fail("Could not open operation lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { try Files.fail("Another local-folder operation is running.") }
        defer { flock(lock, LOCK_UN) }
        guard var r = try records().first(where: { $0.id == id && $0.project == project }),
              UUID(uuidString: r.id) != nil, r.local == root + "/" + r.id,
              r.recovery == project + "/.juicebar-recovery-" + r.id + "-" + r.kind.rawValue else {
            try Files.fail("Recovery journal does not belong to this project.")
        }
        if Files.isLink(r.source), try ownsLink(r, project: project) {
            r.phase = "local"
            r.message = "Recovered the existing project-owned link. Other copies were retained. " + (r.message ?? "")
        } else if Files.identity(r.source) == r.original ||
                    (r.restoredCopy != nil && Files.identity(r.source) == r.restoredCopy) {
            r.phase = "restored"
            r.message = "Project contents are in place. Other copies were retained. " + (r.message ?? "")
        } else {
            try Files.fail("Recovery needs manual review: original path \(r.source), local copy \(r.local), retained original \(r.recovery). Nothing was overwritten.")
        }
        try save(r)
    }
    func bringBack(_ input: String, kind: LocalFolderKind) throws {
        let project = try validateProject(input)
        try prepareRoot()
        let lock = open(root + "/operation.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { try Files.fail("Could not open operation lock.") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { try Files.fail("Another local-folder operation is running.") }
        defer { flock(lock, LOCK_UN) }
        guard var r = try records().last(where: { $0.project == project && $0.kind == kind && $0.phase == "local" }),
              try ownsLink(r, project: project) else { try Files.fail("Only a link created for this exact project can be brought back.") }
        let staging = project + "/.juicebar-restore-" + UUID().uuidString
        guard let link = Files.identity(r.source) else { try Files.fail("Local link disappeared.") }
        r.message = "Restore staging: \(staging). After publication the old link is at the staging path. Local contents: \(r.local)."
        r.phase = "copying-back"; try save(r)
        do {
            try Files.copyVerified(r.local, staging)
            _ = try validateProject(project)
            guard try ownsLink(r, project: project) else { try Files.fail("Project link changed during the copy.") }
            guard let copied = Files.identity(staging) else { try Files.fail("The verified copy disappeared.") }
            r.restoredCopy = copied
            r.phase = "replacing-link"; try save(r)
            try Files.exchange(staging, r.source, expecting: copied, and: link)
            r.phase = "restored"; try save(r)
        } catch {
            r.phase = "needs-review"; r.message = (r.message ?? "") + " " + error.localizedDescription; try? save(r)
            throw error
        }
    }
}
