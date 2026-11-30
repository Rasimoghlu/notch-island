import Foundation

// MARK: - Model

public struct UsageWindow: Equatable, Sendable {
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(usedPercent: Double, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    /// After the reset time the stored percent belongs to an old window.
    public func current(now: Date = Date()) -> UsageWindow {
        if let r = resetsAt, r <= now { return UsageWindow(usedPercent: 0, resetsAt: nil) }
        return self
    }
}

public struct UsageSnapshot: Equatable, Sendable {
    public var providerID: String
    public var fiveHour: UsageWindow?
    public var weekly: UsageWindow?
    /// When the source last wrote these numbers.
    public var updatedAt: Date

    public init(providerID: String, fiveHour: UsageWindow?, weekly: UsageWindow?, updatedAt: Date) {
        self.providerID = providerID
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.updatedAt = updatedAt
    }
}

/// A local source of rate-limit usage. New tools plug in by adding a provider.
public protocol UsageProvider: AnyObject {
    var id: String { get }
    var displayName: String { get }
    /// Directories whose changes should trigger `load()`; empty means poll only.
    var watchedDirectories: [URL] { get }
    /// Reads local files only. Returns nil when the tool is not installed or has no data yet.
    func load() -> UsageSnapshot?
}

// MARK: - Claude Code (status-line snapshot)

/// Reads ~/.notch-island/usage/claude.json, which `notch-hook statusline` writes from the
/// `rate_limits` object Claude Code passes to status-line commands. No network, no tokens.
public final class ClaudeStatuslineProvider: UsageProvider, Sendable {
    public let id = "claude"
    public let displayName = "Claude"
    private let file: URL

    public init(file: URL = NIPaths.claudeUsageFile) { self.file = file }

    public var watchedDirectories: [URL] { [file.deletingLastPathComponent()] }

    public func load() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return Self.parse(data)
    }

    public static func parse(_ data: Data) -> UsageSnapshot? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any]
        else { return nil }
        let five = window(rl["five_hour"])
        let week = window(rl["seven_day"])
        guard five != nil || week != nil else { return nil }
        let ts = Fmt.date(obj["ts"]) ?? Date()
        return UsageSnapshot(providerID: "claude", fiveHour: five, weekly: week, updatedAt: ts)
    }

    static func window(_ any: Any?) -> UsageWindow? {
        guard let d = any as? [String: Any],
              let pct = Fmt.double(d["used_percentage"] ?? d["used_percent"] ?? d["utilization"])
        else { return nil }
        return UsageWindow(usedPercent: pct, resetsAt: Fmt.date(d["resets_at"]))
    }
}

// MARK: - File tail

public enum FileTail {
    /// The last `bytes` of a file as text (transcripts can be large; only the end matters).
    public static func read(_ url: URL, bytes: Int) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? h.seek(toOffset: start)
        guard let data = try? h.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Forecast

public struct UsageSample: Codable, Equatable, Sendable {
    /// Epoch seconds.
    public var t: Double
    public var pct: Double
    /// Reset time of the window the sample belongs to (epoch seconds).
    public var reset: Double?

    public init(t: Double, pct: Double, reset: Double?) {
        self.t = t
        self.pct = pct
        self.reset = reset
    }
}

public enum Forecast {
    public enum Result: Equatable, Sendable {
        case hitsLimit(at: Date)
        case staysUnder
        case unknown
    }

    /// Percent per minute from a least-squares fit over recent samples of the current window.
    /// Needs at least two samples spanning four minutes, otherwise nil.
    public static func ratePerMinute(samples: [UsageSample], currentReset: Date?, now: Date,
                                     lookback: TimeInterval = 45 * 60) -> Double? {
        let from = now.timeIntervalSince1970 - lookback
        let resetT = currentReset?.timeIntervalSince1970
        let pts = samples.filter { s in
            guard s.t >= from else { return false }
            guard let resetT else { return true }
            // Same window: reset times agree within a minute.
            return s.reset.map { abs($0 - resetT) < 60 } ?? true
        }
        guard pts.count >= 2, let first = pts.first, let last = pts.last, last.t - first.t >= 240 else { return nil }
        let n = Double(pts.count)
        let xs = pts.map { ($0.t - first.t) / 60 }
        let ys = pts.map(\.pct)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for (x, y) in zip(xs, ys) {
            num += (x - mx) * (y - my)
            den += (x - mx) * (x - mx)
        }
        guard den > 0 else { return nil }
        return num / den
    }

    /// Fallback when there are too few percent samples: scale recent token throughput
    /// by how many percent the tokens of this window have cost so far.
    public static func tokenRatePerMinute(currentPercent: Double, tokensInWindow: Double,
                                          tokensRecent: Double, recentMinutes: Double) -> Double? {
        guard currentPercent > 0, tokensInWindow > 0, recentMinutes > 0 else { return nil }
        let pctPerToken = currentPercent / tokensInWindow
        return tokensRecent / recentMinutes * pctPerToken
    }

    public static func project(window: UsageWindow, ratePerMinute: Double?, now: Date) -> Result {
        guard let rate = ratePerMinute else { return .unknown }
        if window.usedPercent >= 100 { return .hitsLimit(at: now) }
        guard rate > 0.0001 else { return .staysUnder }
        let minutes = (100 - window.usedPercent) / rate
        let at = now.addingTimeInterval(minutes * 60)
        if let reset = window.resetsAt, at >= reset { return .staysUnder }
        return .hitsLimit(at: at)
    }

    /// Long windows (weekly, per-model weekly): average pace since the window began, which is
    /// steadier than a short fit for a 7-day window. Needs 6 hours of the window to have passed.
    public static func longWindow(_ w: UsageWindow, length: TimeInterval, now: Date) -> Result {
        guard let reset = w.resetsAt, reset > now else { return .unknown }
        let elapsed = length - reset.timeIntervalSince(now)
        guard elapsed >= 6 * 3600 else { return .unknown }
        if w.usedPercent >= 100 { return .hitsLimit(at: now) }
        let perSecond = w.usedPercent / elapsed
        guard perSecond > 0 else { return .staysUnder }
        let at = now.addingTimeInterval((100 - w.usedPercent) / perSecond)
        return at < reset ? .hitsLimit(at: at) : .staysUnder
    }

    /// Keeps the history small: last 6 hours, and a sample only when the value moved
    /// or five minutes passed.
    public static func append(_ s: UsageSample, to history: inout [UsageSample]) {
        if let last = history.last, last.pct == s.pct, last.reset == s.reset, s.t - last.t < 300 { return }
        history.append(s)
        let cutoff = s.t - 6 * 3600
        history.removeAll { $0.t < cutoff }
    }
}

// MARK: - Pace

public enum Pace {
    /// How far through its window a limit is (0…1): where usage would be if spent evenly.
    public static func elapsed(resetsAt: Date?, window: TimeInterval, now: Date) -> Double? {
        guard let resetsAt else { return nil }
        let left = resetsAt.timeIntervalSince(now)
        guard left > 0, left <= window + 60 else { return nil }
        return min(max(1 - left / window, 0), 1)
    }

    /// Positive: used more than an even pace (percentage points).
    public static func lead(usedPercent: Double, elapsed: Double) -> Double {
        usedPercent - elapsed * 100
    }
}

// MARK: - Per-session status (context, model, effort)

/// What one session's status line last reported.
public struct SessionStatus: Equatable, Sendable {
    /// Context window used, percent.
    public var context: Double?
    /// "Fable 5.2", "Opus 5.5" — the session's main model.
    public var model: String?
    /// "low" … "max"; nil when the model has no effort setting.
    public var effort: String?
    public var fast: Bool

    public init(context: Double? = nil, model: String? = nil, effort: String? = nil, fast: Bool = false) {
        self.context = context
        self.model = model
        self.effort = effort
        self.fast = fast
    }

    /// Reads the status-line input Claude Code passes on stdin.
    public static func from(statusLine json: [String: Any]) -> SessionStatus {
        let model = (json["model"] as? [String: Any])?["display_name"] as? String
        let effort = (json["effort"] as? [String: Any])?["level"] as? String
        let context = Fmt.double((json["context_window"] as? [String: Any])?["used_percentage"])
        return SessionStatus(context: context.map { $0.rounded() }, model: model?.isEmpty == true ? nil : model,
                             effort: effort?.isEmpty == true ? nil : effort, fast: (json["fast_mode"] as? Bool) ?? false)
    }

    public var json: [String: Any] {
        var o: [String: Any] = ["fast": fast]
        if let context { o["pct"] = context }
        if let model { o["model"] = model }
        if let effort { o["effort"] = effort }
        return o
    }

    public static func parse(_ o: [String: Any]) -> SessionStatus {
        SessionStatus(context: Fmt.double(o["pct"]), model: o["model"] as? String,
                      effort: o["effort"] as? String, fast: (o["fast"] as? Bool) ?? false)
    }
}

/// ~/.notch-island/usage/context/<session-id>.json, written by the status-line command:
/// `{"pct": 62, "model": "Fable 5.2", "effort": "high", "fast": false, "ts": …}`.
public enum ContextUsage {
    public static var directory: URL { NIPaths.usage.appendingPathComponent("context", isDirectory: true) }

    public static func url(for sessionId: String) -> URL {
        let safe = sessionId.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appendingPathComponent("\(safe).json")
    }

    /// session id → last reported status
    public static func loadAll(maxAge: TimeInterval = 86_400, now: Date = Date()) -> [String: SessionStatus] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var map: [String: SessionStatus] = [:]
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let ts = Fmt.double(o["ts"]), now.timeIntervalSince1970 - ts > maxAge {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            map[f.deletingPathExtension().lastPathComponent] = SessionStatus.parse(o)
        }
        return map
    }
}
