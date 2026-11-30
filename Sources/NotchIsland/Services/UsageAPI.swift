import Foundation
import Security
import NotchIslandCore

/// Per-model weekly limits (Fable, Opus, Sonnet) from `GET /api/oauth/usage`, the endpoint
/// Claude Code's `/usage` reads. The status line does not carry these, so this is the one place
/// the app talks to the network.
///
/// - Uses the access token Claude Code already keeps in the Keychain. macOS asks once whether
///   Notch Island may read it.
/// - Never refreshes the token: a refresh would rotate it under Claude Code's feet. When the
///   token has expired it waits until a Claude Code session renews it.
/// - Sends the token only to api.anthropic.com.
enum UsageAPI {
    enum Failure: Error, Equatable {
        case noLogin          // no Claude Code login in the Keychain (or access denied)
        case expired          // token expired; Claude Code renews it on its next request
        case http(Int)
        case network
        case format
    }

    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// The token is kept in memory so the Keychain is read only on launch and after it changes.
    nonisolated(unsafe) private static var cached: ClaudeCredentials?
    private static let lock = NSLock()

    /// Blocking; call from a background queue. Returns the raw body and the parsed limits.
    static func fetch() -> Result<(Data, [ModelLimit]), Failure> {
        guard var creds = credentials(reload: false) else { return .failure(.noLogin) }
        if creds.isExpired() {
            // Claude Code may have renewed it since we cached it.
            guard let fresh = credentials(reload: true) else { return .failure(.noLogin) }
            creds = fresh
            if creds.isExpired() { return .failure(.expired) }
        }
        var result = request(token: creds.accessToken)
        if case .failure(.http(401)) = result, let fresh = credentials(reload: true), fresh != creds, !fresh.isExpired() {
            result = request(token: fresh.accessToken)
        }
        return result
    }

    private static func request(token: String) -> Result<(Data, [ModelLimit]), Failure> {
        var req = URLRequest(url: endpoint, timeoutInterval: 8)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("notch-island", forHTTPHeaderField: "User-Agent")

        let done = DispatchSemaphore(value: 0)
        var out: Result<(Data, [ModelLimit]), Failure> = .failure(.network)
        URLSession.shared.dataTask(with: req) { data, response, _ in
            defer { done.signal() }
            guard let http = response as? HTTPURLResponse, let data else { return }
            guard (200..<300).contains(http.statusCode) else { out = .failure(.http(http.statusCode)); return }
            guard let limits = OAuthUsage.parseModelLimits(data) else { out = .failure(.format); return }
            out = .success((data, limits))
        }.resume()
        done.wait()
        return out
    }

    private static func credentials(reload: Bool) -> ClaudeCredentials? {
        lock.lock(); defer { lock.unlock() }
        if !reload, let cached { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ClaudeCredentials.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let creds = ClaudeCredentials.parse(data) else { return cached }
        cached = creds
        return creds
    }
}
