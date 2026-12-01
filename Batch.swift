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
    private(set) var eta: TimeInterval?
    private var rates: [Double] = []
    private(set) var notifyArmed = false
    private var armedMount: Snapshot?
    private var notificationEmptySamples = 0

    var canArm: Bool {
        guard let (sample, _) = previous else { return false }
        return sample.stagingBlocks > 0 || sample.uploading > 0 || sample.stagingBytes > 0 || (sample.stagingWriters ?? 0) > 0
    }

    mutating func armNotification() {
        guard canArm, let (sample, _) = previous else { return }
        notifyArmed = true
        armedMount = sample
        notificationEmptySamples = 0
    }

    mutating func cancelNotification() {
        notifyArmed = false
        armedMount = nil
        notificationEmptySamples = 0
    }

    @discardableResult
    mutating func observe(_ sample: Snapshot?, at now: Date) -> Bool {
        if let receipt, now.timeIntervalSince(receipt.completedAt) >= 30 { self.receipt = nil }
        guard let sample, sample.reachable, sample.queueSampleKnown else {
            reset()
            previous = nil
            notificationEmptySamples = 0
            return false
        }
        if let armedMount {
            let counterReset = sample.measured.contains(.put) && armedMount.measured.contains(.put)
                && sample.putBytes < armedMount.putBytes
            if !sample.sameMount(as: armedMount) || counterReset { cancelNotification() }
        }
        var delta = 0.0
        var intervalStart = now
        if let (prior, date) = previous {
            let elapsed = now.timeIntervalSince(date)
            let continuous = sample.sameMount(as: prior) && elapsed > 0 && elapsed <= 6
            if !continuous {
                reset()
                notificationEmptySamples = 0
            } else if sample.measured.contains(.put), prior.measured.contains(.put) {
                if sample.putBytes >= prior.putBytes {
                    delta = sample.putBytes - prior.putBytes
                    intervalStart = date
                } else {
                    reset()
                    cancelNotification()
                }
            } else {
                // An absent counter is unknown, never a zero baseline for a later full-session value.
                reset()
            }
        }
        updateETA(sample, prior: previous, at: now, delta: delta)
        previous = (sample, now)
        var notify = false
        if notifyArmed {
            let empty = sample.stagingBytes == 0 && sample.stagingBlocks == 0 && sample.uploading == 0 && sample.stagingWriters == 0
            notificationEmptySamples = empty ? notificationEmptySamples + 1 : 0
            if notificationEmptySamples >= 3 {
                notify = true
                cancelNotification()
            }
        }
        let pending = max(sample.stagingBytes, sample.uploading * 4_194_304)
        let active = pending > 0 || sample.stagingBlocks > 0 || (sample.stagingWriters ?? 0) > 0 || delta > 0
        if active {
            if startedAt == nil { startedAt = delta > 0 ? intervalStart : now }
            lastActiveAt = now
            receipt = nil
            emptySamples = 0
            done += delta
            total = done + pending
        } else if startedAt != nil {
            emptySamples += 1
            guard emptySamples >= 3 else { return notify }
            if done > 0, let start = startedAt, let end = lastActiveAt {
                receipt = BatchReceipt(sentBytes: done, duration: max(0, end.timeIntervalSince(start)), completedAt: end)
            }
            reset()
        }
        return notify
    }

    /// Five steady drain intervals, with no reported incoming writes, keep the estimate conservative.
    private mutating func updateETA(_ sample: Snapshot, prior: (Snapshot, Date)?, at now: Date, delta: Double) {
        eta = nil
        guard let (before, date) = prior,
              sample.measured.contains(.put), before.measured.contains(.put),
              sample.sameMount(as: before), now.timeIntervalSince(date) > 0,
              now.timeIntervalSince(date) <= 6, delta > 0,
              let writes = sample.stagingWrites, let previousWrites = before.stagingWrites,
              writes == previousWrites, sample.stagingWriters == 0,
              sample.errors == before.errors, sample.stagingBytes > 0,
              sample.stagingBytes <= before.stagingBytes else {
            rates.removeAll()
            return
        }
        let rate = delta / now.timeIntervalSince(date)
        rates.append(rate)
        if rates.count > 5 { rates.removeFirst() }
        guard rates.count == 5 else { return }
        let mean = rates.reduce(0, +) / Double(rates.count)
        guard let low = rates.min(), let high = rates.max(), low >= mean * 0.75, high <= mean * 1.25 else { return }
        eta = max(sample.stagingBytes, sample.uploading * 4_194_304) / mean
    }

    private mutating func reset() {
        done = 0
        total = 0
        startedAt = nil
        lastActiveAt = nil
        emptySamples = 0
        rates.removeAll()
        eta = nil
    }
}
