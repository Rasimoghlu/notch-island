import Foundation
import NotchIslandCore
import ServiceManagement

/// The few user preferences, stored in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Show the compact "working" notch while Claude runs.
    @Published var showWorking: Bool {
        didSet { defaults.set(showWorking, forKey: "showWorking") }
    }

    /// Skip done/failed alerts when the terminal that ran the job is already the front app.
    @Published var quietWhenTerminalFront: Bool {
        didSet { defaults.set(quietWhenTerminalFront, forKey: "quietWhenTerminalFront") }
    }

    /// Exclude the island from screenshots, screen recording and screen sharing.
    @Published var hideFromScreenSharing: Bool {
        didSet { defaults.set(hideFromScreenSharing, forKey: "hideFromScreenSharing") }
    }

    /// ⌃⌥Y / ⌃⌥N / ⌃⌥T while a permission request is showing.
    @Published var shortcutsEnabled: Bool {
        didSet { defaults.set(shortcutsEnabled, forKey: "shortcutsEnabled") }
    }

    /// Read per-model weekly limits (Fable, Opus, …) from Claude's usage endpoint.
    @Published var modelLimitsEnabled: Bool {
        didSet { defaults.set(modelLimitsEnabled, forKey: "modelLimitsEnabled") }
    }

    /// Alerts other than "needs you" are muted until this time.
    @Published var mutedUntil: Date? {
        didSet { defaults.set(mutedUntil, forKey: "mutedUntil") }
    }

    var isMuted: Bool { (mutedUntil ?? .distantPast) > Date() }

    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var launchAtLoginError: String?

    init() {
        defaults.register(defaults: ["showWorking": true, "modelLimitsEnabled": true,
                                     "quietWhenTerminalFront": true, "hideFromScreenSharing": true, "shortcutsEnabled": true])
        showWorking = defaults.bool(forKey: "showWorking")
        quietWhenTerminalFront = defaults.bool(forKey: "quietWhenTerminalFront")
        hideFromScreenSharing = defaults.bool(forKey: "hideFromScreenSharing")
        shortcutsEnabled = defaults.bool(forKey: "shortcutsEnabled")
        modelLimitsEnabled = defaults.bool(forKey: "modelLimitsEnabled")
        mutedUntil = defaults.object(forKey: "mutedUntil") as? Date
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Could not change login item: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Read-only check of what the install script has set up. Never writes.
struct HookStatus: Equatable {
    var claudeHooks = false
    var permissionHook = false
    var statusLine = false
    var usageData = false

    static func detect() -> HookStatus {
        var s = HookStatus()
        if let text = try? String(contentsOf: NIPaths.claudeSettings, encoding: .utf8) {
            let ours = text.contains("notch-hook")
            s.claudeHooks = ours && text.contains("claude Stop")
            s.permissionHook = ours && text.contains("claude PermissionRequest")
            s.statusLine = ours && text.contains("\" statusline")
        }
        s.usageData = FileManager.default.fileExists(atPath: NIPaths.claudeUsageFile.path)
        return s
    }
}
