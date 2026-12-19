import Foundation

/// `--juice-ignore-test`: checks the rules and the file operations in a temporary folder that stands in
/// for the drive. Never touches the real mount or the real Application Support folder.
enum JuiceIgnoreCheck {
    static func run() {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "ok    " : "FAIL  ") + what)
            if !ok { failures += 1 }
        }

        // Rules
        let present: Set<String> = ["a/package.json", "b/package.json", "b/pnpm-lock.yaml", "r/Cargo.toml", "p/env/pyvenv.cfg"]
        let exists: (String) -> Bool = { present.contains($0) }
        var m = JuiceIgnoreMatcher()
        check(m.decision(for: "a/node_modules", exists: exists) == .ignore("Node packages"), "node_modules next to package.json")
        check(m.decision(for: "c/node_modules", exists: exists) == nil, "node_modules without package.json is left alone")
        check(m.decision(for: "b/node_modules", exists: exists) == nil, "pnpm project is left alone")
        check(m.decision(for: "r/target", exists: exists) == .ignore("Rust build output"), "target next to Cargo.toml")
        check(m.decision(for: "a/target", exists: exists) == nil, "target without Cargo.toml is left alone")
        check(m.decision(for: "p/env", exists: exists) == .ignore("Python environment"), "any folder with pyvenv.cfg")
        check(m.decision(for: ".trash/x/node_modules", exists: { _ in true }) == nil, "JuiceFS trash is never touched")
        m.files[""] = JuiceIgnoreMatcher.parse("# c\ndist\n!target\n")
        m.files["a"] = JuiceIgnoreMatcher.parse("/out/gen/\n!dist")
        check(m.decision(for: "x/dist", exists: exists) == .ignore("Listed in .juiceignore"), ".juiceignore name")
        check(m.decision(for: "r/target", exists: exists) == .keep, "! keeps a built-in kind")
        check(m.decision(for: "a/dist", exists: exists) == .keep, "deeper .juiceignore wins")
        check(m.decision(for: "a/out/gen", exists: exists) == .ignore("Listed in .juiceignore"), "anchored path")
        check(m.decision(for: "a/x/out/gen", exists: exists) == nil, "anchored path only at its place")
        check(m.names.contains("dist") && m.names.contains("gen"), "scan names include .juiceignore entries")
        check(JuiceIgnoreMatcher.copies("Node packages") && JuiceIgnoreMatcher.copies("Python environment"), "packages and environments are copied")
        check(!JuiceIgnoreMatcher.copies("Rust build output") && !JuiceIgnoreMatcher.copies("Python bytecode"), "existing build output is dropped")
        check(JuiceIgnoreMatcher.copies("Listed in .juiceignore"), ".juiceignore folders are copied")
        check(JuiceIgnoreMatcher.outermost(["a/node_modules", "a/node_modules/b/node_modules", "c"]) == ["a/node_modules", "c"], "outermost folders only")
        check(JuiceIgnoreLinks.rewrite(target: "../packages/a", linkPath: "a", logical: "/m/ws/node_modules") == "/m/ws/packages/a", "escaping link made absolute")
        check(JuiceIgnoreLinks.rewrite(target: "../.pnpm/x", linkPath: "@s/a", logical: "/m/node_modules") == nil, "internal link kept")
        check(JuiceIgnoreLinks.rewrite(target: "/usr/bin/python3", linkPath: "bin/python", logical: "/m/.venv") == nil, "absolute link kept")

        // File operations in a scratch folder
        let fm = FileManager.default
        let scratch = NSTemporaryDirectory() + "juiceignore-test-" + UUID().uuidString
        try? fm.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        // The temporary folder sits behind /var -> /private/var; local storage refuses linked paths.
        let base = URL(fileURLWithPath: scratch).resolvingSymlinksInPath().path
        let mount = base + "/drive", local = base + "/local"
        defer { try? fm.removeItem(atPath: base) }
        do {
            try fm.createDirectory(atPath: mount + "/ws/node_modules/x", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: mount + "/ws/packages/a", withIntermediateDirectories: true)
            try "{}".write(toFile: mount + "/ws/package.json", atomically: true, encoding: .utf8)
            try "module.exports = 1".write(toFile: mount + "/ws/node_modules/x/index.js", atomically: true, encoding: .utf8)
            try "a".write(toFile: mount + "/ws/packages/a/index.js", atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(atPath: mount + "/ws/node_modules/a", withDestinationPath: "../packages/a")
            let store = JuiceIgnoreStore(mount: mount, root: local)

            try store.moveOut("ws/node_modules")
            check(store.state("ws/node_modules") == .linked, "moved folder became a link")
            check((try? String(contentsOfFile: mount + "/ws/node_modules/x/index.js", encoding: .utf8)) == "module.exports = 1", "contents readable through the link")
            check((try? fm.destinationOfSymbolicLink(atPath: local + "/ws/node_modules/a")) == store.path("ws/packages/a"), "workspace link rewritten")
            check((try? String(contentsOfFile: mount + "/ws/node_modules/a/index.js", encoding: .utf8)) == "a", "workspace package reachable")
            JuiceIgnoreStore.deleter.sync {}  // drive copies are deleted in the background
            check(!(try fm.contentsOfDirectory(atPath: mount + "/ws")).contains { $0.hasPrefix(".juiceignore-") }, "no temporary names left")

            try fm.createDirectory(atPath: mount + "/r/target", withIntermediateDirectories: true)
            check(try store.swapEmpty("r/target"), "empty folder swapped at once")
            check(store.state("r/target") == .linked && JuiceIgnoreStore.isFolder(local + "/r/target"), "link points at an empty mirror")
            try "x".write(toFile: mount + "/r/target/new", atomically: true, encoding: .utf8)
            check(JuiceIgnoreStore.exists(local + "/r/target/new"), "writes through the link land on this Mac")

            try fm.createDirectory(atPath: mount + "/full/node_modules/y", withIntermediateDirectories: true)
            check(try store.swapEmpty("full/node_modules") == false && JuiceIgnoreStore.isFolder(mount + "/full/node_modules"), "filled folder is not swapped")

            try store.bringBack("ws/node_modules")
            check(store.state("ws/node_modules") == .folder, "Keep on JuiceFS restores a real folder")
            check(JuiceIgnoreStore.exists(mount + "/ws/node_modules/x/index.js"), "restored contents present")
            check(store.pruneOrphans(keeping: []) == 0 && JuiceIgnoreStore.exists(local + "/r/target"), "no pruning when the drive is not mounted")
        } catch {
            check(false, "file operations: " + error.localizedDescription)
        }

        print(failures == 0 ? "Juice ignore: all checks passed" : "Juice ignore: \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
