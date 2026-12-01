import Foundation

/// Headless entry point. Never constructs a Monitor, starts watchers, or publishes status.
func checkBadgeStatus() throws {
    let settings = MountSettings.load()
    let reader = try BadgeReader(settings: settings)
    var activity = BadgeActivity()
    let initial = try reader.read()
    activity.update(initial, staged: reader.stagedKeys, now: Date())
    Thread.sleep(forTimeInterval: 1)
    let blocks = try reader.read()
    var gauge: Double?
    if let url = URL(string: "http://\(settings.get("metrics"))/metrics") {
        let signal = DispatchSemaphore(value: 0)
        final class Response: @unchecked Sendable { var value: Double? }
        let response = Response()
        let request = URLRequest(url: url, timeoutInterval: 2)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        session.dataTask(with: request) { data, reply, _ in
            defer { signal.signal() }
            guard (reply as? HTTPURLResponse)?.statusCode == 200,
                  let data, let text = String(data: data, encoding: .utf8) else { return }
            response.value = parseMetrics(text).uploading
        }.resume()
        signal.wait()
        gauge = response.value
    }
    activity.active = (gauge ?? 0) > 0
    activity.update(blocks, staged: reader.stagedKeys, now: Date())
    let states = activity.states(now: Date(), mountActivity: settings.get("subdir").isEmpty)
    print("Read-only SQLite metadata and local staging: \(reader.stagedBlockCount) blocks, \(reader.unresolvedSliceCount) unresolved slices")
    print("Live uploads: \(gauge.map { String(Int($0)) } ?? "unavailable")")
    for state in [BadgeState.pending, .uploading] {
        let paths = states.keys.filter { states[$0] == state }.sorted()
        let fileCount = paths.filter { blocks[$0] != nil }.count
        print("\(state.rawValue): \(paths.count) paths (\(fileCount) files, \(paths.count - fileCount) folders)")
        for path in paths.filter({ blocks[$0] != nil }).prefix(5) { print("  \(path.debugDescription)") }
        if fileCount == 0, let folder = paths.first { print("  \(folder.isEmpty ? "(mount root)" : folder.debugDescription)") }
    }
}
