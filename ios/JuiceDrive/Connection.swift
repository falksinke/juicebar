import Foundation
import Security
import SwiftUI

/// The server address (UserDefaults) and access token (Keychain) for the Mac running JuiceBar's server.
@MainActor
final class Connection: ObservableObject {
    @Published private(set) var serverURL: String
    @Published private(set) var api: DriveAPI?

    private static let urlKey = "serverURL"
    private static let account = "juicedrive-token"

    init() {
        serverURL = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
        if let url = Self.normalized(serverURL), let token = Self.readToken() {
            api = DriveAPI(baseURL: url, token: token)
        }
    }

    var token: String { Self.readToken() ?? "" }

    /// Accepts "mac.tailnet.ts.net", "192.168.1.20:8787" or a full URL.
    static func normalized(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") {
            let isLocal = s.first?.isNumber == true || s.hasPrefix("localhost") || s.contains(".local")
            s = (isLocal ? "http://" : "https://") + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), url.host != nil else { return nil }
        return url
    }

    /// Checks the address and token against the server, then saves them.
    func connect(server: String, token: String) async throws {
        guard let url = Self.normalized(server) else { throw APIError.server(0, "That doesn't look like a server address.") }
        let candidate = DriveAPI(baseURL: url, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try await candidate.list("/")
        UserDefaults.standard.set(url.absoluteString, forKey: Self.urlKey)
        Self.saveToken(candidate.token)
        serverURL = url.absoluteString
        api = candidate
    }

    func disconnect() {
        Self.deleteToken()
        api = nil
    }

    // MARK: Keychain

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "JuiceDrive",
         kSecAttrAccount as String: account]
    }

    private static func readToken() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveToken(_ token: String) {
        deleteToken()
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }

    private static func deleteToken() {
        SecItemDelete(query as CFDictionary)
    }
}
