import Foundation

/// Synthetic samples only: never requests notification permission or delivers a notification.
enum BatchCheck {
    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    static func sample(put: Double = 0, pending: Double = 0, uptime: Double = 100) -> Snapshot {
        var sample = Snapshot()
        sample.reachable = true
        sample.measured = [.put, .get, .blocks, .stagedBytes, .uploading]
        sample.processStart = 1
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
        print("Batch receipts: observed PUT bytes, active duration, expiry, reset and missing-sample checks passed")
    }
}
