import Foundation

/// One file or folder as the JuiceBar server returns it. Paths are relative to the mount root and start with "/".
struct DriveEntry: Codable, Identifiable, Hashable, Sendable {
    var name: String
    var path: String
    var isDir: Bool
    var size: Int64?
    var modified: Date?
    var ext: String?
    var synced: Bool?
    // Trash only
    var deletedAt: Date?
    var originalPath: String?

    var id: String { path }
    var fileExtension: String { (ext ?? (name as NSString).pathExtension).lowercased() }
    var isImage: Bool { ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "bmp"].contains(fileExtension) }
}

struct Listing: Decodable, Sendable {
    var path: String?
    var entries: [DriveEntry]
}

struct Usage: Decodable, Sendable {
    var usedBytes: Int64
    var totalBytes: Int64?
    var files: Int64?
}

struct Share: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var url: String
    var path: String?
}

private struct SharesResponse: Decodable { var shares: [Share]? ; var entries: [Share]? }
private struct ServerError: Decodable { var error: String }

enum APIError: LocalizedError {
    case notConfigured
    case server(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Connect to your Mac first."
        case .server(401, _), .server(403, _): return "The access token was refused. Check it in Settings."
        case .server(_, let message): return message
        case .badResponse: return "The server sent something unexpected."
        }
    }
}

/// Talks to the JuiceBar server on the Mac (web/server.mjs).
final class DriveAPI: Sendable {
    let baseURL: URL
    let token: String
    private let session: URLSession

    init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = withFraction.date(from: s) ?? plain.date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
        }
        return d
    }()

    func url(_ endpoint: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.url!
    }

    func request(_ endpoint: String, _ query: [String: String] = [:], method: String = "GET", json: Any? = nil) -> URLRequest {
        var r = URLRequest(url: url(endpoint, query))
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    static func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ServerError.self, from: data))?.error
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized
            throw APIError.server(http.statusCode, message)
        }
    }

    private func send<T: Decodable>(_ r: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: r)
        try Self.check(data, response)
        return try Self.decoder.decode(T.self, from: data)
    }

    private func sendVoid(_ r: URLRequest) async throws {
        let (data, response) = try await session.data(for: r)
        try Self.check(data, response)
    }

    // MARK: Endpoints

    func list(_ path: String) async throws -> [DriveEntry] {
        try await send(request("api/list", ["path": path]), as: Listing.self).entries
    }

    func recents(limit: Int = 50) async throws -> [DriveEntry] {
        try await send(request("api/recents", ["limit": String(limit)]), as: Listing.self).entries
    }

    func search(_ query: String) async throws -> [DriveEntry] {
        try await send(request("api/search", ["q": query]), as: Listing.self).entries
    }

    func trash() async throws -> [DriveEntry] {
        try await send(request("api/trash"), as: Listing.self).entries
    }

    func restore(_ entry: DriveEntry) async throws {
        try await sendVoid(request("api/trash/restore", method: "POST", json: ["path": entry.path]))
    }

    func usage() async throws -> Usage {
        try await send(request("api/usage"), as: Usage.self)
    }

    @discardableResult
    func mkdir(_ path: String) async throws -> DriveEntry {
        try await send(request("api/mkdir", ["path": path], method: "POST"), as: DriveEntry.self)
    }

    @discardableResult
    func move(from: String, to: String) async throws -> DriveEntry {
        try await send(request("api/move", method: "POST", json: ["from": from, "to": to]), as: DriveEntry.self)
    }

    func delete(_ path: String) async throws {
        try await sendVoid(request("api/file", ["path": path], method: "DELETE"))
    }

    func shares() async throws -> [Share] {
        let (data, response) = try await session.data(for: request("api/shares"))
        try Self.check(data, response)
        if let list = try? Self.decoder.decode([Share].self, from: data) { return list }
        let wrapped = try Self.decoder.decode(SharesResponse.self, from: data)
        return wrapped.shares ?? wrapped.entries ?? []
    }

    func share(_ path: String) async throws -> Share {
        try await send(request("api/share", method: "POST", json: ["path": path]), as: Share.self)
    }

    func unshare(_ id: String) async throws {
        try await sendVoid(request("api/share", ["id": id], method: "DELETE"))
    }

    /// Downloads a file to a temporary location named after the file, ready for Quick Look or sharing.
    func download(_ entry: DriveEntry) async throws -> URL {
        let (tmp, response) = try await session.download(for: request("api/file", ["path": entry.path]))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let data = (try? Data(contentsOf: tmp)) ?? Data()
            try Self.check(data, response)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Previews/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(entry.name)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    func thumbnailData(_ entry: DriveEntry) async throws -> Data {
        let (data, response) = try await session.data(for: request("api/thumb", ["path": entry.path]))
        try Self.check(data, response)
        return data
    }

    /// One chunk of a resumable upload; the server answers {received, done} and the entry on the last chunk.
    func chunkRequest(to path: String, upload: String, offset: Int64, total: Int64) -> URLRequest {
        var r = request("api/file", ["path": path, "upload": upload, "offset": String(offset), "total": String(total)], method: "PUT")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 120
        return r
    }

    func uploadRequest(to path: String) -> URLRequest {
        var r = request("api/file", ["path": path], method: "PUT")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 3600
        return r
    }
}

extension String {
    /// Joins a folder path ("/" or "/Docs") with a name.
    func appendingPathItem(_ name: String) -> String {
        (self == "/" ? "" : self) + "/" + name
    }
    var parentPath: String {
        let p = (self as NSString).deletingLastPathComponent
        return p.isEmpty ? "/" : p
    }
}
