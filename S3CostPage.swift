import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

struct S3CostPage: View {
    @ObservedObject var model: S3CostModel

    private final class ExportState: ObservableObject { @Published var failed = false }
    @StateObject private var exportState = ExportState()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                PageHeader(title: "Cost", sub: "Estimated Amazon S3 charges for myspace · USD")
                Spacer()
                Button("Open Bucket in AWS") { S3Console.open(meta: MountSettings.load().metaURL) }
                    .help("Open the S3 console in your browser at this volume's folder")
            }
            if let report = model.report {
                if let warning = report.warning { Banner(text: warning) }
                summary(report)
                breakdown(report)
                history(report)
                forecast(report)
                assumptions(report)
            } else {
                ProgressView("Collecting cost data…").controlSize(.small)
            }
        }
        .alert("CSV could not be saved", isPresented: $exportState.failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func info(_ key: String, _ title: String) -> InfoButton {
        InfoButton(text: Explain.cost[key] ?? "", title: title)
    }

    private func label(_ text: String, key: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
            info(key, text)
        }
    }

    private func heading(_ text: String, key: String) -> some View {
        label(text, key: key).font(.app(size: 13, weight: .semibold))
    }

    private func summary(_ report: S3CostReport) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Tile(label: "This month so far", value: report.hasCurrentUsage ? S3CostReport.money(report.current.charge.total) : "—",
                 info: Explain.cost["month-to-date"])
            Tile(label: "Projected this month", value: report.projected.map { S3CostReport.money($0.total) } ?? "—",
                 info: Explain.cost["projection"])
            Tile(label: "Last month", value: report.last.map { S3CostReport.money($0.charge.total) } ?? "—",
                 info: Explain.cost["last-month"])
        }
        .accessibilityElement(children: .contain)
    }

    private func breakdown(_ report: S3CostReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("This month’s breakdown", key: "breakdown")
            Text(report.coverage).font(.app(size: 11)).foregroundStyle(.secondary)
            Card {
                ForEach(report.lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            label(line.label, key: line.id).font(.app(size: 12, weight: .medium))
                            Text(line.rate).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(report.hasCurrentUsage ? line.quantity : "—").foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(report.hasCurrentUsage ? S3CostReport.money(line.usd) : "—")
                            .monospacedDigit().frame(minWidth: 58, alignment: .trailing)
                    }
                    .font(.app(size: 11))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    if line.id != "delete" { Divider().padding(.leading, 12) }
                }
            }
            if let inventory = report.inventory, let stamp = report.inventoryAt {
                let storage = inventory.storage(at: report.now)
                let stored = S3CostReport.quantity(storage.bytes / S3CostRates.gb, "GB stored")
                let objects = inventory.dataObjects.formatted() + " data objects"
                let filesystem = S3CostReport.quantity(inventory.usedBytes / S3CostRates.gb, "GB used in JuiceFS")
                let backedUp = inventory.backupCount(at: report.now).map { S3CostReport.count($0) + " backups" } ?? "Backup storage unavailable"
                let trash = S3CostReport.quantity(Double(inventory.trashFileBytes) / S3CostRates.gb, "GB of files in trash")
                HStack(alignment: .top, spacing: 5) {
                    Text("\(stored) · \(objects) · \(backedUp) · \(trash)\n\(filesystem) · Inventory sampled \(ago(stamp))")
                        .foregroundStyle(.secondary)
                    info("inventory", "Current inventory")
                }
                .font(.app(size: 11))
            }
        }
    }

    private func history(_ report: S3CostReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                heading("History", key: "history")
                Spacer()
                Button("Export CSV") { export(report.csv) }.disabled(report.days.isEmpty)
                info("csv", "CSV export")
            }
            if report.days.isEmpty {
                Text("Daily history will appear after the first sample.")
                    .font(.app(size: 12)).foregroundStyle(.secondary)
            } else {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        dailyChart("Estimated daily cost", unit: "USD", key: "daily-cost", color: .accentColor,
                                   days: report.days) { $0.charge.total }
                        Divider()
                        dailyChart("Stored data", unit: "GB", key: "daily-storage", color: .teal,
                                   days: report.days.filter { $0.endStorage != nil }) {
                            ($0.endStorage?.bytes ?? 0) / S3CostRates.gb
                        }
                    }
                    .padding(12)
                }
                Card {
                    HStack {
                        label("Month", key: "monthly-table").frame(maxWidth: .infinity, alignment: .leading)
                        monthCell("End GB", width: 52)
                        monthCell("Requests", width: 62)
                        monthCell("Out GB", width: 52)
                        monthCell("Est. USD", width: 64)
                    }
                    .foregroundStyle(.secondary).font(.app(size: 11, weight: .medium)).padding(10)
                    ForEach(report.months) { month in
                        Divider().padding(.leading, 10)
                        monthRow(month, now: report.now)
                    }
                }
            }
        }
    }

    private func dailyChart(_ title: String, unit: String, key: String, color: Color, days: [S3CostDay],
                            value: @escaping (S3CostDay) -> Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            label(title, key: key).font(.app(size: 12, weight: .medium))
            if days.isEmpty {
                Text("Waiting for a storage sample.").font(.app(size: 11)).foregroundStyle(.secondary)
            } else {
                Chart(days) { day in
                    if days.count == 1 {
                        PointMark(x: .value("UTC day", day.start), y: .value(unit, value(day)))
                            .foregroundStyle(color)
                    } else {
                        LineMark(x: .value("UTC day", day.start), y: .value(unit, value(day)))
                            .foregroundStyle(color)
                    }
                }
                .chartXScale(domain: days[0].start...days[days.count - 1].start.addingTimeInterval(S3Calendar.daySeconds))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { axis in
                        AxisGridLine()
                        if let date = axis.as(Date.self) { AxisValueLabel { Text(S3Calendar.stamp(date).suffix(5)) } }
                    }
                }
                .chartYAxisLabel(unit)
                .frame(height: 130)
            }
        }
    }

    private func monthRow(_ month: S3CostMonth, now: Date) -> some View {
        let span = min(now, month.interval.end).timeIntervalSince(month.id)
        let partial = min(month.storageSeconds, month.usageSeconds) + 60 < span
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(S3Calendar.stamp(month.id).prefix(7))
                if partial { Text("Partial").font(.app(size: 10)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            monthCell(month.endStorage.map { S3CostReport.quantity($0.bytes / S3CostRates.gb, "").trimmingCharacters(in: .whitespaces) } ?? "—",
                      width: 52)
            monthCell(month.usageSeconds > 0 ? S3CostReport.count(month.usage.totalRequests) : "—", width: 62)
            monthCell(month.usageSeconds > 0 ? S3CostReport.quantity(month.usage.getBytes / S3CostRates.gb, "").trimmingCharacters(in: .whitespaces) : "—", width: 52)
            monthCell(S3CostReport.money(month.charge.total), width: 64)
        }
        .font(.app(size: 11)).monospacedDigit().padding(10)
    }

    private func monthCell(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).minimumScaleFactor(0.75).frame(width: width, alignment: .trailing)
    }

    private func forecast(_ report: S3CostReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("Storage growth forecast", key: "growth")
            if let growth = report.growthGBPerDay {
                Text("\(S3CostReport.quantity(growth, "GB/day")) over recent storage samples")
                    .font(.app(size: 11)).foregroundStyle(.secondary)
            } else {
                Text("Available after at least seven days of storage observations.")
                    .font(.app(size: 11)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Tile(label: "In 3 months", value: report.threeMonths.map { S3CostReport.money($0.total) } ?? "—",
                     info: Explain.cost["future"])
                Tile(label: "In 12 months", value: report.twelveMonths.map { S3CostReport.money($0.total) } ?? "—",
                     info: Explain.cost["future"])
            }
        }
    }

    private func assumptions(_ report: S3CostReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Assumptions", key: "assumptions")
            label("Stockholm (eu-north-1) · S3 Standard · \(report.rates.sourceLabel)", key: "prices")
            label("100 GB/month of internet egress shared across AWS. \(report.allowance)", key: "allowance")
            if let projected = report.projected {
                label("Projected with no free egress available: \(S3CostReport.money(projected.totalWithoutAllowance))",
                      key: "no-allowance")
            }
            label("Excludes taxes, old object versions, lifecycle fees, other buckets and unmetered activity.",
                  key: "exclusions")
        }
        .font(.app(size: 11)).foregroundStyle(.secondary)
    }

    private func export(_ csv: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "juicebar-s3-cost.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { exportState.failed = true }
        }
    }
}
