import Foundation
import Darwin

struct S3RateTier: Codable, Equatable, Sendable {
    let start: Double
    let usd: Double
}

struct S3CostRates: Codable, Sendable {
    static let gb = 1_073_741_824.0 // S3 bills in binary GB.
    static let freeGB = 100.0
    static let region = "eu-north-1"
    static let storageClass = "STANDARD"

    var storage: [S3RateTier]
    var write: Double // per request
    var read: Double
    var transfer: [S3RateTier]
    var s3Date: String
    var transferDate: String
    var liveS3 = false
    var liveTransfer = false

    static let bundled = S3CostRates(
        storage: [.init(start: 0, usd: 0.023), .init(start: 51_200, usd: 0.022),
                  .init(start: 512_000, usd: 0.021)],
        write: 0.000005, read: 0.0000004,
        transfer: [.init(start: 0, usd: 0.09), .init(start: 10_240, usd: 0.085),
                   .init(start: 51_200, usd: 0.07), .init(start: 153_600, usd: 0.05)],
        s3Date: "2026-11-29", transferDate: "2026-11-19"
    )

    static func charge(_ gb: Double, tiers: [S3RateTier]) -> Double {
        tiers.enumerated().reduce(0) { total, entry in
            let (index, tier) = entry
            let end = index + 1 < tiers.count ? tiers[index + 1].start : .infinity
            return total + max(0, min(gb, end) - tier.start) * tier.usd
        }
    }

    var sourceLabel: String {
        "S3 \(s3Date) (\(liveS3 ? "AWS" : "bundled")) · Transfer \(transferDate) (\(liveTransfer ? "AWS" : "bundled"))"
    }
}

private struct PriceList: Decodable, Sendable {
    struct Product: Decodable { let attributes: [String: String] }
    struct Term: Decodable { let priceDimensions: [String: Dimension] }
    struct Dimension: Decodable {
        let beginRange: String
        let endRange: String
        let unit: String
        let pricePerUnit: [String: String]
    }

    let publicationDate: String
    let products: [String: Product]
    let terms: [String: [String: [String: Term]]]

    var date: String { String(publicationDate.prefix(10)) }

    func tiers(_ usage: String, unit: String, transfer: Bool = false) -> [S3RateTier]? {
        let matches = products.filter { _, product in
            let a = product.attributes
            guard a["usagetype"] == "EUN1-" + usage, a["operation"] == "" else { return false }
            if transfer {
                return a["fromRegionCode"] == S3CostRates.region && a["toLocation"] == "External"
                    && a["transferType"] == "AWS Outbound"
            }
            return a["regionCode"] == S3CostRates.region
        }
        guard matches.count == 1, let sku = matches.first?.key,
              let offers = terms["OnDemand"]?[sku], offers.count == 1,
              let dimensions = offers.values.first?.priceDimensions.values else { return nil }
        let sorted = dimensions.filter { $0.unit == unit }
            .sorted { (Double($0.beginRange) ?? .infinity) < (Double($1.beginRange) ?? .infinity) }
        var result: [S3RateTier] = []
        var expectedStart = 0.0
        for dimension in sorted {
            guard let start = Double(dimension.beginRange), start.isFinite, start == expectedStart,
                  let end = Double(dimension.endRange), end > start,
                  let value = dimension.pricePerUnit["USD"].flatMap(Double.init),
                  value.isFinite, value > 0 else { return nil }
            result.append(.init(start: start, usd: value))
            expectedStart = end
        }
        return expectedStart == .infinity ? result : nil
    }
}

enum S3PriceCache {
    private struct Cache: Codable {
        var lastAttempt: Date?
        var rates = S3CostRates.bundled
    }

    static func load(directory: URL, now: Date) async -> S3CostRates {
        let file = directory.appendingPathComponent("cost-rates.json")
        func read() -> Cache { (try? JSONDecoder().decode(Cache.self, from: Data(contentsOf: file))) ?? Cache() }
        func save(_ cache: Cache) -> Bool {
            do {
                try JSONEncoder().encode(cache).write(to: file, options: .atomic)
                return true
            } catch { return false }
        }
        func isDue(_ cache: Cache) -> Bool {
            cache.lastAttempt.map { now.timeIntervalSince($0) >= 7 * 86_400 } ?? true
        }

        let existing = read()
        guard isDue(existing) else { return existing.rates }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The app and headless check share the refresh schedule.
        let lock = open(directory.appendingPathComponent("cost-rates.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { return existing.rates }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return read().rates }
        var cache = read()
        guard isDue(cache) else { return cache.rates }
        cache.lastAttempt = now
        guard save(cache) else { return cache.rates }

        async let s3 = download("AmazonS3")
        async let transfer = download("AWSDataTransfer")
        if let prices = await s3,
           let storage = prices.tiers("TimedStorage-ByteHrs", unit: "GB-Mo"),
           let write = prices.tiers("Requests-Tier1", unit: "Requests"), write.count == 1,
           let read = prices.tiers("Requests-Tier2", unit: "Requests"), read.count == 1 {
            cache.rates.storage = storage
            cache.rates.write = write[0].usd
            cache.rates.read = read[0].usd
            cache.rates.s3Date = prices.date
            cache.rates.liveS3 = true
        }
        if let prices = await transfer,
           let egress = prices.tiers("DataTransfer-Out-Bytes", unit: "GB", transfer: true) {
            cache.rates.transfer = egress
            cache.rates.transferDate = prices.date
            cache.rates.liveTransfer = true
        }
        _ = save(cache)
        return cache.rates
    }

    private static func download(_ service: String) async -> PriceList? {
        let base = "https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws"
        guard let url = URL(string: "\(base)/\(service)/current/\(S3CostRates.region)/index.json") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.url?.host == url.host, data.count <= 5_000_000 else { return nil }
            return try JSONDecoder().decode(PriceList.self, from: data)
        } catch { return nil }
    }
}
