import Foundation
import SwiftUI

struct S3CostMonth: Identifiable, Sendable {
    let interval: DateInterval
    var id: Date { interval.start }
    var endStorage: S3Storage?
    var usage = S3Usage()
    var charge = S3Charge()
    var usageSeconds = 0.0
    var storageSeconds = 0.0
}

struct S3CostLine: Identifiable, Sendable {
    let id: String
    let label: String
    let quantity: String
    let rate: String
    let usd: Double
}

struct S3CostReport: Sendable {
    let now: Date
    let rates: S3CostRates
    let inventory: S3CostInventory?
    let inventoryAt: Date?
    let warning: String?
    let days: [S3CostDay]
    let months: [S3CostMonth]
    let current: S3CostMonth
    let last: S3CostMonth?
    let projected: S3Charge?
    let projectedUsage: S3Usage?
    let coverageDays: Double
    /// Days in the last 30 left out of the projection pace because their requests were a one-off burst.
    let burstDays: Int
    let growthGBPerDay: Double?
    let threeMonths: S3Charge?
    let twelveMonths: S3Charge?
    let lines: [S3CostLine]

    init(now: Date, history: S3CostHistory, rates: S3CostRates, warning: String?) {
        self.now = now
        self.rates = rates
        self.warning = warning
        inventory = history.inventory
        inventoryAt = history.inventoryAt
        days = history.days

        var byMonth: [Date: S3CostMonth] = [:]
        for day in days {
            let period = S3Calendar.month(day.start)
            var month = byMonth[period.start] ?? S3CostMonth(interval: period)
            month.endStorage = day.endStorage ?? month.endStorage
            month.usage = month.usage.adding(day.usage)
            month.charge = month.charge.adding(day.charge)
            month.usageSeconds += day.usageSeconds
            month.storageSeconds += day.storageSeconds
            byMonth[period.start] = month
        }
        let period = S3Calendar.month(now)
        let thisMonth = byMonth[period.start] ?? S3CostMonth(interval: period)
        current = thisMonth
        months = byMonth.values.sorted { $0.id > $1.id }
        last = byMonth[S3Calendar.month(period.start.addingTimeInterval(-1)).start]

        let recent = days.filter { $0.start >= S3Calendar.day(now).addingTimeInterval(-29 * S3Calendar.daySeconds) }
        coverageDays = recent.reduce(0) { $0 + $1.usageSeconds } / S3Calendar.daySeconds
        // The pace used for projections: the last 7 days when they hold at least 3 days of uptime, else 30,
        // leaving out one-off bursts such as the initial migration, which would otherwise be extrapolated.
        let basis = Self.paceDays(recent, now: now, rates: rates)
        let measuredSeconds = basis.reduce(0) { $0 + $1.usageSeconds }
        let usage = basis.reduce(S3Usage()) { $0.adding($1.usage) }
        burstDays = recent.count - Self.withoutBursts(recent, rates: rates).count

        let inventoryDays = recent.filter { $0.inventoryAt != nil }
        if let first = inventoryDays.first, let last = inventoryDays.last,
           let firstAt = first.inventoryAt, let lastAt = last.inventoryAt,
           let from = first.endStorage, let to = last.endStorage,
           lastAt.timeIntervalSince(firstAt) >= 7 * S3Calendar.daySeconds {
            growthGBPerDay = (to.bytes - from.bytes) / S3CostRates.gb
                / (lastAt.timeIntervalSince(firstAt) / S3Calendar.daySeconds)
        } else {
            growthGBPerDay = nil
        }

        if let value = inventory, measuredSeconds > 0 {
            let secondsLeft = period.end.timeIntervalSince(now)
            let activeMonthStart = max(period.start, value.born ?? period.start)
            let unseenElapsed = max(0, now.timeIntervalSince(activeMonthStart) - thisMonth.usageSeconds)
            // Short windows are dominated by bursts (a migration uploads hundreds of thousands of files once),
            // so requests are only extrapolated once there are 3 days of history; before that the
            // projection counts the requests made so far and projects storage only.
            let estimatedUsage = measuredSeconds >= 3 * S3Calendar.daySeconds
                ? S3Usage().adding(usage, scale: (secondsLeft + unseenElapsed) / measuredSeconds)
                : S3Usage()
            let remaining = S3Charge(storage: value.storage(at: now.addingTimeInterval(secondsLeft / 2)),
                                     fraction: secondsLeft / period.duration, usage: estimatedUsage,
                                     priorGETBytes: thisMonth.usage.getBytes, rates: rates)
            projected = thisMonth.charge.adding(remaining)
            projectedUsage = thisMonth.usage.adding(estimatedUsage)
            func forecast(_ months: Int, growth: Double?) -> S3Charge? {
                guard let growth, let target = S3Calendar.utc.date(byAdding: .month, value: months, to: period.start) else { return nil }
                let span = S3Calendar.month(target)
                let midpoint = span.start.addingTimeInterval(span.duration / 2)
                let elapsedDays = midpoint.timeIntervalSince(now) / S3Calendar.daySeconds
                var storage = value.storage(at: midpoint)
                let liveGB = value.storage(at: now).data / S3CostRates.gb
                storage.data = max(0, liveGB + growth * elapsedDays) * S3CostRates.gb
                return S3Charge(storage: storage, fraction: 1,
                                usage: S3Usage().adding(usage, scale: span.duration / measuredSeconds),
                                priorGETBytes: 0, rates: rates)
            }
            threeMonths = forecast(3, growth: growthGBPerDay)
            twelveMonths = forecast(12, growth: growthGBPerDay)
        } else {
            projected = nil
            projectedUsage = nil
            threeMonths = nil
            twelveMonths = nil
        }

        var bytes = S3Storage()
        for day in days where day.start >= period.start { bytes = bytes.adding(day.byteSeconds) }
        let monthUnits = S3Storage().adding(bytes, scale: 1 / (period.duration * S3CostRates.gb))
        let storageRate = "From " + Self.rate(rates.storage[0].usd) + "/GB-month"
        let charge = thisMonth.charge
        let thisUsage = thisMonth.usage
        lines = [
            .init(id: "storage", label: "Data storage", quantity: Self.quantity(monthUnits.data, "GB-month"),
                  rate: storageRate, usd: charge.data),
            .init(id: "write", label: "PUT / COPY / POST / LIST", quantity: Self.count(thisUsage.writes),
                  rate: Self.rate(rates.write * 1000) + "/1,000", usd: charge.write),
            .init(id: "read", label: "GET / HEAD", quantity: Self.count(thisUsage.reads),
                  rate: Self.rate(rates.read * 1000) + "/1,000", usd: charge.read),
            .init(id: "transfer", label: "Data transfer out", quantity: Self.quantity(thisUsage.getBytes / S3CostRates.gb, "GB"),
                  rate: "From " + Self.rate(rates.transfer[0].usd) + "/GB after allowance", usd: charge.transfer),
            .init(id: "backup", label: "Metadata backups", quantity: Self.quantity(monthUnits.backup, "GB-month"),
                  rate: storageRate, usd: charge.backup),
            .init(id: "trash", label: "Trash storage", quantity: Self.quantity(monthUnits.trash, "GB-month"),
                  rate: storageRate, usd: charge.trash),
            .init(id: "delete", label: "DELETE", quantity: Self.count(thisUsage["DELETE"]),
                  rate: "Free", usd: 0)
        ]
    }

    /// Request-related cost per second of uptime for one day, used to spot bursts.
    private static func pace(_ day: S3CostDay, rates: S3CostRates) -> Double {
        guard day.usageSeconds > 0 else { return 0 }
        let usd = day.usage.writes * rates.write + day.usage.reads * rates.read
            + day.usage.getBytes / S3CostRates.gb * (rates.transfer.first?.usd ?? 0.09)
        return usd / day.usageSeconds
    }

    /// Drops days whose request pace is more than three times the median day's (at least 3 measured days needed).
    static func withoutBursts(_ days: [S3CostDay], rates: S3CostRates) -> [S3CostDay] {
        let measured = days.filter { $0.usageSeconds >= 3600 }
        guard measured.count >= 3 else { return days }
        let paces = measured.map { pace($0, rates: rates) }.sorted()
        let median = paces[paces.count / 2]
        guard median > 0 else { return days }
        return days.filter { pace($0, rates: rates) <= 3 * median }
    }

    static func paceDays(_ recent: [S3CostDay], now: Date, rates: S3CostRates) -> [S3CostDay] {
        let calm = withoutBursts(recent, rates: rates)
        let week = calm.filter { $0.start >= S3Calendar.day(now).addingTimeInterval(-6 * S3Calendar.daySeconds) }
        if week.reduce(0, { $0 + $1.usageSeconds }) >= 3 * S3Calendar.daySeconds { return week }
        return calm.reduce(0, { $0 + $1.usageSeconds }) > 0 ? calm : recent
    }

    var hasCurrentUsage: Bool { current.storageSeconds > 0 || current.usageSeconds > 0 }

    var coverage: String {
        let span = Self.quantity(coverageDays, "days")
        if coverageDays < 3 { return "Provisional · \(span) of request history: projection counts requests so far and projects storage only, until 3 days of history" }
        let bursts = burstDays == 0 ? "" : " · " + (burstDays == 1 ? "1 burst day" : "\(burstDays) burst days") + " left out of the projection"
        return (coverageDays < 7 ? "Provisional · \(span) of request coverage" : "\(span) of request coverage in the last 30 days") + bursts
    }

    var allowance: String {
        guard let projectedUsage else { return "The available allowance cannot be verified locally." }
        let fits = projectedUsage.getBytes <= S3CostRates.freeGB * S3CostRates.gb
        return fits ? "Projected downloads fit within the shared allowance if it is still available."
                    : "Projected downloads exceed the shared allowance even if it is fully available."
    }

    static func money(_ usd: Double) -> String {
        if usd > 0 && usd < 0.005 { return "< $0.01" }
        return usd.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    static func rate(_ usd: Double) -> String {
        "$" + usd.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(2...6)))
    }

    static func count(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    static func quantity(_ value: Double, _ unit: String) -> String {
        value.formatted(.number.precision(.fractionLength(value > 0 && value < 0.01 ? 4 : 2))) + " " + unit
    }

    var csv: String {
        let header = "date_utc,stored_bytes,filesystem_used_bytes,data_objects,trash_bytes,backup_bytes,storage_hours,request_hours,"
            + S3Usage.methods.map { $0.lowercased() + "_requests" }.joined(separator: ",")
            + ",get_bytes,estimated_usd,usd_without_allowance,inventory_sample_utc,s3_price_date,transfer_price_date"
            + ",s3_rate_source,transfer_rate_source,storage_tiers_gb_usd,write_usd_per_request,read_usd_per_request,transfer_tiers_gb_usd\n"
        func tiers(_ values: [S3RateTier]) -> String {
            values.map { "\($0.start):\($0.usd)" }.joined(separator: "|")
        }
        return header + days.map { day in
            var fields = [S3Calendar.stamp(day.start),
                          day.endStorage.map { String($0.bytes) } ?? "",
                          day.filesystemUsedBytes.map { String($0) } ?? "",
                          day.endDataObjects.map { String($0) } ?? "",
                          day.endStorage.map { String($0.trash) } ?? "",
                          day.endStorage.map { String($0.backup) } ?? "",
                          String(day.storageSeconds / 3600), String(day.usageSeconds / 3600)]
            fields += S3Usage.methods.map { String(day.usage[$0]) }
            fields += [String(day.usage.getBytes), String(day.charge.total), String(day.charge.totalWithoutAllowance),
                       day.inventoryAt?.ISO8601Format() ?? "", day.rates.s3Date, day.rates.transferDate,
                       day.rates.liveS3 ? "aws" : "bundled", day.rates.liveTransfer ? "aws" : "bundled",
                       tiers(day.rates.storage), String(day.rates.write), String(day.rates.read), tiers(day.rates.transfer)]
            return fields.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }
}

enum S3CostCollection {
    static var directory: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/JuiceBar", isDirectory: true)
    }

    static func collect(at now: Date, meter: S3Meter?, persist: Bool) async -> S3CostReport {
        let file = directory.appendingPathComponent("cost-history.json")
        var warning: String?
        var history = S3CostHistory()
        var historyWritable = true
        do {
            history = try JSONDecoder().decode(S3CostHistory.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The first sample creates the file.
        } catch {
            warning = "Cost history could not be read."
            historyWritable = false
        }

        let settings = MountSettings.load()
        let inventory: S3CostInventory?
        do {
            inventory = try S3CostMetadata.read(metrics: meter, settings: settings, now: now)
        } catch {
            inventory = nil
            warning = [warning, error.localizedDescription].compactMap { $0 }.joined(separator: " ")
        }

        let rates = await S3PriceCache.load(directory: directory, now: now)
        history.record(at: now, meter: meter, fresh: inventory, rates: rates)
        if persist, historyWritable {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try JSONEncoder().encode(history).write(to: file, options: .atomic)
            } catch {
                warning = [warning, "Cost history could not be saved."].compactMap { $0 }.joined(separator: " ")
            }
        }
        return S3CostReport(now: now, history: history, rates: rates, warning: warning)
    }
}

@MainActor
final class S3CostModel: ObservableObject {
    @Published private(set) var report: S3CostReport?
    private var lastRun: ContinuousClock.Instant?
    private var collecting = false

    func observe(_ meter: S3Meter?, at now: Date) {
        let tick = ContinuousClock.now
        guard !collecting, lastRun.map({ tick - $0 >= .seconds(300) }) ?? true else { return }
        lastRun = tick
        collecting = true
        Task {
            report = await Task.detached(priority: .utility) {
                await S3CostCollection.collect(at: now, meter: meter, persist: true)
            }.value
            collecting = false
        }
    }
}
