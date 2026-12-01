import Foundation

enum S3CostCheck {
    static func run() -> Never {
        Task.detached(priority: .utility) {
            let meter = await localMetrics()
            let report = await S3CostCollection.collect(at: Date(), meter: meter, persist: false)
            printReport(report, meter: meter)
            exit(report.inventory == nil ? 1 : 0)
        }
        DispatchSemaphore(value: 0).wait()
        fatalError("The headless check exited unexpectedly.")
    }

    private static func localMetrics() async -> S3Meter? {
        let url = URL(string: "http://127.0.0.1:9567/metrics")!
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseMetrics(text).s3Meter
    }

    private static func printReport(_ report: S3CostReport, meter: S3Meter?) {
        func usd(_ value: Double) -> String { String(format: "$%.6f", value) }
        func raw(_ value: Double?) -> String { value.map { String(format: "%.3f", $0) } ?? "unavailable" }
        func date(_ value: Date?) -> String { value?.ISO8601Format() ?? "unavailable" }
        func printCharge(_ charge: S3Charge) {
            print("  Data storage \(usd(charge.data)), trash \(usd(charge.trash)), backups \(usd(charge.backup))")
            print("  PUT/COPY/POST/LIST \(usd(charge.write)), GET/HEAD \(usd(charge.read)), DELETE free")
            print("  Internet egress \(usd(charge.transfer)) or \(usd(charge.transferWithoutAllowance)) without allowance")
        }

        print("myspace S3 Standard · eu-north-1 · USD estimate · \(report.now.ISO8601Format())")
        if let warning = report.warning { print(warning) }
        if let i = report.inventory {
            print("Inventory sample: \(date(report.inventoryAt))")
            print("Used space: \(Int64(i.usedBytes)) bytes via \(i.spaceSource), staged bytes: \(raw(i.stagedBytes))")
            print("Slice inventory: \(i.dataObjects) data objects, \(i.sliceBytes) raw bytes, \(i.blockBytes)-byte blocks, compression \(i.compression)")
            print("Trash: \(i.trashFileBytes) logical file bytes, \(i.trashSliceBytes) exclusive slice bytes, retention \(i.trashDays) days")
            print("Backups: \(raw(i.backupCount(at: report.now))) estimated × \(Int64(S3CostInventory.dumpBytes)) bytes")
            print("  Database creation proxy \(date(i.born)), interval \(raw(i.dumpInterval)) seconds")
            print("  Last backup attempt \(date(i.lastBackupAttempt)), successful this mount \(date(i.lastSuccessfulBackup))")
        }
        if let meter {
            print("Mount uptime: \(raw(meter.uptime)) seconds, process start: \(raw(meter.processStart))")
            print("Mount counters: " + S3Usage.methods.map { "\($0)=\(raw(meter.usage[$0]))" }.joined(separator: ", ")
                  + ", GET bytes=\(raw(meter.usage.getBytes))")
        } else {
            print("Mount counters unavailable.")
        }
        print("Rates: \(report.rates.sourceLabel)")
        for tier in report.rates.storage { print("  Storage from \(tier.start) GB: \(usd(tier.usd))/GB-month") }
        print("  PUT/COPY/POST/LIST: \(usd(report.rates.write * 1000))/1,000, GET/HEAD: \(usd(report.rates.read * 1000))/1,000, DELETE free")
        for tier in report.rates.transfer { print("  Egress from \(tier.start) billable GB: \(usd(tier.usd))/GB") }
        print("100 GB/month shared across AWS. \(report.allowance)")
        print("UTC month to date: \(report.hasCurrentUsage ? usd(report.current.charge.total) : "unavailable")")
        for line in report.lines { print("  \(line.label): \(line.quantity) at \(line.rate) → \(usd(line.usd))") }
        print("  Coverage: \(raw(report.current.storageSeconds / 3600)) storage hours, \(raw(report.current.usageSeconds / 3600)) request hours")
        print("  Month counters: " + S3Usage.methods.map { "\($0)=\(raw(report.current.usage[$0]))" }.joined(separator: ", "))
        print("  GET bytes: \(raw(report.current.usage.getBytes))")
        print(report.coverage)
        if let projected = report.projected {
            print("Projected full month: \(usd(projected.total)) or \(usd(projected.totalWithoutAllowance)) without allowance")
            if let usage = report.projectedUsage {
                print("  Projected counters: " + S3Usage.methods.map { "\($0)=\(raw(usage[$0]))" }.joined(separator: ", "))
                print("  Projected GET bytes: \(raw(usage.getBytes))")
            }
            printCharge(projected)
        } else {
            print("Projected full month: unavailable")
        }
        print("Last month: \(report.last.map { usd($0.charge.total) } ?? "unavailable")")
        print("Storage growth: \(raw(report.growthGBPerDay)) GB/day")
        print("Forecast in 3 months: \(report.threeMonths.map { usd($0.total) } ?? "unavailable")")
        print("Forecast in 12 months: \(report.twelveMonths.map { usd($0.total) } ?? "unavailable")")
        print("Excludes taxes, old object versions, lifecycle charges, other buckets and unmetered activity.")
    }
}
