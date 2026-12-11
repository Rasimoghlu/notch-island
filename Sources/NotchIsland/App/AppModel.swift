import AppKit
import SwiftUI
import NotchIslandCore

struct IslandGeometry: Equatable {
    /// Hardware notch size, or the pill size on Macs without a notch.
    var notch: CGSize
    var hasNotch: Bool
}

/// A Claude session's live state for the "Now" card.
struct LiveSession: Identifiable, Equatable {
    struct Agent: Identifiable, Equatable {
        var id: String
        var description: String
        var type: String?
        var running: Bool
        /// What the subagent itself is doing right now.
        var step: LiveStep?
    }

    var id: String            // session id
    var project: String
    var pid: Int32
    var busy: Bool
    var activity: LiveActivity
    var agents: [Agent]
    /// Last time the session (or one of its running subagents) wrote to its transcript.
    var lastWrite: Date = .distantPast
}

/// One row of the Overview's attention feed.
struct FeedItem: Identifiable, Equatable {
    enum Kind: Int { case needsYou, stuck, failed, done, idle }
    var kind: Kind
    var agent: AgentInfo
    var live: LiveSession?
    /// Second line: the command, question, failure or Claude's own summary.
    var detail: String?

    var id: String { agent.id }
}

struct Feed: Equatable {
    /// Needs you, stuck, finished (with what happened), most urgent first.
    var attention: [FeedItem] = []
    /// Working normally: one line each.
    var working: [AgentInfo] = []

    /// The only session in the feed, if there is exactly one; its detail fills the spare room.
    var solo: AgentInfo? {
        attention.count + working.count == 1 ? (attention.first?.agent ?? working.first) : nil
    }
}

struct AgentInfo: Identifiable, Equatable {
    enum State: Int { case needsYou, thinking, done, idle }
    var id: String
    var name: String
    var tool: String
    var state: State
    var since: Date
    var pid: Int32
}

/// The single store. Owns the island state machine and every data source.
/// All mutation happens on the main actor; slow work (transcript and log scans) runs on `work`.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var island = IslandState()
    @Published var geometry = IslandGeometry(notch: CGSize(width: 185, height: 32), hasNotch: true)

    @Published private(set) var claudeUsage: UsageSnapshot?
    @Published private(set) var forecast: Forecast.Result = .unknown
    /// Tokens used in the current 5-hour window, from the session logs (fallback display).
    @Published private(set) var windowTokens: Double?
    @Published private(set) var sessions: [ClaudeSession] = []
    @Published private(set) var lastDone: [String: Date] = [:]
    /// Extra Overview height so every session row fits without scrolling (capped).
    var overviewExtra: CGFloat {
        let f = feed()
        return max(IslandLayout.feedExtra(attention: f.attention.map { $0.detail != nil }, working: f.working.count),
                   IslandLayout.usageExtra(modelLimits: modelLimits.count))
    }

    /// Weighted tokens per project in the current 5-hour window (largest first).
    @Published private(set) var projectShare: [(project: String, tokens: Double)] = []

    /// Per-model weekly limits (Fable, Opus, …) from Claude's usage endpoint.
    @Published private(set) var modelLimits: [ModelLimit] = []
    @Published private(set) var modelLimitsAt: Date?
    @Published private(set) var modelLimitsIssue: UsageAPI.Failure?
    private var modelLimitsInFlight = false
    private var modelLimitsTried: Date?
    /// Claude Code itself caches this endpoint for 5 minutes; asking more often gains nothing.
    static let modelLimitsInterval: TimeInterval = 300

    /// Every Claude session (all projects), keyed by session id, with what it is doing.
    @Published private(set) var live: [String: LiveSession] = [:]
    /// Transcript mtime → parsed activity, so quiet sessions are not re-parsed every tick.
    private var liveCache: [String: (mtime: Date, session: LiveSession)] = [:]
    /// session id → transcript file, found once.
    private var transcriptCache: [String: URL] = [:]
    /// Context-window use per Claude session id (from the status line).
    @Published private(set) var statusBySession: [String: SessionStatus] = [:]
    var contextBySession: [String: Double] { statusBySession.compactMapValues(\.context) }
    @Published private(set) var loopsEnabled = true
    /// The pointer is resting on the collapsed notch; it swells slightly before opening.
    @Published var hoverIntent = false
    /// 5-hour burn rate in percent per minute (from the forecast).
    @Published private(set) var burnRate: Double?

    let settings = AppSettings()
    private(set) var isDemo = false
    /// Demo only: sessions drawn as "needs you" without opening an alert.
    private var demoWaiting: Set<String> = []

    private let claudeProvider = ClaudeStatuslineProvider()
    private let logScanner = ClaudeLogScanner()
    /// 5-hour percent samples (last 6 h), persisted. Drives the forecast.
    @Published private(set) var history: [UsageSample] = []
    private var tokenStats: (window: Double, recent: Double)?

    /// Alerts held back while the user was away from the Mac.
    private var awayItems: [IslandAlert] = []
    private var awaySince: Date?
    private var returnTimer: DispatchSourceTimer?
    static let awayAfter: TimeInterval = 120

    private var limitWatch = LimitWatch()
    private var resetTimers: [DispatchWorkItem] = []

    private let work = DispatchQueue(label: "notch-island.work", qos: .utility)
    private var watchers: [FileWatcher] = []
    private var timer: DispatchSourceTimer?
    private var tickInterval: TimeInterval = 0
    private var tickCount = 0
    private var observers: [NSObjectProtocol] = []

    // MARK: - Lifecycle

    func start() {
        NIPaths.ensureDirectories()
        updateMotion()
        observeSystem()
        loadHistory()
        loadLimitWatch()
        loadModelLimits()
        HotKeys.shared.onAction = { [weak self] action in self?.hotKey(action) }
        reloadClaudeUsage()
        refreshSessions()
        drainEvents(startup: true)
        clearStaleResponses()
        watch()
        work.async { [logScanner] in logScanner.scan() }
        refreshModelLimits()
        updateSchedule()
    }

    private func watch() {
        let w: [FileWatcher?] = [
            FileWatcher(paths: [NIPaths.events]) { [weak self] in MainActor.assumeIsolated { self?.drainEvents() } },
            FileWatcher(paths: claudeProvider.watchedDirectories) { [weak self] in MainActor.assumeIsolated { self?.reloadClaudeUsage() } },
            FileWatcher(paths: [NIPaths.claudeSessions], latency: 0.4) { [weak self] in MainActor.assumeIsolated { self?.refreshSessions() } },
        ]
        watchers = w.compactMap { $0 }
    }

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMotion() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMotion() }
        })
    }

    private func updateMotion() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        loopsEnabled = !reduce && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    static let debug = ProcessInfo.processInfo.environment["NOTCH_ISLAND_DEBUG"] == "1"

    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: - State machine

    func send(_ input: IslandInput) {
        var next = island
        let effects = IslandMachine.reduce(&next, input)
        if next != island {
            let from = island.phase
            let to = next.phase
            withAnimation(animation(from: from, to: to)) { island = next }
            if Self.debug {
                FileHandle.standardError.write(Data("[island] \(input) → \(to) alerts=\(next.alerts.map(\.title))\n".utf8))
            }
            if from != to { phaseChanged(from: from, to: to) }
        }
        HotKeys.shared.setActive(settings.shortcutsEnabled && island.needsYou?.requestId != nil)
        for effect in effects {
            switch effect {
            case .scheduleAutoDismiss(let id, let after):
                guard !isDemo else { continue }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                    self?.send(.alertTimedOut(id))
                }
            }
        }
    }

    private func animation(from: IslandPhase, to: IslandPhase) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.18) }
        switch (from, to) {
        case (_, .alert) where from != .alert:
            return Motion.openHeightAlert
        case (_, .expanded):
            return Motion.openHeight
        default:
            return .spring(response: 0.26, dampingFraction: 0.9)
        }
    }

    private func phaseChanged(from: IslandPhase, to: IslandPhase) {
        if to == .expanded {
            refreshLive()
            scanLogs()
            refreshModelLimits()
        }
        updateSchedule()
    }

    // MARK: - Scheduling (3 s while expanded, 60 s otherwise)

    private func updateSchedule() {
        guard !isDemo else { return }
        let want: TimeInterval = island.phase == .expanded ? 3 : 60
        guard want != tickInterval else { return }
        tickInterval = want
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + want, repeating: want, leeway: .seconds(want >= 60 ? 10 : 1))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        t.resume()
        timer = t
    }

    private func tick() {
        tickCount += 1
        refreshSessions()
        let expanded = island.phase == .expanded
        if expanded {
            refreshLive()
            refreshModelLimits()
        }
        // The log scan feeds only the expanded card (opening it refreshes it at once).
        if expanded && tickCount % 10 == 0 { scanLogs() }
    }

    // MARK: - Usage

    private func reloadClaudeUsage() {
        guard !isDemo else { return }
        let status = ContextUsage.loadAll()
        if status != statusBySession { statusBySession = status }
        let snap = claudeProvider.load()
        claudeUsage = snap
        if let snap, let w = snap.fiveHour?.current(now: Date()) {
            let sample = UsageSample(t: snap.updatedAt.timeIntervalSince1970, pct: w.usedPercent,
                                     reset: w.resetsAt?.timeIntervalSince1970)
            let before = history.count
            Forecast.append(sample, to: &history)
            if history.count != before { saveHistory() }
        }
        recomputeForecast()
        evaluateLimits()
    }

    // MARK: - Limit alerts (80 / 90 / 95 %, and the reset)

    private func evaluateLimits() {
        guard !isDemo else { return }
        let now = Date()
        var signals = limitWatch.update(window: "claude.5h", usage: claudeUsage?.fiveHour?.current(now: now), now: now)
        signals += limitWatch.update(window: "claude.weekly", usage: claudeUsage?.weekly?.current(now: now), now: now)
        saveLimitWatch()
        scheduleResetTimers()
        for signal in signals { postLimitAlert(signal) }
    }

    private func postLimitAlert(_ signal: LimitWatch.Signal) {
        func label(_ window: String) -> String { window == "claude.5h" ? "5-hour" : "weekly" }
        switch signal {
        case let .crossed(window, threshold, percent, resetsAt):
            var subtitle = resetsAt.map { Fmt.resetsIn($0) } ?? ""
            if window == "claude.5h", case .hitsLimit(let at) = forecast {
                subtitle += " · at this pace full at \(Fmt.timeOfDay(at))"
            }
            present(IslandAlert(id: "limit-\(window)-\(threshold)-\(Int(resetsAt?.timeIntervalSince1970 ?? 0))",
                                    kind: threshold >= 95 ? .failed : .warning,
                                    title: "Claude \(label(window)) limit at \(Int(percent.rounded()))%",
                                    subtitle: subtitle))
        case let .reset(window):
            present(IslandAlert(id: "limit-reset-\(window)-\(Int(Date().timeIntervalSince1970))", kind: .done,
                                title: "Claude \(label(window)) limit reset",
                                subtitle: "Full limit available again"))
        }
    }

    /// One-shot timers at each warned window's reset time; no polling.
    private func scheduleResetTimers() {
        resetTimers.forEach { $0.cancel() }
        resetTimers = limitWatch.pendingResets.map { pending in
            let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.evaluateLimits() } }
            let delay = max(1, pending.at.timeIntervalSinceNow + 3)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
    }

    private func loadLimitWatch() {
        if let data = UserDefaults.standard.data(forKey: "limitWatch"),
           let w = try? JSONDecoder().decode(LimitWatch.self, from: data) { limitWatch = w }
    }

    private func saveLimitWatch() {
        if let data = try? JSONEncoder().encode(limitWatch) { UserDefaults.standard.set(data, forKey: "limitWatch") }
    }

    // MARK: - Presenting results (mute, away digest)

    /// Done / failed / warning alerts go through here. While muted they are dropped; while
    /// you are away from the Mac they are held and shown as one summary when you return.
    private func present(_ alert: IslandAlert) {
        if settings.isMuted { return }
        if UserActivity.idleSeconds >= Self.awayAfter {
            if awaySince == nil { awaySince = Date().addingTimeInterval(-UserActivity.idleSeconds) }
            awayItems.append(alert)
            watchForReturn()
            return
        }
        send(.alert(alert))
    }

    /// Polls idle time every 2 s, only while something is waiting to be shown.
    private func watchForReturn() {
        guard returnTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, UserActivity.idleSeconds < 3 else { return }
                self.returnTimer?.cancel()
                self.returnTimer = nil
                let away = Date().timeIntervalSince(self.awaySince ?? Date())
                if let digest = AwayDigest.make(self.awayItems, awayFor: away) { self.send(.alert(digest)) }
                self.awayItems = []
                self.awaySince = nil
            }
        }
        t.resume()
        returnTimer = t
    }

    // MARK: - Quiet rules

    /// Done/failed alerts are skipped while muted, or when the terminal that ran the job is
    /// already in front (you are looking at the result). "Needs you" is never skipped.
    private func shouldQuiet(pid: Int32?) -> Bool {
        guard settings.quietWhenTerminalFront, let pid else { return false }
        return ProcessControl.isTerminalFrontmost(for: pid)
    }

    func mute(for duration: TimeInterval?) {
        settings.mutedUntil = duration.map { Date().addingTimeInterval($0) }
    }

    private func hotKey(_ action: HotKeys.Action) {
        guard let alert = island.needsYou, alert.requestId != nil else { return }
        switch action {
        case .allow: if alert.questions == nil { answer(alert, allow: true) }
        case .deny: if alert.questions == nil { answer(alert, allow: false) }
        case .always: if alert.questions == nil, alert.alwaysAllow != nil { answer(alert, allow: true, always: true) }
        case .openTerminal: openTerminal(for: alert)
        }
    }

    // MARK: - Per-model limits (usage endpoint)

    /// At most every 5 minutes, and only when enabled. Runs on launch and while the island is open.
    func refreshModelLimits(force: Bool = false) {
        guard !isDemo, settings.modelLimitsEnabled, !modelLimitsInFlight else { return }
        if !force, let tried = modelLimitsTried, Date().timeIntervalSince(tried) < Self.modelLimitsInterval { return }
        modelLimitsInFlight = true
        modelLimitsTried = Date()
        work.async { [weak self] in
            let result = UsageAPI.fetch()
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelLimitsInFlight = false
                switch result {
                case .success(let (data, limits)):
                    try? AtomicFile.write(data, to: NIPaths.oauthUsageFile)
                    self.modelLimits = limits
                    self.modelLimitsAt = Date()
                    self.modelLimitsIssue = nil
                case .failure(let failure):
                    self.modelLimitsIssue = failure
                }
                if Self.debug {
                    FileHandle.standardError.write(Data("[models] \(self.modelLimits.map { "\($0.name)=\($0.usedPercent)" }) issue=\(String(describing: self.modelLimitsIssue))\n".utf8))
                }
            }
        }
    }

    /// Last good answer, so the rows show at once after a relaunch.
    private func loadModelLimits() {
        let url = NIPaths.oauthUsageFile
        guard settings.modelLimitsEnabled, let data = try? Data(contentsOf: url),
              let limits = OAuthUsage.parseModelLimits(data) else { return }
        modelLimits = limits
        modelLimitsAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
    }

    func modelLimitsSettingChanged() {
        if settings.modelLimitsEnabled {
            refreshModelLimits(force: true)
        } else {
            modelLimits = []
            modelLimitsAt = nil
            modelLimitsIssue = nil
        }
    }

    private func scanLogs() {
        guard !isDemo else { return }
        let scanner = logScanner
        let reset = claudeUsage?.fiveHour?.current().resetsAt
        work.async { [weak self] in
            scanner.scan()
            let now = Date()
            let windowStart = reset.map { $0.addingTimeInterval(-5 * 3600) } ?? now.addingTimeInterval(-5 * 3600)
            let stats = (window: scanner.tokens(since: windowStart), recent: scanner.tokens(since: now.addingTimeInterval(-30 * 60)))
            let share = scanner.tokensByProject(since: windowStart)
            DispatchQueue.main.async {
                guard let self else { return }
                self.projectShare = share
                self.tokenStats = stats
                self.windowTokens = stats.window
                self.recomputeForecast()
            }
        }
    }

    private func recomputeForecast() {
        guard !isDemo else { return }
        let now = Date()
        guard let w = claudeUsage?.fiveHour?.current(now: now) else { forecast = .unknown; return }
        var rate = Forecast.ratePerMinute(samples: history, currentReset: w.resetsAt, now: now)
        if rate == nil, let t = tokenStats {
            rate = Forecast.tokenRatePerMinute(currentPercent: w.usedPercent, tokensInWindow: t.window,
                                               tokensRecent: t.recent, recentMinutes: 30)
        }
        forecast = Forecast.project(window: w, ratePerMinute: rate, now: now)
        burnRate = rate
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: NIPaths.claudeHistoryFile),
              let h = try? JSONDecoder().decode([UsageSample].self, from: data) else { return }
        history = h
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            try? AtomicFile.write(data, to: NIPaths.claudeHistoryFile)
        }
    }

    // MARK: - Live activity ("Now" card)

    /// A subagent counts as running while its own transcript was written in the last 30 s.
    nonisolated static let agentQuietAfter: TimeInterval = 30

    func refreshLive() {
        guard !isDemo else { return }
        let chosen = Array(activeSessions.prefix(8))
        let cache = transcriptCache
        let parsed = liveCache
        work.async { [weak self] in
            var found: [String: URL] = [:]
            var fresh: [String: (mtime: Date, session: LiveSession)] = [:]
            for s in chosen {
                guard let url = cache[s.sessionId] ?? Self.findTranscript(s.sessionId) else { continue }
                found[s.sessionId] = url
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                // A quiet session whose transcript has not changed keeps its last parse.
                if !s.isBusy, let old = parsed[s.sessionId], old.mtime == mtime, old.session.busy == false {
                    fresh[s.sessionId] = old
                    continue
                }
                guard var live = Self.parseLive(s, transcript: url) else { continue }
                live.lastWrite = max(live.lastWrite, mtime)
                fresh[s.sessionId] = (mtime, live)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.transcriptCache.merge(found) { _, new in new }
                self.liveCache = fresh
                let result = fresh.mapValues(\.session)
                if result != self.live {
                    self.live = result
                    if Self.debug {
                        for l in result.values {
                            let agents = l.agents.map { "\($0.description)[\($0.running ? "running" : "done")]" }
                            FileHandle.standardError.write(Data("[live] \(l.project) busy=\(l.busy) now=\(l.activity.current?.title ?? "-") steps=\(l.activity.toolCalls) files=\(l.activity.filesChanged) agents=\(agents)\n".utf8))
                        }
                    }
                }
            }
        }
    }

    nonisolated private static func parseLive(_ s: ClaudeSession, transcript url: URL) -> LiveSession? {
        guard let tail = FileTail.read(url, bytes: 768 * 1024) else { return nil }
        let activity = LiveActivity.parse(tail: tail)
        let agentDir = url.deletingPathExtension().appendingPathComponent("subagents")
        var newest = Date.distantPast
        let agents = activity.agents.map { a -> LiveSession.Agent in
            var running = s.isBusy && !a.launched
            var step: LiveStep?
            if let id = a.agentId {
                let file = agentDir.appendingPathComponent("agent-\(id).jsonl")
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                running = running || Date().timeIntervalSince(mtime) < agentQuietAfter
                newest = max(newest, mtime)
                if running, let t = FileTail.read(file, bytes: 96 * 1024) { step = LiveActivity.lastStep(tail: t) }
            }
            return LiveSession.Agent(id: a.id, description: a.description, type: a.type, running: running, step: step)
        }
        return LiveSession(id: s.sessionId, project: s.project, pid: s.pid, busy: s.isBusy, activity: activity,
                           agents: agents, lastWrite: newest)
    }

    /// ~/.claude/projects/<any>/<session-id>.jsonl (the folder is named after the start directory).
    nonisolated static func findTranscript(_ sessionId: String) -> URL? {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: NIPaths.claudeProjects, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            let f = dir.appendingPathComponent("\(sessionId).jsonl")
            if fm.fileExists(atPath: f.path) { return f }
        }
        return nil
    }

    // MARK: - Sessions

    private func refreshSessions() {
        guard !isDemo else { return }
        let fresh = ClaudeSession.loadAll()
        let wasBusy = Set(sessions.filter(\.isBusy).map(\.sessionId))
        for s in fresh where s.isBusy && !wasBusy.contains(s.sessionId) {
            send(.sessionResumed(s.sessionId))
        }
        if fresh != sessions { sessions = fresh }
        send(.busyChanged(settings.showWorking && fresh.contains(where: \.isBusy)))
    }

    func settingsChanged() {
        send(.busyChanged(settings.showWorking && sessions.contains(where: \.isBusy)))
    }

    /// An idle session with nothing new for this long is a forgotten tab: kept out of the list.
    static let staleAfter: TimeInterval = 30 * 60

    /// Sessions worth showing: working, waiting on you, finished recently, or idle for less
    /// than 30 minutes. Forgotten tabs and exiting processes stay hidden.
    var activeSessions: [ClaudeSession] {
        let now = Date()
        let waiting = Set(island.alerts.filter { $0.kind == .needsYou }.compactMap(\.sessionId))
        return sessions.filter { s in
            s.isBusy || waiting.contains(s.sessionId) || demoWaiting.contains(s.sessionId)
                || now.timeIntervalSince(max(s.statusSince, lastDone[s.sessionId] ?? .distantPast)) < Self.staleAfter
        }
    }

    var agents: [AgentInfo] {
        let now = Date()
        return activeSessions.map { s -> AgentInfo in
            var state = AgentInfo.State.idle
            var since = s.statusSince
            if let a = island.alerts.first(where: { $0.kind == .needsYou && $0.sessionId == s.sessionId }) {
                state = .needsYou
                since = a.createdAt
            } else if demoWaiting.contains(s.sessionId) {
                state = .needsYou
            } else if s.isBusy {
                state = .thinking
            } else if let done = lastDone[s.sessionId], now.timeIntervalSince(done) < 600 {
                state = .done
                since = done
            }
            return AgentInfo(id: s.sessionId, name: s.project, tool: "Claude Code", state: state, since: since, pid: s.pid)
        }
        .sorted { ($0.state.rawValue, -$0.since.timeIntervalSince1970) < ($1.state.rawValue, -$1.since.timeIntervalSince1970) }
    }

    // MARK: - Attention feed

    /// A working session that has written nothing for this long is flagged as possibly stuck.
    static let stuckAfter: TimeInterval = 5 * 60

    func isStuck(_ live: LiveSession?, now: Date = Date()) -> Bool {
        guard let live, live.busy, live.lastWrite > .distantPast else { return false }
        return now.timeIntervalSince(live.lastWrite) >= Self.stuckAfter && !live.agents.contains(where: \.running)
    }

    func feed(now: Date = Date()) -> Feed {
        var feed = Feed()
        for agent in agents {
            let l = live[agent.id]
            switch agent.state {
            case .needsYou:
                let alert = island.alerts.first { $0.kind == .needsYou && $0.sessionId == agent.id }
                let detail = alert?.questions?.first?.question ?? needsYouDetail(for: agent.id) ?? alert?.detail
                feed.attention.append(FeedItem(kind: .needsYou, agent: agent, live: l, detail: detail))
            case .thinking:
                if isStuck(l, now: now) {
                    feed.attention.append(FeedItem(kind: .stuck, agent: agent, live: l, detail: l?.activity.current?.title))
                } else {
                    feed.working.append(agent)
                }
            case .done, .idle:
                if let failure = l?.activity.lastCommandFailure {
                    feed.attention.append(FeedItem(kind: .failed, agent: agent, live: l, detail: failure))
                } else if let summary = l?.activity.summary {
                    feed.attention.append(FeedItem(kind: .done, agent: agent, live: l, detail: "\u{201C}\(summary)\u{201D}"))
                } else {
                    feed.attention.append(FeedItem(kind: .idle, agent: agent, live: l, detail: nil))
                }
            }
        }
        feed.attention.sort { a, b in
            a.kind.rawValue != b.kind.rawValue ? a.kind.rawValue < b.kind.rawValue : a.agent.since > b.agent.since
        }
        return feed
    }

    // MARK: - Events → alerts

    private func drainEvents(startup: Bool = false) {
        guard !isDemo else { return }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: NIPaths.events, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files {
            let data = try? Data(contentsOf: f)
            try? fm.removeItem(at: f)
            if let data, let event = AgentEvent.decode(data) { handle(event) }
        }
    }

    /// Answers nobody picked up (the hook timed out or was killed).
    private func clearStaleResponses() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: NIPaths.responses, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
    }

    private func handle(_ e: AgentEvent) {
        let age = Date().timeIntervalSince(e.date)
        let project = e.project ?? ""
        switch e.kind {
        case .permission:
            guard age < 60, let rid = e.requestId else { return }
            let deadline = e.deadline.map { Date(timeIntervalSince1970: $0) }
            if let deadline, deadline <= Date() { return }
            var alert = IslandAlert(id: e.id, kind: .needsYou, title: e.title ?? "Claude needs permission",
                                    subtitle: project, detail: e.command ?? e.tool, sessionId: e.sessionId,
                                    requestId: rid, cwd: e.cwd, createdAt: e.date)
            if let qs = e.questions, !qs.isEmpty {
                alert.questions = qs
                alert.detail = nil
            }
            alert.deadline = deadline
            alert.alwaysAllow = e.alwaysAllow
            send(.alert(alert))
            // The hook says when it stops waiting. If it was killed before saying so, the
            // card must not stay up asking for an answer nobody reads.
            if let deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(1, deadline.timeIntervalSinceNow + 2)) { [weak self] in
                    MainActor.assumeIsolated { self?.send(.requestResolved(rid)) }
                }
            }

        case .permissionResolved:
            if let rid = e.requestId { send(.requestResolved(rid)) }

        case .needsYou:
            guard age < 120 else { return }
            send(.alert(IslandAlert(id: e.id, kind: .needsYou, title: e.title ?? "Claude needs you",
                                    subtitle: project, detail: e.message, sessionId: e.sessionId, cwd: e.cwd,
                                    createdAt: e.date)))

        case .done:
            if let sid = e.sessionId { lastDone[sid] = e.date }
            guard age < 120, !shouldQuiet(pid: sessionPid(e.sessionId)) else { return }
            var parts = [project]
            if let n = e.filesChanged, n > 0 { parts.append(n == 1 ? "1 file changed" : "\(n) files changed") }
            if let ms = e.durationMs { parts.append(Fmt.minutes(Double(ms) / 1000)) }
            present(IslandAlert(id: e.id, kind: .done, title: e.title ?? "Claude finished",
                                subtitle: parts.filter { !$0.isEmpty }.joined(separator: " · "),
                                sessionId: e.sessionId, cwd: e.cwd, createdAt: e.date))

        case .failed:
            guard age < 120, !shouldQuiet(pid: sessionPid(e.sessionId)) else { return }
            let parts = [project, e.message.map { Fmt.truncate($0, 60) } ?? ""].filter { !$0.isEmpty }
            present(IslandAlert(id: e.id, kind: .failed, title: e.title ?? "Claude stopped with an error",
                                subtitle: parts.joined(separator: " · "), sessionId: e.sessionId,
                                cwd: e.cwd, createdAt: e.date))

        case .unknown:
            return
        }
    }

    private func sessionPid(_ sessionId: String?) -> Int32? {
        guard let sessionId else { return nil }
        return sessions.first { $0.sessionId == sessionId }?.pid
    }

    // MARK: - Alert actions

    func answer(_ alert: IslandAlert, allow: Bool, always: Bool = false) {
        guard let rid = alert.requestId else { return }
        if !isDemo {
            let response = PermissionResponse(decision: always ? .always : allow ? .allow : .deny)
            if let data = try? JSONEncoder().encode(response) {
                try? AtomicFile.write(data, to: PermissionResponse.url(for: rid))
            }
        }
        send(.requestResolved(rid))
    }

    /// AskUserQuestion: question text → chosen label(s). Claude continues with these answers.
    func answer(_ alert: IslandAlert, answers: [String: String]) {
        guard let rid = alert.requestId else { return }
        if !isDemo, let data = try? JSONEncoder().encode(PermissionResponse(decision: .allow, answers: answers)) {
            try? AtomicFile.write(data, to: PermissionResponse.url(for: rid))
        }
        send(.requestResolved(rid))
    }

    /// Stop waiting on the island: Claude Code shows its own prompt right away, and the
    /// terminal comes to the front.
    func answerInTerminal(_ alert: IslandAlert) {
        if let rid = alert.requestId {
            if !isDemo, let data = try? JSONEncoder().encode(PermissionResponse(decision: .terminal)) {
                try? AtomicFile.write(data, to: PermissionResponse.url(for: rid))
            }
            send(.requestResolved(rid))
        }
        if let pid = alert.pid ?? sessions.first(where: { $0.sessionId == alert.sessionId })?.pid {
            ProcessControl.focusTerminal(for: pid)
        }
    }

    func openTerminal(for alert: IslandAlert) {
        if alert.questions != nil { answerInTerminal(alert); return }
        if let pid = alert.pid ?? sessions.first(where: { $0.sessionId == alert.sessionId })?.pid {
            ProcessControl.focusTerminal(for: pid)
        }
        if alert.requestId == nil { send(.dismissAlert(alert.id)) }
    }

    /// The command or message a waiting session is asking about.
    func needsYouDetail(for sessionId: String) -> String? {
        if isDemo && demoWaiting.contains(sessionId) { return "rm -rf build/ && npm ci" }
        let alert = island.alerts.first { $0.kind == .needsYou && $0.sessionId == sessionId }
        return alert?.detail.flatMap { $0.isEmpty ? nil : $0 }
    }

    func focus(_ agent: AgentInfo) {
        ProcessControl.focusTerminal(for: agent.pid)
    }

    // MARK: - App icons (terminal / IDE that runs a session or command)

    private var iconCache: [Int32: NSImage] = [:]

    func appIcon(forPid pid: Int32?) -> NSImage? {
        if isDemo { return NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app") }
        guard let pid, pid > 0 else { return nil }
        if let cached = iconCache[pid] { return cached }
        let icon = ProcessControl.terminalApp(for: pid)?.icon
        if let icon {
            if iconCache.count > 64 { iconCache.removeAll() }
            iconCache[pid] = icon
        }
        return icon
    }

    func sessionPidFor(_ sessionId: String?) -> Int32? { sessionPid(sessionId) }

    // MARK: - Working-dot pulse follows the burn rate

    /// Seconds per pulse: calm when on pace, faster when spending ahead of the window.
    var pulsePeriod: Double {
        guard let five = claudeUsage?.fiveHour?.current(),
              let elapsed = Pace.elapsed(resetsAt: five.resetsAt, window: 5 * 3600, now: Date()) else { return 1.6 }
        let lead = Pace.lead(usedPercent: five.usedPercent, elapsed: elapsed)
        switch lead {
        case 15...: return 0.75
        case 5..<15: return 1.1
        case ..<(-5): return 2.2
        default: return 1.6
        }
    }

    // MARK: - Header text

    struct HeaderStatus {
        var title: String
        var detail: String
        var color: Color
        var pulsing: Bool
    }

    /// One line, Claude only. With several projects it names them instead of saying "N sessions".
    func headerStatus(now: Date) -> HeaderStatus {
        let active = activeSessions
        let busy = active.filter(\.isBusy)
        func names(_ list: [ClaudeSession]) -> String {
            let unique = list.map(\.project).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return unique.count <= 2 ? unique.joined(separator: ", ") : "\(unique[0]), \(unique[1]) +\(unique.count - 2)"
        }
        if let n = island.needsYou {
            return HeaderStatus(title: n.questions != nil ? "Claude is asking" : "Claude needs you", detail: n.subtitle, color: Theme.amber, pulsing: true)
        }
        if busy.count == 1, let s = busy.first {
            return HeaderStatus(title: "Claude is working", detail: "\(s.project) · \(Fmt.minutes(now.timeIntervalSince(s.statusSince)))",
                                color: Theme.amber, pulsing: true)
        }
        if busy.count > 1 {
            return HeaderStatus(title: "\(busy.count) working", detail: names(busy), color: Theme.amber, pulsing: true)
        }
        if !active.isEmpty {
            return HeaderStatus(title: "Claude is idle", detail: names(active), color: Theme.idleDot, pulsing: false)
        }
        return HeaderStatus(title: "No Claude sessions", detail: "", color: Theme.idleDot, pulsing: false)
    }
}

// MARK: - Demo data (for screenshots: `NotchIsland --demo overview`)

extension AppModel {
    func loadDemo(_ name: String) {
        isDemo = true
        let now = Date()
        claudeUsage = UsageSnapshot(providerID: "claude",
                                    fiveHour: UsageWindow(usedPercent: 68, resetsAt: now.addingTimeInterval(102 * 60)),
                                    weekly: UsageWindow(usedPercent: 83, resetsAt: now.addingTimeInterval(2.9 * 86400)),
                                    updatedAt: now)
        forecast = .hitsLimit(at: now.addingTimeInterval(96 * 60))
        modelLimits = [ModelLimit(name: "Fable", usedPercent: 57, resetsAt: now.addingTimeInterval(3 * 86400)),
                       ModelLimit(name: "Opus", usedPercent: 23, resetsAt: now.addingTimeInterval(3 * 86400))]
        modelLimitsAt = now
        sessions = [
            ClaudeSession(pid: 11, sessionId: "a", cwd: "/x/ade-frontend", status: "busy", updatedAt: now, statusSince: now.addingTimeInterval(-60)),
            ClaudeSession(pid: 12, sessionId: "b", cwd: "/x/ade-backend", status: "busy", updatedAt: now, statusSince: now.addingTimeInterval(-180)),
            ClaudeSession(pid: 13, sessionId: "c", cwd: "/x/docs", status: "idle", updatedAt: now, statusSince: now.addingTimeInterval(-120)),
            ClaudeSession(pid: 14, sessionId: "d", cwd: "/x/infra", status: "idle", updatedAt: now, statusSince: now.addingTimeInterval(-540)),
            ClaudeSession(pid: 15, sessionId: "e", cwd: "/x/web", status: "idle", updatedAt: now, statusSince: now.addingTimeInterval(-240)),
            ClaudeSession(pid: 16, sessionId: "f", cwd: "/x/payments", status: "busy", updatedAt: now, statusSince: now.addingTimeInterval(-900)),
        ]
        projectShare = [("ade-backend", 610_000), ("payments", 250_000), ("ade-frontend", 90_000), ("docs", 50_000)]
        lastDone = ["c": now.addingTimeInterval(-120), "e": now.addingTimeInterval(-240), "d": now.addingTimeInterval(-540)]
        statusBySession = ["a": SessionStatus(context: 34, model: "Opus 5.5", effort: "medium"),
                           "b": SessionStatus(context: 83, model: "Fable 5.2", effort: "high"),
                           "c": SessionStatus(context: 12, model: "Opus 5.5", effort: "low", fast: true),
                           "d": SessionStatus(context: 41, model: "Fable 5.2", effort: "xhigh"),
                           "e": SessionStatus(context: 22, model: "Sonnet 5.5", effort: "medium"),
                           "f": SessionStatus(context: 67, model: "Fable 5.2", effort: "max")]
        claudeUsage?.fiveHour?.resetsAt = now.addingTimeInterval(150 * 60) // 50% of the window passed, 68% used
        burnRate = 0.62
        let demoLive = [
            LiveSession(id: "b", project: "ade-backend", pid: 12, busy: true,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-252), steps: [
                            LiveStep(id: "1a", kind: .plan, title: "Planning the port scanner refactor", pending: false),
                            LiveStep(id: "1b", kind: .run, title: "swift build", pending: false),
                            LiveStep(id: "1", kind: .read, title: "Reading Ports.swift", pending: false),
                            LiveStep(id: "2", kind: .search, title: "Searching DockerPorts", pending: false),
                            LiveStep(id: "3", kind: .agent, title: "Agent: Review the diff", pending: false),
                            LiveStep(id: "4", kind: .edit, title: "Editing Cards.swift", pending: true),
                        ], filesChanged: 6, toolCalls: 42),
                        agents: [
                            .init(id: "a1", description: "Review the diff", type: "code-reviewer", running: true,
                                  step: LiveStep(id: "s", kind: .read, title: "Reading Usage.swift", pending: true)),
                            .init(id: "a2", description: "Compare notch apps", type: "web-fetch", running: false, step: nil),
                        ], lastWrite: now),
            LiveSession(id: "a", project: "ade-frontend", pid: 11, busy: true,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-60), steps: [
                            LiveStep(id: "5", kind: .run, title: "Run the unit tests", pending: true),
                        ], filesChanged: 0, toolCalls: 3),
                        agents: [], lastWrite: now.addingTimeInterval(-5)),
            LiveSession(id: "f", project: "payments", pid: 16, busy: true,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-900), steps: [
                            LiveStep(id: "9", kind: .run, title: "Run the integration tests", pending: true),
                        ], filesChanged: 3, toolCalls: 18),
                        agents: [], lastWrite: now.addingTimeInterval(-490)),
            LiveSession(id: "e", project: "web", pid: 15, busy: false,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-600), steps: [
                            LiveStep(id: "8", kind: .edit, title: "Editing Header.tsx", pending: false),
                        ], filesChanged: 4, toolCalls: 22,
                        summary: "Moved the header into its own component; the build and all 48 tests pass."),
                        agents: []),
            LiveSession(id: "c", project: "docs", pid: 13, busy: false,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-400), steps: [
                            LiveStep(id: "6", kind: .write, title: "Writing setup.md", pending: false),
                        ], filesChanged: 2, toolCalls: 9),
                        agents: []),
            LiveSession(id: "d", project: "infra", pid: 14, busy: false,
                        activity: LiveActivity(turnStart: now.addingTimeInterval(-1600), steps: [
                            LiveStep(id: "7", kind: .run, title: "terraform plan", pending: false),
                        ], filesChanged: 0, toolCalls: 4, summary: "The plan fails on the new bucket policy.",
                        failedCommands: 2, lastCommandFailure: "terraform plan · exit 1"),
                        agents: []),
        ]
        live = Dictionary(uniqueKeysWithValues: demoLive.map { ($0.id, $0) })
        // A plausible 2.5 h of usage for the forecast: slow start, then a steeper climb.
        if let reset = claudeUsage?.fiveHour?.resetsAt {
            let start = reset.addingTimeInterval(-5 * 3600).timeIntervalSince1970
            let points: [(Double, Double)] = [(0, 0), (20, 6), (45, 12), (70, 19), (95, 31), (110, 44), (125, 55), (140, 63), (150, 68)]
            history = points.map { UsageSample(t: start + $0.0 * 60, pct: $0.1, reset: reset.timeIntervalSince1970) }
        }

        switch name {
        case "idle":
            sessions = []
        case "compact":
            send(.busyChanged(true))
        case "settings", "overview", "single":
            if name == "single" { sessions = [sessions[1]] }
            send(.busyChanged(true))
            send(.selectTab(IslandTab(rawValue: name) ?? .overview))
            send(.setPinned(true))
            if name == "overview" { demoWaiting = ["c"] }
        case "needs":
            var p = IslandAlert(id: "p", kind: .needsYou, title: "Claude needs permission", subtitle: "ade-backend",
                                detail: "docker compose down -v", sessionId: "b", requestId: "r")
            p.alwaysAllow = "Always allow docker compose commands in ade-backend"
            send(.alert(p))
        case "question":
            var q = IslandAlert(id: "q", kind: .needsYou, title: "Claude is asking", subtitle: "ade-backend",
                                sessionId: "b", requestId: "rq")
            q.questions = [
                ClaudeQuestion(question: "Which database should the new audit log use?", header: "Storage", options: [
                    .init(label: "Postgres (Recommended)", description: "Same cluster as the rest of the app; one more table"),
                    .init(label: "ClickHouse", description: "Fast for large append-only logs; one more service to run"),
                    .init(label: "SQLite file", description: "Simplest; fine below a few million rows"),
                ]),
                ClaudeQuestion(question: "Which events should be logged?", header: "Scope", options: [
                    .init(label: "Logins"), .init(label: "Permission changes"), .init(label: "Exports"),
                ], multiSelect: true),
            ]
            q.deadline = now.addingTimeInterval(21)
            send(.alert(q))
        case "limits":
            send(.alert(IslandAlert(id: "w1", kind: .warning, title: "Claude weekly limit at 84%", subtitle: "Resets in 13h 50m")))
            send(.alert(IslandAlert(id: "w2", kind: .failed, title: "Claude 5-hour limit at 95%",
                                    subtitle: "Resets in 1h 12m · at this pace full at 15:20")))
            send(.alert(IslandAlert(id: "w3", kind: .done, title: "Claude 5-hour limit reset", subtitle: "Full limit available again")))
        case "done":
            send(.alert(IslandAlert(id: "d", kind: .done, title: "Claude finished", subtitle: "ade-backend · 6 files changed · 4 min")))
            send(.alert(IslandAlert(id: "f", kind: .failed, title: "npm run build failed", subtitle: "ade-frontend · exit 1 · 2:14")))
        default:
            break
        }
    }
}
