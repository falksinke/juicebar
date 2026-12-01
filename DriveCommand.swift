import Foundation
import Darwin

struct DriveError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum DriveCommand {
    /// Require the configured JuiceFS device, with no symlink or traversal aliases.
    static func checkedPath(_ path: String, mount: String) throws -> String {
        guard mount != "/", path.hasPrefix(mount + "/"), !path.contains("\0"),
              let resolved = realpath(path, nil) else { throw DriveError("Choose an existing item on the mounted drive.") }
        defer { free(resolved) }
        let relative = path.dropFirst(mount.count + 1).split(separator: "/")
        guard String(cString: resolved) == path, relative.first != ".trash", !relative.contains(".git")
        else { throw DriveError("Choose an ordinary drive path without symlinks.") }
        var fs = statfs()
        guard statfs(path, &fs) == 0,
              withUnsafeBytes(of: fs.f_mntonname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == mount,
              withUnsafeBytes(of: fs.f_mntfromname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }).hasPrefix("JuiceFS:")
        else { throw DriveError("The configured JuiceFS drive is unavailable.") }
        return path
    }

    /// Synchronously drains the child's pipe. Call on a worker queue.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DriveError(String(output.suffix(900)).trimmingCharacters(in: .newlines).nonempty ?? "Command failed (\(process.terminationStatus)).")
        }
        return output
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}
