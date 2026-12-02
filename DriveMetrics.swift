import Foundation

// MARK: - Metrics

struct Snapshot: Equatable, Sendable {
    var reachable = false
    var putBytes = 0.0
    var getBytes = 0.0
    var uploading = 0.0
    var stagingBlocks = 0.0
    var stagingBytes = 0.0
    var errors = 0.0
    var cacheBytes = 0.0
    var lastBackup = 0.0
    var usedSpace = 0.0
    /// Files created on the mount (FUSE create + mknod), for files per second.
    var creates = 0.0
    var uptime = 0.0
    var version = ""
    var s3Meter: S3Meter?
    var processStart: Double?
    var measuredUptime: Double?
    enum Metric: Hashable, Sendable {
        case put, get, blocks, stagedBytes, uploading, objectErrors, stagingErrors
    }
    var measured = Set<Metric>()
    var stagingWrites: Double?
    var stagingWriters: Double?
    var queueSampleKnown: Bool { measured.isSuperset(of: [.blocks, .stagedBytes, .uploading]) }
    var sessionErrors: Double? {
        measured.isSuperset(of: [.objectErrors, .stagingErrors]) ? errors : nil
    }
    func sameMount(as previous: Snapshot) -> Bool {
        guard reachable, previous.reachable else { return false }
        if let a = previous.processStart, let b = processStart { return a == b }
        guard let a = previous.measuredUptime, let b = measuredUptime else { return false }
        return b >= a
    }

    func hasNewErrors(since previous: Snapshot?) -> Bool {
        guard let previous, sameMount(as: previous),
              let earlier = previous.sessionErrors, let current = sessionErrors else { return false }
        return current > earlier
    }
}

func parseMetrics(_ text: String, forMount path: String? = nil) -> Snapshot {
    var s = Snapshot()

    for line in text.split(separator: "\n") {
        if line.hasPrefix("#") { continue }
        guard let space = line.lastIndex(of: " ") else { continue }
        let head = line[line.startIndex..<space]
        guard let value = Double(line[line.index(after: space)...]) else { continue }
        guard value.isFinite, value >= 0 else { continue }
        if let path, !head.contains("mp=\"" + path + "\"") { continue }
        let name = head.split(separator: "{", maxSplits: 1).first.map(String.init) ?? String(head)
        if s.version.isEmpty, let r = head.range(of: "juicefs_version=\"") {
            let rest = head[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") { s.version = String(rest[..<end]) }
        }
        if name.hasPrefix("juicefs_") { s.reachable = true }
        if head.contains("vol_name=\"myspace\"") {
            if s.s3Meter == nil { s.s3Meter = S3Meter() }
            switch name {
            case "juicefs_uptime": s.s3Meter?.uptime = value
            case "juicefs_process_start_time_seconds": s.s3Meter?.processStart = value
            case "juicefs_used_space": s.s3Meter?.usedBytes = value
            case "juicefs_staging_block_bytes": s.s3Meter?.stagedBytes = value
            case "juicefs_last_successful_backup" where value > 0:
                s.s3Meter?.backupSuccess = Date(timeIntervalSince1970: value)
            case "juicefs_object_request_durations_histogram_seconds_count":
                for method in S3Usage.methods where head.contains("method=\"\(method)\"") {
                    s.s3Meter?.usage.requests[method, default: 0] += value
                }
            case "juicefs_object_request_data_bytes" where head.contains("method=\"GET\""):
                s.s3Meter?.usage.getBytes += value
            default: break
            }
        }
        switch name {
        case "juicefs_object_request_data_bytes":
            if head.contains("method=\"PUT\"") { s.putBytes += value; s.measured.insert(.put) }
            if head.contains("method=\"GET\"") { s.getBytes += value; s.measured.insert(.get) }
        case "juicefs_object_request_uploading": s.uploading += value; s.measured.insert(.uploading)
        case "juicefs_staging_blocks": s.stagingBlocks += value; s.measured.insert(.blocks)
        case "juicefs_staging_block_bytes": s.stagingBytes += value; s.measured.insert(.stagedBytes)
        case "juicefs_staging_write_bytes": s.stagingWrites = value
        case "juicefs_staging_writing_blocks": s.stagingWriters = value
        case "juicefs_object_request_errors": s.errors += value; s.measured.insert(.objectErrors)
        case "juicefs_staging_block_errors": s.errors += value; s.measured.insert(.stagingErrors)
        case "juicefs_fuse_ops_total" where head.contains("method=\"create\"") || head.contains("method=\"mknod\""):
            s.creates += value
        case "juicefs_blockcache_bytes": s.cacheBytes = value
        case "juicefs_used_space": s.usedSpace = value
        case "juicefs_last_successful_backup": s.lastBackup = value
        case "juicefs_process_start_time_seconds": s.processStart = value
        case "juicefs_uptime": s.uptime = value; s.measuredUptime = value
        default: break
        }
    }
    return s
}
