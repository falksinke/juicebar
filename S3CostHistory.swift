import Foundation

struct S3Usage: Codable, Equatable, Sendable {
    static let methods = ["PUT", "COPY", "POST", "LIST", "GET", "HEAD", "DELETE"]
    var requests: [String: Double] = [:]
    var getBytes = 0.0

    subscript(_ method: String) -> Double { requests[method, default: 0] }
    var writes: Double { self["PUT"] + self["COPY"] + self["POST"] + self["LIST"] }
    var reads: Double { self["GET"] + self["HEAD"] }
    var totalRequests: Double { requests.values.reduce(0, +) }

    func adding(_ other: Self, scale: Double = 1) -> Self {
        var result = self
        for (method, count) in other.requests {
            result.requests[method, default: 0] += count * scale
        }
        result.getBytes += other.getBytes * scale
        return result
    }

    func delta(from earlier: Self) -> Self? {
        let delta = adding(earlier, scale: -1)
        return delta.getBytes >= 0 && delta.requests.values.allSatisfy { $0 >= 0 } ? delta : nil
    }
}

struct S3Meter: Codable, Equatable, Sendable {
    var usage = S3Usage()
    var uptime: Double?
    var processStart: Double?
    var usedBytes: Double?
    var stagedBytes: Double?
    var backupSuccess: Date?
}

struct S3Storage: Codable, Sendable {
    var data = 0.0
    var trash = 0.0
    var backup = 0.0
    var bytes: Double { data + trash }

    func adding(_ other: Self, scale: Double = 1) -> Self {
        Self(data: data + other.data * scale, trash: trash + other.trash * scale,
             backup: backup + other.backup * scale)
    }
}

struct S3Charge: Codable, Sendable {
    var data = 0.0
    var trash = 0.0
    var backup = 0.0
    var write = 0.0
    var read = 0.0
    var transfer = 0.0
    var transferWithoutAllowance = 0.0
    var total: Double { data + trash + backup + write + read + transfer }
    var totalWithoutAllowance: Double { total - transfer + transferWithoutAllowance }

    func adding(_ other: Self) -> Self {
        var sum = self
        sum.data += other.data
        sum.trash += other.trash
        sum.backup += other.backup
        sum.write += other.write
        sum.read += other.read
        sum.transfer += other.transfer
        sum.transferWithoutAllowance += other.transferWithoutAllowance
        return sum
    }

    init() {}

    init(storage: S3Storage, fraction: Double, usage: S3Usage, priorGETBytes: Double, rates: S3CostRates) {
        func storageUSD(_ bytes: Double) -> Double {
            S3CostRates.charge(bytes / S3CostRates.gb, tiers: rates.storage) * fraction
        }
        data = storageUSD(storage.data)
        trash = max(0, storageUSD(storage.bytes) - data)
        backup = max(0, storageUSD(storage.bytes + storage.backup) - data - trash)
        write = usage.writes * rates.write
        read = usage.reads * rates.read
        let before = priorGETBytes / S3CostRates.gb
        let after = before + usage.getBytes / S3CostRates.gb
        func transferUSD(_ gb: Double) -> Double { S3CostRates.charge(gb, tiers: rates.transfer) }
        transfer = transferUSD(after - S3CostRates.freeGB) - transferUSD(before - S3CostRates.freeGB)
        transferWithoutAllowance = transferUSD(after) - transferUSD(before)
    }
}

enum S3Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    static let daySeconds = 86_400.0

    static func month(_ date: Date) -> DateInterval { utc.dateInterval(of: .month, for: date)! }
    static func day(_ date: Date) -> Date { utc.startOfDay(for: date) }
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle().year().month().day())
    }
}

struct S3CostDay: Codable, Identifiable, Sendable {
    var id: Date { start }
    let start: Date
    let rates: S3CostRates
    var endStorage: S3Storage?
    var endDataObjects: Int64?
    var filesystemUsedBytes: Double?
    var inventoryAt: Date?
    var storageSeconds = 0.0
    var byteSeconds = S3Storage()
    var usageSeconds = 0.0
    var usage = S3Usage()
    var charge = S3Charge()

    var averageStorage: S3Storage {
        storageSeconds > 0 ? S3Storage().adding(byteSeconds, scale: 1 / storageSeconds) : S3Storage()
    }

    mutating func price(priorGETBytes: Double) {
        charge = S3Charge(storage: averageStorage, fraction: storageSeconds / S3Calendar.month(start).duration,
                          usage: usage, priorGETBytes: priorGETBytes, rates: rates)
    }
}

struct S3CostHistory: Codable, Sendable {
    struct MeterSample: Codable, Sendable {
        let at: Date
        let meter: S3Meter
    }

    var days: [S3CostDay] = []
    private(set) var inventory: S3CostInventory?
    private(set) var inventoryAt: Date?
    private var lastMeter: MeterSample?
    private var storageThrough: Date?

    mutating func record(at now: Date, meter: S3Meter?, fresh: S3CostInventory?, rates: S3CostRates) {
        if let latest = fresh, let inventory, latest.formatID != inventory.formatID { self = Self() }
        var records = Dictionary(days.map { ($0.start, $0) }, uniquingKeysWith: { _, latest in latest })
        func eachDay(from start: Date, until end: Date, _ update: (inout S3CostDay, Double, Date) -> Void) {
            var time = start
            while time < end {
                let key = S3Calendar.day(time)
                let stop = min(end, key.addingTimeInterval(S3Calendar.daySeconds))
                var day = records[key] ?? S3CostDay(start: key, rates: rates)
                update(&day, stop.timeIntervalSince(time), stop)
                records[key] = day
                time = stop
            }
        }

        let today = S3Calendar.day(now)
        // Keep 13+ months, starting on a month boundary so no retained month loses its transfer allowance.
        let cutoff = S3Calendar.utc.date(byAdding: .month, value: -13, to: S3Calendar.month(now).start)!
        if let value = inventory ?? fresh {
            let initial = value.born.map { max($0, S3Calendar.month(now).start) } ?? today
            let from = max(cutoff, storageThrough ?? initial)
            eachDay(from: from, until: now) { day, seconds, stop in
                let stored = value.storage(at: stop.addingTimeInterval(-seconds / 2))
                day.byteSeconds = day.byteSeconds.adding(stored, scale: seconds)
                day.storageSeconds += seconds
                day.endStorage = value.storage(at: stop)
                day.endDataObjects = value.dataObjects
                day.filesystemUsedBytes = value.usedBytes
            }
            storageThrough = max(now, storageThrough ?? now)
        }
        if let fresh, inventoryAt.map({ now >= $0 }) ?? true {
            inventory = fresh
            inventoryAt = now
            var day = records[today] ?? S3CostDay(start: today, rates: rates)
            day.endStorage = fresh.storage(at: now)
            day.endDataObjects = fresh.dataObjects
            day.filesystemUsedBytes = fresh.usedBytes
            day.inventoryAt = now
            records[today] = day
        }

        if let meter, let uptime = meter.uptime, uptime > 0,
           lastMeter.map({ now > $0.at }) ?? true {
            let mountStart = now.addingTimeInterval(-uptime)
            var start = max(mountStart, lastMeter?.at ?? mountStart)
            var usage = meter.usage
            var duration = uptime
            if let previous = lastMeter {
                let elapsed = now.timeIntervalSince(previous.at)
                let sameProcess: Bool
                if let before = previous.meter.processStart, let after = meter.processStart {
                    sameProcess = before == after
                } else {
                    sameProcess = abs((uptime - (previous.meter.uptime ?? 0)) - elapsed) < 5
                }
                if sameProcess {
                    start = previous.at
                    duration = elapsed
                    // A counter discontinuity within this process leaves a gap.
                    if let delta = meter.usage.delta(from: previous.meter.usage) {
                        usage = delta
                    } else {
                        duration = 0
                    }
                }
            }
            if duration > 0 {
                let lookback = now.addingTimeInterval(-30 * S3Calendar.daySeconds)
                eachDay(from: max(start, lookback), until: now) { day, seconds, _ in
                    day.usage = day.usage.adding(usage, scale: seconds / duration)
                    day.usageSeconds += seconds
                }
            }
            lastMeter = MeterSample(at: now, meter: meter)
        }

        days = records.values.filter { $0.start >= cutoff }.sorted { $0.start < $1.start }
        var month: Date?
        var transferred = 0.0
        for index in days.indices {
            let start = S3Calendar.month(days[index].start).start
            if start != month {
                month = start
                transferred = 0
            }
            days[index].price(priorGETBytes: transferred)
            transferred += days[index].usage.getBytes
        }
    }
}
