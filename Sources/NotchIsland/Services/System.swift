import AppKit
import CoreServices
import NotchIslandCore

/// FSEvents with file-level events, delivered on the main queue after `latency`.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let handler: () -> Void

    init?(paths: [URL], latency: TimeInterval = 0.25, handler: @escaping () -> Void) {
        self.handler = handler
        let existing = paths.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue().handler()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &ctx, existing as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
    }

    deinit {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }
}

enum ProcessControl {
    static func parentPid(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 0 ? ppid : nil
    }

    /// The GUI app (terminal, IDE) that `pid` runs under, and for a JetBrains Air session the
    /// project it belongs to.
    struct Host {
        var app: NSRunningApplication
        var project: String?
    }

    /// Walks up the parent chain to the first regular app. A JetBrains Air session runs under
    /// an `air-session` supervisor that launchd owns (it outlives the IDE), so the chain never
    /// reaches the IDE: the IDE is named by the supervisor's path instead
    /// (…/JetBrains/WebStorm2026.3/…), and the project by its `--launch-session` JSON.
    static func host(for pid: pid_t) -> Host? {
        var current: pid_t? = pid
        for _ in 0..<16 {
            guard let p = current, p > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
                return Host(app: app)
            }
            if let path = executablePath(of: p), path.contains("air-session") {
                guard let ide = jetBrainsApp(forPath: path) else { return nil }
                return Host(app: ide, project: airProject(arguments(of: p)))
            }
            current = parentPid(of: p)
        }
        return nil
    }

    static func terminalApp(for pid: pid_t) -> NSRunningApplication? { host(for: pid)?.app }

    /// Brings the session forward: the project window of the IDE for an Air session, the tab
    /// that runs it in Terminal or iTerm2, else the app.
    @discardableResult
    static func focusTerminal(for pid: pid_t) -> Bool {
        guard let host = host(for: pid) else { return false }
        if let project = host.project, FileManager.default.fileExists(atPath: project), let ideURL = host.app.bundleURL {
            // Opening a project that is already open focuses its window.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([URL(fileURLWithPath: project, isDirectory: true)], withApplicationAt: ideURL,
                                    configuration: config)
            return true
        }
        let activated = host.app.activate()
        if let tty = tty(of: pid), let script = selectTabScript(bundleId: host.app.bundleIdentifier, tty: tty) {
            NSAppleScript(source: script)?.executeAndReturnError(nil)
        }
        return activated
    }

    /// "WebStorm2026.3" in the supervisor's path → the running WebStorm.
    static func jetBrainsApp(forPath path: String) -> NSRunningApplication? {
        let parts = path.split(separator: "/")
        guard let i = parts.firstIndex(of: "JetBrains"), i + 1 < parts.count else { return nil }
        let product = normalized(String(parts[i + 1].prefix(while: \.isLetter)))
        guard !product.isEmpty else { return nil }
        return NSWorkspace.shared.runningApplications.first { app in
            guard app.bundleIdentifier?.hasPrefix("com.jetbrains.") == true, let name = app.bundleURL?.deletingPathExtension().lastPathComponent
            else { return false }
            // "IntelliJIdea" ↔ "IntelliJ IDEA Ultimate.app"
            return normalized(name).hasPrefix(product)
        }
    }

    private static func normalized(_ s: String) -> String { s.lowercased().filter(\.isLetter) }

    /// `projectDirectory` from `air-session … host … --launch-session {json}`.
    static func airProject(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--launch-session"), i + 1 < args.count,
              let obj = (try? JSONSerialization.jsonObject(with: Data(args[i + 1].utf8))) as? [String: Any],
              let dir = obj["projectDirectory"] as? String, !dir.isEmpty else { return nil }
        return dir
    }

    static func executablePath(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// argv of another process of this user (KERN_PROCARGS2: argc, exec path, padding, argv…).
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }   // exec path
        while i < size, buf[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// "/dev/ttys003" for a process with a controlling terminal.
    static func tty(of pid: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let dev = info.kp_eproc.e_tdev
        guard dev != -1, let name = devname(dev, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// Selects the tab whose tty is `tty`. macOS asks once for permission to control the app.
    static func selectTabScript(bundleId: String?, tty: String) -> String? {
        let t = tty.filter { $0.isLetter || $0.isNumber || $0 == "/" }
        switch bundleId {
        case "com.apple.Terminal":
            return """
            tell application id "com.apple.Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is "\(t)" then
                            set selected of t to true
                            set index of w to 1
                            return
                        end if
                    end repeat
                end repeat
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(t)" then
                                select w
                                tell t to select
                                tell s to select
                                return
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            """
        default:
            return nil
        }
    }

    /// True when the terminal running `pid` is the frontmost app.
    static func isTerminalFrontmost(for pid: pid_t) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, let app = terminalApp(for: pid) else { return false }
        return front.processIdentifier == app.processIdentifier
    }
}

/// Seconds since the last keyboard/mouse/trackpad input. No permission needed.
enum UserActivity {
    static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}
