import Foundation
import Darwin

/// CLI work is restricted to an explicitly selected subtree. Nothing enumerates the volume root.
enum OfflineWork {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    struct Coverage: Sendable {
        let total: Double
        let cached: Double
        let percent: Double
        var missing: Double { max(0, total - cached) }
    }
    struct Budget: Sendable {
        let capacity: Double
        let free: Double
        let used: Double
        var headroom: Double { max(0, min(capacity - used, free)) }
    }

    static func folder(_ path: String, settings: MountSettings) throws -> String {
        let root = try BadgeMetadata.lexicalPath(settings.mountPoint)
        guard root != "/", settings.exists, Monitor.inMountTable(root) else {
            throw Failure("The configured JuiceFS drive is not mounted.")
        }
        let lexical = try BadgeMetadata.lexicalPath(path)
        guard lexical.hasPrefix(root + "/") else {
            throw Failure("Choose a project folder inside the mounted drive, not the entire drive.")
        }
        let resolved = URL(fileURLWithPath: lexical).resolvingSymlinksInPath().path
        guard lexical.split(separator: "/").dropFirst(root.split(separator: "/").count).first != ".trash" else {
            throw Failure("Choose a project folder outside JuiceFS trash.")
        }
        guard resolved == lexical, resolved.hasPrefix(root + "/"), !resolved.contains("\n"), !resolved.contains("\r") else {
            throw Failure("The project folder resolves outside this drive or has an unsupported name.")
        }
        var info = stat()
        guard lstat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw Failure("The pinned folder is missing or is no longer a folder.")
        }
        // A nested local mount must not be handed to the JuiceFS controller.
        var fs = statfs()
        guard statfs(resolved, &fs) == 0 else { throw Failure("Cannot inspect the project folder.") }
        let mountedAt = withUnsafeBytes(of: fs.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        let device = withUnsafeBytes(of: fs.f_mntfromname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard mountedAt == root, device.hasPrefix("JuiceFS:") else {
            throw Failure("The project folder does not belong to the configured JuiceFS mount.")
        }
        return resolved
    }

    /// The CLI reports humanized byte counts; round estimates up slightly when budgeting.
    static func coverage(_ output: String) throws -> Coverage {
        let pattern = #"([0-9.]+)\s*(B|KiB|MiB|GiB|TiB|PiB) of ([0-9.]+)\s*(B|KiB|MiB|GiB|TiB|PiB) \(([0-9.]+)%\) cached"#
        let regex = try NSRegularExpression(pattern: pattern)
        guard let match = regex.matches(in: output, range: NSRange(output.startIndex..., in: output)).last else {
            throw Failure("JuiceFS did not report cache coverage. Check the mount log and installed JuiceFS version.")
        }
        func value(_ index: Int) -> String {
            Range(match.range(at: index), in: output).map { String(output[$0]) } ?? ""
        }
        func amount(_ number: String, _ unit: String) -> Double {
            let power = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"].firstIndex(of: unit) ?? 0
            return (Double(number) ?? 0) * pow(1024, Double(power))
        }
        return Coverage(total: amount(value(3), value(4)), cached: amount(value(1), value(2)),
                        percent: Double(value(5)) ?? 0)
    }

    static func check(_ path: String, settings: MountSettings) throws -> Coverage {
        let validated = try folder(path, settings: settings)
        return try coverage(command(["warmup", "--check", validated], binary: settings.binary))
    }

    /// Uses only the configured loopback metrics and local cache disk's capacity, never a cache crawl.
    static func budget(settings: MountSettings) async throws -> Budget {
        let configured = settings.get("cache-dir")
        let cache = configured.isEmpty ? "~/.juicefs/cache" : configured
        guard cache != "memory", !cache.contains(":"), !cache.contains(","),
              let size = Double(settings.get("cache-size")), size.isFinite, size > 0 else {
            throw Failure("Offline projects need one disk cache with a positive cache size.")
        }
        let root = try BadgeMetadata.lexicalPath(settings.mountPoint)
        let local = try BadgeMetadata.localPath(cache, outside: root)
        var existing = local
        while !FileManager.default.fileExists(atPath: existing), existing != "/" {
            existing = (existing as NSString).deletingLastPathComponent
        }
        var fs = statfs()
        guard statfs(existing, &fs) == 0 else { throw Failure("Cannot read the cache disk's free space.") }
        let capacity = Double(fs.f_blocks) * Double(fs.f_bsize)
        guard let reserve = Double(settings.get("free-space-ratio")), reserve.isFinite, (0...1).contains(reserve) else {
            throw Failure("The cache disk reserve is invalid.")
        }
        let available = max(0, Double(fs.f_bavail) * Double(fs.f_bsize) - capacity * reserve)
        guard let url = URL(string: "http://" + settings.get("metrics") + "/metrics"),
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "") else {
            throw Failure("Cache headroom needs the mount's local metrics address.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let text = String(data: data, encoding: .utf8), text.contains("juicefs_blockcache_bytes") else {
            throw Failure("Cache usage is unavailable. Reconnect the drive before warming projects.")
        }
        let used = parseMetrics(text).cacheBytes
        guard used.isFinite, used >= 0, (size * 1_048_576).isFinite else {
            throw Failure("The mount reported invalid cache usage.")
        }
        return Budget(capacity: size * 1_048_576, free: available, used: used)
    }

    /// A shared pipe is drained while the process runs; output is bounded and hangs time out.
    static func command(_ arguments: [String], binary: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1800, execute: timeout)
        defer { timeout.cancel() }
        var output = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            output.append(chunk)
            if output.count > 65_536 { output = Data(output.suffix(65_536)) }
        }
        process.waitUntilExit()
        let text = String(decoding: output, as: UTF8.self)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let detail = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "No diagnostic output."
            throw Failure("JuiceFS cache operation failed: " + String(detail.suffix(400)))
        }
        return text
    }
}
