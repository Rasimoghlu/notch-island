import Foundation

/// A per-model weekly window ("Fable", "Opus", "Sonnet"), from Claude's usage endpoint.
public struct ModelLimit: Equatable, Codable, Sendable, Identifiable {
    public var name: String
    public var usedPercent: Double
    public var resetsAt: Date?

    public var id: String { name.lowercased() }

    public init(name: String, usedPercent: Double, resetsAt: Date?) {
        self.name = name
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    /// After the reset time the stored percent belongs to an old window.
    public func current(now: Date = Date()) -> ModelLimit {
        if let r = resetsAt, r <= now { return ModelLimit(name: name, usedPercent: 0, resetsAt: nil) }
        return self
    }
}

/// Parses `GET /api/oauth/usage`, the endpoint Claude Code's `/usage` reads. It is not a public
/// API, so everything here is defensive: unknown shapes give an empty list, never a crash.
///
///     { "five_hour": {"utilization": 6, "resets_at": "…"}, "seven_day": {…},
///       "seven_day_opus": {…} | null, "seven_day_sonnet": {…} | null,
///       "limits": [ {"scope": {"model": {"display_name": "Fable"}}, "percent": 12, "resets_at": "…"} ] }
public enum OAuthUsage {
    public static func parseModelLimits(_ data: Data) -> [ModelLimit]? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var result: [ModelLimit] = []
        func add(_ limit: ModelLimit) {
            if !result.contains(where: { $0.id == limit.id }) { result.append(limit) }
        }

        // Server-labelled model buckets first: they carry the real name (e.g. "Fable").
        for entry in (o["limits"] as? [[String: Any]]) ?? [] {
            guard let scope = entry["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any],
                  let name = model["display_name"] as? String, !name.isEmpty,
                  let pct = Fmt.double(entry["percent"]) ?? Fmt.double(entry["utilization"]) else { continue }
            add(ModelLimit(name: name, usedPercent: pct, resetsAt: Fmt.date(entry["resets_at"])))
        }
        // Older fixed buckets.
        for (key, name) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet")] {
            guard let w = o[key] as? [String: Any], let pct = Fmt.double(w["utilization"]) else { continue }
            add(ModelLimit(name: name, usedPercent: pct, resetsAt: Fmt.date(w["resets_at"])))
        }
        return result
    }
}

/// Claude Code keeps its claude.ai login in the Keychain item "Claude Code-credentials" as JSON:
/// `{"claudeAiOauth": {"accessToken": "…", "expiresAt": 1796…000, …}}`.
public struct ClaudeCredentials: Equatable, Sendable {
    public static let keychainService = "Claude Code-credentials"

    public var accessToken: String
    public var expiresAt: Date?

    public init(accessToken: String, expiresAt: Date?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    public func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(30)
    }

    public static func parse(_ data: Data) -> ClaudeCredentials? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = o["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return ClaudeCredentials(accessToken: token, expiresAt: Fmt.date(oauth["expiresAt"]))
    }
}
