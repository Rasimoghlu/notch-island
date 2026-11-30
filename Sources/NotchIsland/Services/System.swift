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

    /// The GUI app (terminal, IDE) that `pid` runs under, found by walking up the parent chain.
    static func terminalApp(for pid: pid_t) -> NSRunningApplication? {
        var current: pid_t? = pid
        for _ in 0..<16 {
            guard let p = current, p > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular {
                return app
            }
            current = parentPid(of: p)
        }
        return nil
    }

    /// Brings the terminal that runs `pid` forward.
    @discardableResult
    static func focusTerminal(for pid: pid_t) -> Bool {
        terminalApp(for: pid)?.activate() ?? false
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
