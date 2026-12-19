import Foundation
import SwiftUI

/// One file in the upload queue.
struct UploadItem: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case uploading(Double)
        case uploaded
        case failed(String)
        case cancelled
    }
    let id = UUID()
    let name: String
    let destination: String
    let source: URL
    let size: Int64
    var state: State = .waiting
    var sent: Int64 = 0

    var isFinished: Bool {
        switch state {
        case .uploaded, .failed, .cancelled: return true
        default: return false
        }
    }
}

/// Uploads files one at a time with a raw PUT to /api/file, like the panel in the reference design.
@MainActor
final class UploadManager: ObservableObject {
    @Published private(set) var items: [UploadItem] = []
    @Published var isCollapsed = false
    @Published var isVisible = false
    /// Bumped after each finished upload so file lists can refresh.
    @Published private(set) var completedCount = 0

    private var running: Task<Void, Never>?
    private var currentUpload: Task<Void, Error>?
    nonisolated static let chunkSize = 4 * 1024 * 1024
    private var currentID: UUID?
    private var rateSamples: [(Date, Int64)] = []
    private let session = URLSession(configuration: .default)

    var pending: [UploadItem] { items.filter { !$0.isFinished } }

    /// Remaining-time text in the style of "Around 20 seconds left".
    var headline: String {
        if pending.isEmpty {
            let failed = items.filter { if case .failed = $0.state { return true } else { return false } }.count
            if failed > 0 { return failed == 1 ? "1 upload failed" : "\(failed) uploads failed" }
            let done = items.filter { $0.state == .uploaded }.count
            return done == 1 ? "1 file uploaded" : "\(done) files uploaded"
        }
        let remaining = pending.reduce(Int64(0)) { $0 + max(0, $1.size - $1.sent) }
        guard let rate = bytesPerSecond, rate > 0 else { return "Uploading \(pending.count) of \(items.count)…" }
        let seconds = Double(remaining) / rate
        return "Around " + Self.duration(seconds) + " left"
    }

    private var bytesPerSecond: Double? {
        guard let first = rateSamples.first, let last = rateSamples.last, last.0 > first.0 else { return nil }
        return Double(last.1 - first.1) / last.0.timeIntervalSince(first.0)
    }

    static func duration(_ s: Double) -> String {
        if s < 10 { return "a few seconds" }
        if s < 60 { return "\(Int((s / 5).rounded()) * 5) seconds" }
        let minutes = Int((s / 60).rounded())
        if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let hours = Int((s / 3600).rounded())
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    /// Queues local files (already copied into this app's temporary folder) for upload into `folder`.
    func enqueue(_ files: [URL], into folder: String, api: DriveAPI) {
        for url in files {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            items.append(UploadItem(name: url.lastPathComponent, destination: folder.appendingPathItem(url.lastPathComponent), source: url, size: size))
        }
        isVisible = true
        isCollapsed = false
        startIfNeeded(api: api)
    }

    func cancel(_ item: UploadItem) {
        if item.id == currentID { currentUpload?.cancel() }
        update(item.id) { $0.state = .cancelled }
    }

    func retry(_ item: UploadItem, api: DriveAPI) {
        update(item.id) { $0.state = .waiting; $0.sent = 0 }
        startIfNeeded(api: api)
    }

    /// Closes the panel; unfinished uploads are cancelled.
    func close() {
        for item in pending { cancel(item) }
        items.removeAll()
        isVisible = false
    }

    private func update(_ id: UUID, _ change: (inout UploadItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    private func startIfNeeded(api: DriveAPI) {
        guard running == nil else { return }
        running = Task { [weak self] in
            while let self, let next = self.items.first(where: { $0.state == .waiting }) {
                await self.upload(next, api: api)
            }
            self?.running = nil
            self?.rateSamples.removeAll()
        }
    }

    /// Sends the file in resumable 4 MB chunks (PUT /api/file?upload=&offset=&total=). A 409 from the server
    /// carries the offset it already has, so a dropped connection resumes instead of starting over.
    private func upload(_ item: UploadItem, api: DriveAPI) async {
        currentID = item.id
        update(item.id) { $0.state = .uploading(0) }
        let session = self.session
        let uploadID = item.id.uuidString.replacingOccurrences(of: "-", with: "")
        let source = item.source
        let total = item.size
        let destination = item.destination
        let id = item.id
        let task = Task.detached { [weak self] in
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            var offset: Int64 = 0
            var retries = 0
            repeat {
                try Task.checkCancellation()
                try handle.seek(toOffset: UInt64(offset))
                let chunk = try handle.read(upToCount: UploadManager.chunkSize) ?? Data()
                let base = offset
                let delegate = ProgressDelegate { sent, _ in
                    Task { @MainActor in self?.progress(id, sent: base + sent, total: total) }
                }
                let request = api.chunkRequest(to: destination, upload: uploadID, offset: offset, total: total)
                do {
                    let (data, response) = try await session.upload(for: request, from: chunk, delegate: delegate)
                    if let http = response as? HTTPURLResponse, http.statusCode == 409,
                       let received = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["received"] as? NSNumber {
                        offset = received.int64Value          // server already has this much: resume there
                        continue
                    }
                    try DriveAPI.check(data, response)
                    offset += Int64(chunk.count)
                    retries = 0
                } catch let error as URLError where error.code != .cancelled && retries < 3 {
                    retries += 1                               // brief network drop: wait and retry this chunk
                    try await Task.sleep(for: .seconds(Double(retries) * 2))
                }
            } while offset < total
            if total == 0 {                                    // empty file: one plain PUT
                let (data, response) = try await session.upload(for: api.uploadRequest(to: destination), from: Data())
                try DriveAPI.check(data, response)
            }
        }
        currentUpload = task
        do {
            try await task.value
            update(item.id) { $0.state = .uploaded; $0.sent = $0.size }
            completedCount += 1
            try? FileManager.default.removeItem(at: item.source)
        } catch {
            if items.first(where: { $0.id == item.id })?.state != .cancelled {
                let message = (error as? URLError)?.code == .cancelled || error is CancellationError ? "Cancelled" : error.localizedDescription
                update(item.id) { $0.state = .failed(message) }
            }
        }
        currentUpload = nil
        currentID = nil
    }

    private func progress(_ id: UUID, sent: Int64, total: Int64) {
        guard let item = items.first(where: { $0.id == id }), case .uploading = item.state else { return }
        let size = total > 0 ? total : max(item.size, 1)
        let delta = sent - item.sent
        update(id) { $0.sent = sent; $0.state = .uploading(min(1, Double(sent) / Double(size))) }
        let now = Date()
        let totalSent = (rateSamples.last?.1 ?? 0) + max(0, delta)
        rateSamples.append((now, totalSent))
        rateSamples.removeAll { now.timeIntervalSince($0.0) > 8 }
    }
}

private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: (Int64, Int64) -> Void

    init(onProgress: @escaping (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onProgress(totalBytesSent, totalBytesExpectedToSend)
    }
}
