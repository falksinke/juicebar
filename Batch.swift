import Foundation

struct BatchReceipt: Equatable {
    let sentBytes: Double
    let duration: TimeInterval
    let completedAt: Date

    func visible(at now: Date) -> Bool {
        (0..<30).contains(now.timeIntervalSince(completedAt))
    }

    func detail(at now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(completedAt)))
        let recent = elapsed < 5 ? "just now" : "\(elapsed) s ago"
        return "\(bytes(sentBytes)) uploaded in \(batchDuration(duration)) · \(recent)"
    }
}

func batchDuration(_ interval: TimeInterval) -> String {
    let seconds = max(1, Int(interval.rounded()))
    if seconds < 60 { return "\(seconds) s" }
    if seconds < 3600 { return "\(seconds / 60) m \(seconds % 60) s" }
    return "\(seconds / 3600) h \(seconds % 3600 / 60) m"
}

/// Accounting is scoped to consecutive samples from one mount, never inferred from file sizes.
struct UploadBatch {
    private(set) var done = 0.0
    private(set) var total = 0.0
    private(set) var receipt: BatchReceipt?
    private var previous: (Snapshot, Date)?
    private var startedAt: Date?
    private var lastActiveAt: Date?
    private var emptySamples = 0

    mutating func observe(_ sample: Snapshot?, at now: Date) {
        if let receipt, now.timeIntervalSince(receipt.completedAt) >= 30 { self.receipt = nil }
        guard let sample, sample.reachable, sample.queueSampleKnown else {
            reset()
            previous = nil
            return
        }
        var delta = 0.0
        var intervalStart = now
        if let (prior, date) = previous {
            let elapsed = now.timeIntervalSince(date)
            if sample.sameMount(as: prior), sample.putBytes >= prior.putBytes,
               elapsed > 0, elapsed <= 6 {
                delta = sample.putBytes - prior.putBytes
                intervalStart = date
            } else {
                reset()
            }
        }
        previous = (sample, now)
        let pending = max(sample.stagingBytes, sample.uploading * 4_194_304)
        let active = pending > 0 || sample.stagingBlocks > 0 || delta > 0
        if active {
            if startedAt == nil { startedAt = delta > 0 ? intervalStart : now }
            lastActiveAt = now
            receipt = nil
            emptySamples = 0
            done += delta
            total = done + pending
        } else if startedAt != nil {
            emptySamples += 1
            guard emptySamples >= 3 else { return }
            if done > 0, let start = startedAt, let end = lastActiveAt {
                receipt = BatchReceipt(sentBytes: done, duration: max(0, end.timeIntervalSince(start)), completedAt: end)
            }
            reset()
        }
    }

    private mutating func reset() {
        done = 0
        total = 0
        startedAt = nil
        lastActiveAt = nil
        emptySamples = 0
    }
}
