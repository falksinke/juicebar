import Foundation

/// Runs before SwiftUI startup. No Monitor, file watcher, index, notifications or persisted samples.
enum DriveStatus {
    private struct Sample {
        let metrics: Snapshot
        let tick: TimeInterval
    }

    private static func read(_ settings: MountSettings, session: URLSession) -> Sample? {
        guard let url = URL(string: "http://\(settings.get("metrics"))/metrics") else { return nil }
        final class Result: @unchecked Sendable { var sample: Sample? }
        let result = Result(), done = DispatchSemaphore(value: 0)
        session.dataTask(with: URLRequest(url: url, timeoutInterval: 2)) { data, response, _ in
            defer { done.signal() }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let data, let text = String(data: data, encoding: .utf8) else { return }
            let snapshot = parseMetrics(text, forMount: settings.mountPoint)
            if snapshot.reachable { result.sample = Sample(metrics: snapshot, tick: ProcessInfo.processInfo.systemUptime) }
        }.resume()
        done.wait()
        return result.sample
    }

    private static func backup(_ settings: MountSettings, metrics: Snapshot?) -> Date? {
        guard let metrics else { return nil }
        let now = Date().addingTimeInterval(60)
        var latest: Date?
        if metrics.lastBackup > 0 {
            let date = Date(timeIntervalSince1970: metrics.lastBackup)
            if date <= now { latest = date }
        }
        let plist = MountSettings.readPlist() ?? [:]
        let logs = Set(["StandardErrorPath", "StandardOutPath"].compactMap { plist[$0] as? String })
        for log in logs {
            guard let path = try? BadgeMetadata.localPath(log, outside: settings.mountPoint),
                  let date = BackupHistory.latest(in: path, settings: settings, maximumBytes: 524_288),
                  date <= now else { continue }
            latest = max(date, latest ?? date)
        }
        return latest
    }

    static func report(mounted: Bool?, current: Snapshot?, previous: Snapshot?, elapsed: Double, backup: Date?) -> [String: Any] {
        func rate(_ key: KeyPath<Snapshot, Double>, _ metric: Snapshot.Metric) -> Double? {
            guard let current, let previous, elapsed > 0, current.sameMount(as: previous),
                  current.measured.contains(metric), previous.measured.contains(metric) else { return nil }
            let delta = current[keyPath: key] - previous[keyPath: key]
            return delta >= 0 ? delta / elapsed : nil
        }
        let pending: Bool? = current.flatMap { s in
            if s.stagingBlocks > 0 || s.stagingBytes > 0 || s.uploading > 0 || (s.stagingWriters ?? 0) > 0 { return true }
            return s.queueSampleKnown ? false : nil
        }
        func json<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? NSNull() }
        return [
            "mounted": json(mounted), "reachable": current?.reachable == true,
            "uploadBytesPerSecond": json(rate(\.putBytes, .put)), "downloadBytesPerSecond": json(rate(\.getBytes, .get)),
            "stagingBytes": json(current.flatMap { $0.measured.contains(.stagedBytes) ? $0.stagingBytes : nil }),
            "stagingBlocks": json(current.flatMap { $0.measured.contains(.blocks) ? $0.stagingBlocks : nil }),
            "pendingUploads": json(pending), "lastMetadataBackup": json(backup.map(ISO8601DateFormatter().string)),
            "errorsInSession": json(current?.sessionErrors)
        ]
    }

    static func run() throws {
        let settings = MountSettings.load()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let first = read(settings, session: session)
        var second: Sample?
        if first != nil {
            Thread.sleep(forTimeInterval: 0.5)
            second = read(settings, session: session)
        }
        let status = report(mounted: Monitor.mountTableStatus(settings.mountPoint), current: second?.metrics,
                            previous: first?.metrics, elapsed: (second?.tick ?? 0) - (first?.tick ?? 0),
                            backup: backup(settings, metrics: second?.metrics))
        var data = try JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])
        data.append(10)
        FileHandle.standardOutput.write(data)
    }
}
