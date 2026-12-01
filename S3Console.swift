import AppKit
import SQLite3

/// Opens the volume's S3 bucket in the AWS web console, at the volume's prefix.
/// Reads only the bucket URL and volume name from the metadata (no credentials).
enum S3Console {
    /// e.g. https://s3.console.aws.amazon.com/s3/buckets/<bucket>?region=eu-north-1&prefix=myspace/
    static func url(meta: String) -> URL? {
        guard meta.hasPrefix("sqlite3://") else { return nil }
        let db = String(meta.dropFirst("sqlite3://".count).split(separator: "?").first ?? "")
        var h: OpaquePointer?, st: OpaquePointer?
        guard sqlite3_open_v2(db, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(h) }
        guard sqlite3_prepare_v2(h, "SELECT value FROM jfs_setting WHERE name='format'", -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW, let raw = sqlite3_column_blob(st, 0),
              let obj = try? JSONSerialization.jsonObject(with: Data(bytes: raw, count: Int(sqlite3_column_bytes(st, 0)))) as? [String: Any],
              (obj["Storage"] as? String) == "s3", let bucketURL = obj["Bucket"] as? String,
              let host = URL(string: bucketURL)?.host else { return nil }
        // Virtual-hosted style: <bucket>.s3.<region>.amazonaws.com
        let parts = host.components(separatedBy: ".s3.")
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        let region = parts[1].replacingOccurrences(of: ".amazonaws.com", with: "")
        var c = URLComponents(string: "https://s3.console.aws.amazon.com/s3/buckets/" + parts[0])
        c?.queryItems = [URLQueryItem(name: "region", value: region),
                         URLQueryItem(name: "prefix", value: ((obj["Name"] as? String) ?? "") + "/")]
        return c?.url
    }

    static func open(meta: String) {
        if let u = url(meta: meta) { NSWorkspace.shared.open(u) }
    }
}
