import SwiftUI
import NotchIslandCore

struct SettingsTab: View {
    let appeared: Bool
    @EnvironmentObject private var model: AppModel
    @State private var hooks = HookStatus()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            GeneralCard(settings: model.settings)
                .modifier(Stagger(index: 0, appeared: appeared))
            ColumnDivider()
            AlertsCard(settings: model.settings)
                .modifier(Stagger(index: 1, appeared: appeared))
            ColumnDivider()
            Card {
                CardTitle(text: "Hooks")
                    .padding(.bottom, 12)
                VStack(alignment: .leading, spacing: 9) {
                    status("Claude hooks", hooks.claudeHooks)
                    status("Allow / Deny from the notch", hooks.permissionHook)
                    status("Status line → usage limits", hooks.statusLine)
                    status("Usage data received", hooks.usageData)
                }
                Spacer(minLength: 10)
                Text("Set up with hooks/install.sh in the project folder.")
                    .font(.ui(11.5))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PillButton(title: "Folder", height: 30) { NSWorkspace.shared.open(NIPaths.root) }
                    PillButton(title: "Quit", height: 30) { NSApp.terminate(nil) }
                }
                .padding(.top, 10)
            }
            .modifier(Stagger(index: 2, appeared: appeared))
        }
        .onAppear { hooks = HookStatus.detect() }
    }

    private func status(_ label: String, _ ok: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 12))
                .foregroundStyle(ok ? Theme.green : Theme.muted)
            Text(label).font(.ui(12.5)).foregroundStyle(ok ? Theme.text : Theme.secondary)
        }
    }
}

private struct GeneralCard: View {
    @ObservedObject var settings: AppSettings
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            CardTitle(text: "General")
                .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 12) {
                IslandToggle(label: "Launch at login",
                             isOn: Binding(get: { settings.launchAtLogin }, set: { settings.setLaunchAtLogin($0) }))
                if let err = settings.launchAtLoginError {
                    Text(err).font(.ui(11)).foregroundStyle(Theme.red)
                }
                IslandToggle(label: "Working notch while Claude runs",
                             isOn: Binding(get: { settings.showWorking }, set: { settings.showWorking = $0; model.settingsChanged() }))
                IslandToggle(label: "Hide from screen sharing",
                             isOn: $settings.hideFromScreenSharing)
                IslandToggle(label: "Per-model limits (Fable, Opus…)",
                             isOn: Binding(get: { settings.modelLimitsEnabled }, set: { settings.modelLimitsEnabled = $0; model.modelLimitsSettingChanged() }))
            }
            Spacer(minLength: 0)
            Text("Reduce Motion and Low Power Mode turn off the bounce, shine and pulse.")
                .font(.ui(11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AlertsCard: View {
    @ObservedObject var settings: AppSettings
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            CardTitle(text: "Alerts")
                .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 12) {
                IslandToggle(label: "Quiet when terminal is in front", isOn: $settings.quietWhenTerminalFront)
                IslandToggle(label: "Shortcuts ⌃⌥Y · N · T", isOn: $settings.shortcutsEnabled)
                IslandToggle(label: settings.isMuted ? "Muted until \(Fmt.timeOfDay(settings.mutedUntil ?? Date()))" : "Mute for 1 hour",
                             isOn: Binding(get: { settings.isMuted }, set: { model.mute(for: $0 ? 3600 : nil) }))
            }
            Spacer(minLength: 0)
            Text("Limit alerts at 80, 90 and 95%, and when a limit resets.")
                .font(.ui(11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
