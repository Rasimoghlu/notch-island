import Foundation
import NotchIslandCore

// notch-hook — called by Claude Code, never by the user directly.
//
//   notch-hook claude Notification|Stop|StopFailure|PermissionRequest   (hook JSON on stdin)
//   notch-hook statusline                                              (status-line JSON on stdin)
//
// Rules: always exit 0 (exit code 2 would block Claude), print nothing unless Claude
// should read it, and stay silent when the app is not running.

setvbuf(stdout, nil, _IOFBF, 0)

let args = Array(CommandLine.arguments.dropFirst())

func readStdin() -> [String: Any] {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
}

func emit(_ event: AgentEvent) {
    try? EventWriter.write(event)
}

func printJSON(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}

// MARK: - Claude Code hooks

func describeTool(_ name: String, _ input: [String: Any]) -> String {
    for key in ["command", "file_path", "notebook_path", "url", "pattern", "path", "query"] {
        if let v = input[key] as? String, !v.isEmpty { return v }
    }
    return name
}

func claudeHook(_ event: String) {
    let json = readStdin()
    guard AppLiveness.runningPid() != nil else { return }
    let sid = json["session_id"] as? String
    let cwd = json["cwd"] as? String

    switch event {
    case "Notification":
        // The idle reminder follows a Stop we already announced.
        if (json["notification_type"] as? String) == "idle_prompt" { return }
        let message = (json["message"] as? String) ?? "Claude is waiting for you"
        let title = message.localizedCaseInsensitiveContains("permission") ? "Claude needs permission" : "Claude needs you"
        emit(AgentEvent(source: "claude", kind: .needsYou, sessionId: sid, cwd: cwd, title: title, message: message))

    case "Stop":
        var summary = TurnSummary(duration: nil, filesChanged: 0)
        if let path = json["transcript_path"] as? String {
            summary = TurnSummary.read(transcript: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        emit(AgentEvent(source: "claude", kind: .done, sessionId: sid, cwd: cwd, title: "Claude finished",
                        durationMs: summary.duration.map { Int($0 * 1000) }, filesChanged: summary.filesChanged))

    case "StopFailure":
        let reason = ["error", "message", "reason", "error_type"].lazy.compactMap { json[$0] as? String }.first
        emit(AgentEvent(source: "claude", kind: .failed, sessionId: sid, cwd: cwd,
                        title: "Claude stopped with an error", message: reason))

    case "PermissionRequest":
        permissionRequest(json, sid: sid, cwd: cwd)

    default:
        return
    }
}

/// Clears the notch's card for one request, at most once (the signal handler and the wait
/// loop can race).
final class Resolver: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let event: AgentEvent

    init(sid: String?, cwd: String?, requestId: String) {
        event = AgentEvent(source: "claude", kind: .permissionResolved, sessionId: sid, cwd: cwd, requestId: requestId)
    }

    func resolve() {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        emit(event)
    }
}

/// Claude Code may stop the hook (the session is interrupted or closed): clear the card first.
func resolveOnSignals(_ resolver: Resolver) -> [DispatchSourceSignal] {
    [SIGTERM, SIGINT, SIGHUP].map { sig in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler {
            resolver.resolve()
            exit(0)
        }
        source.resume()
        return source
    }
}

/// Shows Allow/Deny in the notch and waits for the answer. On timeout (or if the app quits)
/// it prints nothing, so Claude Code falls back to its normal terminal prompt. Claude Code
/// shows that prompt in the terminal at the same time; an answer given there ends the wait.
func permissionRequest(_ json: [String: Any], sid: String?, cwd: String?) {
    let requestId = UUID().uuidString.lowercased()
    let tool = (json["tool_name"] as? String) ?? "tool"
    let input = (json["tool_input"] as? [String: Any]) ?? [:]
    let env = ProcessInfo.processInfo.environment
    // AskUserQuestion: Claude is asking, not asking for permission. The island shows the
    // questions and their options; the answer goes back as `answers` in the tool input.
    let questions = tool == "AskUserQuestion" ? ClaudeQuestion.parse(toolInput: input) : []
    let asking = !questions.isEmpty
    // "Yes, and don't ask again": offered only when Claude Code itself offers it.
    let always = asking ? [] : AlwaysAllow.suggestions(hookInput: json)
    // Reading questions takes longer than Allow/Deny. Both stay under the hook's 30 s limit.
    let timeout = asking
        ? Double(env["NOTCH_ISLAND_QUESTION_TIMEOUT"] ?? "") ?? 27
        : Double(env["NOTCH_ISLAND_PERMISSION_TIMEOUT"] ?? "") ?? 20
    let deadline = Date().addingTimeInterval(timeout)

    if asking {
        emit(AgentEvent(source: "claude", kind: .permission, sessionId: sid, cwd: cwd,
                        title: "Claude is asking", message: questions[0].question, tool: tool,
                        requestId: requestId, questions: questions, deadline: deadline.timeIntervalSince1970))
    } else {
        emit(AgentEvent(source: "claude", kind: .permission, sessionId: sid, cwd: cwd,
                        title: "Claude needs permission", message: tool, command: describeTool(tool, input),
                        tool: tool, requestId: requestId, deadline: deadline.timeIntervalSince1970,
                        alwaysAllow: AlwaysAllow.label(always, cwd: cwd)))
    }

    let resolver = Resolver(sid: sid, cwd: cwd, requestId: requestId)
    let signals = resolveOnSignals(resolver)
    defer { signals.forEach { $0.cancel() } }
    let parent = getppid()
    let watch = (json["transcript_path"] as? String).map {
        AnswerWatch(transcript: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath), tool: tool, input: input)
    }

    let responseURL = PermissionResponse.url(for: requestId)
    var polls = 0
    while Date() < deadline {
        // A half-written file fails to decode: keep polling and only delete a valid answer.
        if let data = try? Data(contentsOf: responseURL),
           let response = try? JSONDecoder().decode(PermissionResponse.self, from: data) {
            try? FileManager.default.removeItem(at: responseURL)
            switch response.decision {
            case .terminal:
                break   // print nothing: Claude Code shows its own prompt now
            case .allow:
                var decision: [String: Any] = ["behavior": "allow"]
                if asking, let answers = response.answers, !answers.isEmpty {
                    decision["updatedInput"] = ClaudeQuestion.answeredInput(input, answers: answers)
                }
                printJSON(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
            case .always:
                // Claude Code's own suggestions, sent back as they came: it saves the rule.
                var decision: [String: Any] = ["behavior": "allow"]
                if !always.isEmpty { decision["updatedPermissions"] = always }
                printJSON(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
            case .deny:
                printJSON(["hookSpecificOutput": ["hookEventName": "PermissionRequest",
                                                  "decision": ["behavior": "deny", "message": "Denied from Notch Island."]]])
            }
            resolver.resolve()
            return
        }
        usleep(150_000)
        polls += 1
        // Answered in the terminal, or Claude Code is gone: nobody reads our answer any more.
        if polls % 2 == 0, watch?.answered() == true { break }
        if getppid() != parent { break }
        if polls % 20 == 0, AppLiveness.runningPid() == nil { break }
    }
    resolver.resolve()
}

// MARK: - Status line

/// Saves `rate_limits` for the app, then prints a status line (or runs the user's previous one).
func statusline() {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let json = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    let model = ((json["model"] as? [String: Any])?["display_name"] as? String) ?? "Claude"
    let rateLimits = json["rate_limits"] as? [String: Any]

    if let rateLimits {
        saveUsage(rateLimits, model: model)
    }
    if let sid = json["session_id"] as? String {
        saveSessionStatus(sessionId: sid, SessionStatus.from(statusLine: json))
    }

    if let chain = try? String(contentsOf: NIPaths.statuslineChainFile, encoding: .utf8),
       !chain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        runChained(chain, input: data)
        return
    }

    var parts = [model]
    if let five = (rateLimits?["five_hour"] as? [String: Any]).flatMap({ Fmt.double($0["used_percentage"]) }) {
        parts.append("5h \(Int(five.rounded()))%")
    }
    if let week = (rateLimits?["seven_day"] as? [String: Any]).flatMap({ Fmt.double($0["used_percentage"]) }) {
        parts.append("wk \(Int(week.rounded()))%")
    }
    if let dir = (json["workspace"] as? [String: Any])?["current_dir"] as? String, let p = Fmt.project(dir) {
        parts.append(p)
    }
    print(parts.joined(separator: " · "))
}

func saveUsage(_ rateLimits: [String: Any], model: String) {
    NIPaths.ensureDirectories()
    let url = NIPaths.claudeUsageFile
    let newLimits = (try? JSONSerialization.data(withJSONObject: rateLimits, options: [.sortedKeys])) ?? Data()
    // The status line re-renders often: rewrite only when the numbers change or every minute.
    if let old = try? Data(contentsOf: url),
       let obj = (try? JSONSerialization.jsonObject(with: old)) as? [String: Any],
       let oldLimits = obj["rate_limits"],
       let oldData = try? JSONSerialization.data(withJSONObject: oldLimits, options: [.sortedKeys]),
       oldData == newLimits,
       let ts = Fmt.double(obj["ts"]), Date().timeIntervalSince1970 - ts < 60 {
        return
    }
    let out: [String: Any] = ["ts": Date().timeIntervalSince1970, "model": model, "rate_limits": rateLimits]
    if let data = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]) {
        try? AtomicFile.write(data, to: url)
    }
}

/// Per-session context-window use, rewritten only when the whole-number percent changes.
/// Context, model and effort for this session. Rewritten only when something changed (or
/// every 10 min, so the app can tell a live session from a stale file).
func saveSessionStatus(sessionId: String, _ status: SessionStatus) {
    let url = ContextUsage.url(for: sessionId)
    try? FileManager.default.createDirectory(at: ContextUsage.directory, withIntermediateDirectories: true)
    var merged = status
    if let old = try? Data(contentsOf: url),
       let o = (try? JSONSerialization.jsonObject(with: old)) as? [String: Any] {
        let previous = SessionStatus.parse(o)
        // Early renders carry no context yet; keep the last known value.
        if merged.context == nil { merged.context = previous.context }
        if previous == merged, let ts = Fmt.double(o["ts"]), Date().timeIntervalSince1970 - ts < 600 { return }
    }
    var out = merged.json
    out["ts"] = Date().timeIntervalSince1970
    if let data = try? JSONSerialization.data(withJSONObject: out) {
        try? AtomicFile.write(data, to: url)
    }
}

func runChained(_ command: String, input: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", command]
    let stdin = Pipe()
    p.standardInput = stdin
    p.standardOutput = FileHandle.standardOutput
    p.standardError = FileHandle.standardError
    guard (try? p.run()) != nil else { return }
    stdin.fileHandleForWriting.write(input)
    try? stdin.fileHandleForWriting.close()
    p.waitUntilExit()
}

// MARK: - Entry

switch args.first {
case "claude" where args.count >= 2:
    claudeHook(args[1])
case "statusline":
    statusline()
case "version":
    print("notch-hook 1")
default:
    FileHandle.standardError.write(Data("usage: notch-hook claude <Event> | statusline | version\n".utf8))
}
fflush(stdout)
exit(0)
