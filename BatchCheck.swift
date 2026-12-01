import Foundation

/// Synthetic samples only: never requests notification permission or delivers a notification.
enum BatchCheck {
    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    static func sample(put: Double = 0, pending: Double = 0, uptime: Double = 100) -> Snapshot {
        var sample = Snapshot()
        sample.reachable = true
        sample.measured = [.put, .get, .blocks, .stagedBytes, .uploading]
        sample.processStart = 1
        sample.stagingWrites = 0
        sample.stagingWriters = 0
        sample.putBytes = put
        sample.stagingBytes = pending
        sample.stagingBlocks = pending > 0 ? 1 : 0
        sample.uptime = uptime
        sample.s3Meter = S3Meter()
        sample.s3Meter?.processStart = 1
        return sample
    }

    static func finished(at base: Date = epoch) -> UploadBatch {
        var batch = UploadBatch()
        batch.observe(sample(pending: 1_000), at: base)
        batch.observe(sample(put: 1_000), at: base.addingTimeInterval(2))
        for second in [4.0, 6, 8] {
            batch.observe(sample(put: 1_000), at: base.addingTimeInterval(second))
        }
        return batch
    }

    static func stable() -> UploadBatch {
        var batch = UploadBatch()
        for index in 0...5 {
            batch.observe(sample(put: Double(index) * 1_000_000, pending: Double(20 - index) * 1_000_000),
                          at: epoch.addingTimeInterval(Double(index * 2)))
        }
        return batch
    }

    static func checkETA() {
        var batch = stable()
        precondition(batch.eta == 30, "A stable draining queue must expose ETA")
        var writing = sample(put: 6_000_000, pending: 14_000_000)
        writing.stagingWrites = 1
        batch.observe(writing, at: epoch.addingTimeInterval(12))
        precondition(batch.eta == nil, "New writes must hide ETA")
        batch = stable()
        batch.observe(sample(put: 8_000_000, pending: 12_000_000), at: epoch.addingTimeInterval(12))
        precondition(batch.eta == nil, "Unstable throughput must hide ETA")
        batch = stable()
        batch.observe(nil, at: epoch.addingTimeInterval(12))
        precondition(batch.eta == nil, "Missing metrics must hide ETA")
    }

    static func checkMissingPut() {
        var batch = stable()
        batch.armNotification()
        var absent = sample(pending: 14_000_000)
        absent.measured.remove(.put)
        batch.observe(absent, at: epoch.addingTimeInterval(12))
        precondition(batch.done == 0 && batch.eta == nil)
        precondition(batch.notifyArmed, "Absent PUT must not look like a counter reset")
        batch.observe(sample(put: 500_000_000, pending: 13_000_000), at: epoch.addingTimeInterval(14))
        precondition(batch.done == 0 && batch.eta == nil, "Reappearing PUT must establish a new baseline")
        batch.observe(sample(put: 501_000_000), at: epoch.addingTimeInterval(16))
        precondition(batch.done == 1_000_000, "Only adjacent measured deltas belong to the batch")
        for second in [18.0, 20, 22] {
            batch.observe(sample(put: 501_000_000), at: epoch.addingTimeInterval(second))
        }
        precondition(batch.receipt?.sentBytes == 1_000_000, "Receipt must exclude the full-session counter")
    }

    static func checkNotifications() {
        var batch = UploadBatch()
        batch.observe(sample(pending: 1_000), at: epoch)
        batch.armNotification()
        precondition(batch.notifyArmed)
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(2)))
        batch.observe(nil, at: epoch.addingTimeInterval(4))
        precondition(batch.notifyArmed, "A transient failure must retain the explicit request")
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(6)))
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(8)))
        var writing = sample(put: 1_000)
        writing.stagingWriters = 1
        precondition(!batch.observe(writing, at: epoch.addingTimeInterval(10)), "Local writers must reset empty evidence")
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(12)))
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(14)))
        precondition(batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(16)))
        precondition(!batch.notifyArmed, "Completion must disarm the one-shot notification")
        precondition(!batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(18)))
        batch.observe(sample(put: 1_000, pending: 1_000), at: epoch.addingTimeInterval(20))
        batch.armNotification()
        var restarted = sample()
        restarted.processStart = 2
        precondition(!batch.observe(restarted, at: epoch.addingTimeInterval(22)))
        precondition(!batch.notifyArmed, "Restart must cancel the explicit request")
        print("Upload ETA and queue notification state checks passed; no notification API invoked")
    }

    static func run() {
        var batch = finished()
        precondition(batch.receipt?.sentBytes == 1_000, "Receipt must use PUT deltas")
        precondition(batch.receipt?.duration == 2, "Empty confirmation polls must not inflate duration")
        precondition(batch.total == 0 && batch.done == 0, "Receipt must survive batch reset")
        batch.observe(sample(put: 1_000), at: epoch.addingTimeInterval(40))
        precondition(batch.receipt == nil, "Receipt must expire")
        batch.observe(sample(put: 1_000, pending: 900), at: epoch.addingTimeInterval(42))
        batch.observe(sample(put: 10, pending: 100, uptime: 1), at: epoch.addingTimeInterval(44))
        precondition(batch.done == 0, "Restarted counters must not enter the previous batch")
        batch.observe(nil, at: epoch.addingTimeInterval(46))
        for second in [48.0, 50, 52] {
            batch.observe(sample(put: 10), at: epoch.addingTimeInterval(second))
        }
        precondition(batch.receipt == nil, "A missing sample must not manufacture a completion receipt")
        precondition(batchDuration(12) == "12 s")
        let receipt = finished().receipt!
        precondition(receipt.completedAt == epoch.addingTimeInterval(2))
        precondition(receipt.visible(at: epoch.addingTimeInterval(31)))
        precondition(!receipt.visible(at: epoch.addingTimeInterval(32)))
        precondition(receipt.detail(at: epoch.addingTimeInterval(20)).contains("uploaded in 2 s · 18 s ago"))
        checkMissingPut()
        checkETA()
        checkNotifications()
        print("Batch receipts: observed PUT bytes, active duration, expiry, reset and missing-sample checks passed")
    }
}
