import SwiftUI
import NotchIslandCore

// MARK: - AI usage

struct UsageCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            CardTitle(text: "Claude usage")
                .padding(.bottom, 8)
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                content(now: ctx.date)
            }
        }
    }

    /// One big number; everything else small and quiet.
    @ViewBuilder
    private func content(now: Date) -> some View {
        let claude = model.claudeUsage
        let five = claude?.fiveHour?.current(now: now)
        let week = claude?.weekly?.current(now: now)
        let ghost = Pace.elapsed(resetsAt: five?.resetsAt, window: 5 * 3600, now: now)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let five {
                    Text("\(Int(five.usedPercent.rounded()))")
                        .font(.display(38))
                        .contentTransition(.numericText(value: five.usedPercent))
                        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: Int(five.usedPercent.rounded()))
                    Text("%").font(.display(20, .medium)).foregroundStyle(Theme.secondary)
                } else {
                    Text(model.windowTokens.map(tokens) ?? "—").font(.display(26))
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 1) {
                    Text("5-hour window").font(.ui(11.5)).foregroundStyle(Theme.secondary)
                    Text(five?.resetsAt.map { Fmt.resetsIn($0, now: now).replacingOccurrences(of: "Resets in", with: "resets in") } ?? "no limit data")
                        .font(.ui(11)).foregroundStyle(Theme.muted)
                }
            }
            LiquidBar(fraction: (five?.usedPercent ?? 0) / 100, height: 12)
                .overlay(alignment: .leading) {
                    if let ghost {
                        GeometryReader { geo in
                            Capsule().fill(Color.white.opacity(0.8))
                                .frame(width: 2, height: 16)
                                .offset(x: geo.size.width * ghost - 1, y: -2)
                        }
                        .help("Even pace: \(Int((ghost * 100).rounded()))% of the window has passed")
                    }
                }
                .padding(.top, 8)
            HStack(spacing: 0) {
                paceText(five, ghost: ghost)
                Spacer(minLength: 4)
                if let updated = claude?.updatedAt, now.timeIntervalSince(updated) > 15 * 60 {
                    Text("as of \(Fmt.ago(now.timeIntervalSince(updated)))").foregroundColor(Theme.muted)
                }
            }
            .font(.ui(11))
            .lineLimit(1)
            .padding(.top, 6)

            if let five, let reset = five.resetsAt {
                UsageSparkline(samples: model.history, resetsAt: reset, now: now, current: five.usedPercent)
                    .frame(height: 30)
                    .padding(.top, 8)
                    .help("This 5-hour window so far. Dashed line: even pace.")
            }

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 12)

            miniRow("Weekly", week, color: Theme.weekly)
                .help(week?.resetsAt.map { "All models · " + Fmt.resetsIn($0, now: now) } ?? "All models")
            // Per-model weekly windows (Fable, Opus, …) from the usage endpoint.
            ForEach(model.modelLimits.prefix(4)) { limit in
                let w = limit.current(now: now)
                miniRow(limit.name, UsageWindow(usedPercent: w.usedPercent, resetsAt: w.resetsAt), color: Theme.amberLight)
                    .padding(.top, 9)
                    .help("\(limit.name) weekly limit" + (w.resetsAt.map { " · " + Fmt.resetsIn($0, now: now) } ?? ""))
            }
            modelLimitsNote(now: now)
            weeklyForecast(week, now: now)
                .padding(.top, 8)

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 12)

            forecastLine(model.forecast, hasData: five != nil)
                .help(model.burnRate.map { String(format: "Burning %.1f%%/min · %.0f%%/hour", $0, $0 * 60) } ?? "")
            ProjectShare(share: model.projectShare)
                .padding(.top, 10)
            Spacer(minLength: 0)
        }
    }

    /// Weekly limits fill over days, so a 5-hour pace says little about them. Uses the average
    /// pace since the week began: warns when the weekly or a per-model limit runs out before
    /// it resets; otherwise one quiet line with the reset time.
    @ViewBuilder
    private func weeklyForecast(_ week: UsageWindow?, now: Date) -> some View {
        let windows: [(String, UsageWindow)] = (week.map { [("Weekly", $0)] } ?? [])
            + model.modelLimits.map { l in let c = l.current(now: now); return (l.name, UsageWindow(usedPercent: c.usedPercent, resetsAt: c.resetsAt)) }
        let hits: [(String, Date, Date?)] = windows.compactMap { name, w in
            if case .hitsLimit(let at) = Forecast.longWindow(w, length: 7 * 86400, now: now) { return (name, at, w.resetsAt) }
            return nil
        }
        if let first = hits.min(by: { $0.1 < $1.1 }) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(Theme.red)
                VStack(alignment: .leading, spacing: 2) {
                    (Text("\(first.0) full ~") + Text(Fmt.dayTime(first.1, now: now)).fontWeight(.semibold))
                        .foregroundColor(Theme.red.opacity(0.95))
                    if let reset = first.2 {
                        Text("before its reset \(Fmt.dayTime(reset, now: now))")
                            .font(.ui(11)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .font(.ui(11.5))
            .lineLimit(1)
            .help(hits.map { "\($0.0): full ~\(Fmt.dayTime($0.1, now: now)) at this week's average pace" }.joined(separator: "\n"))
        } else if let reset = week?.resetsAt {
            Text("Weekly lasts until reset · \(Fmt.dayTime(reset, now: now))")
                .font(.ui(11)).foregroundStyle(Theme.muted).lineLimit(1)
        }
    }

    /// One quiet line when the per-model rows are missing or old, saying why.
    @ViewBuilder
    private func modelLimitsNote(now: Date) -> some View {
        if model.settings.modelLimitsEnabled, let issue = model.modelLimitsIssue {
            let text: String? = switch issue {
            case .noLogin: model.modelLimits.isEmpty ? "Model limits: allow Keychain access" : nil
            case .expired: model.modelLimits.isEmpty ? "Model limits: open Claude Code to renew login" : nil
            case .http, .network, .format: nil
            }
            if let text {
                Text(text).font(.ui(11)).foregroundStyle(Theme.muted).padding(.top, 7).lineLimit(1)
            } else if let at = model.modelLimitsAt, now.timeIntervalSince(at) > 15 * 60 {
                Text("Model limits as of \(Fmt.ago(now.timeIntervalSince(at)))")
                    .font(.ui(11)).foregroundStyle(Theme.muted).padding(.top, 7).lineLimit(1)
            }
        }
    }

    private func miniRow(_ label: String, _ w: UsageWindow?, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.ui(12)).foregroundStyle(Theme.secondary).lineLimit(1).frame(width: 50, alignment: .leading)
            ThinBar(fraction: w.map { $0.usedPercent / 100 }, color: color, height: 5)
            Text(w.map(percent) ?? "—")
                .font(.ui(12, .medium))
                .monospacedDigit()
                .foregroundStyle(w == nil ? Theme.muted : Theme.text)
                .frame(width: 36, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func forecastLine(_ result: Forecast.Result, hasData: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch result {
            case .hitsLimit(let at):
                Image(systemName: "hourglass").foregroundStyle(Theme.amber)
                (Text("Full at ") + Text(Fmt.timeOfDay(at)).fontWeight(.semibold) + Text(" at this pace"))
                    .foregroundColor(Theme.forecastText)
            case .staysUnder:
                Image(systemName: "checkmark.circle").foregroundStyle(Theme.muted)
                Text("Lasts until the reset at this pace").foregroundColor(Theme.secondary)
            case .unknown:
                Image(systemName: "hourglass").foregroundStyle(Theme.muted)
                Text(hasData ? "Not enough activity for a forecast" : "Install the status-line hook")
                    .foregroundColor(Theme.muted)
            }
        }
        .font(.ui(12))
        .lineLimit(1)
    }

    /// Ahead of pace is amber (red when far ahead); under pace is neutral, since green means "done".
    private func paceText(_ w: UsageWindow?, ghost: Double?) -> Text {
        guard let w, let ghost else { return Text("") }
        let lead = Pace.lead(usedPercent: w.usedPercent, elapsed: ghost)
        if lead > 5 { return Text("\(Int(lead.rounded()))% ahead of pace").foregroundColor(lead > 15 ? Theme.red : Theme.amberLight) }
        if lead < -5 { return Text("\(Int((-lead).rounded()))% under pace").foregroundColor(Theme.secondary) }
        return Text("on pace").foregroundColor(Theme.secondary)
    }

    private func percent(_ w: UsageWindow) -> String { "\(Int(w.usedPercent.rounded()))%" }

    private func tokens(_ t: Double) -> String {
        t >= 1_000_000 ? String(format: "%.1fM tok", t / 1_000_000) : String(format: "%.0fk tok", t / 1000)
    }

}


/// Which projects spent this 5-hour window: a stacked bar and the top three by name.
/// Weighted tokens from the session logs (cache reads count a tenth), so it is a share,
/// not an exact percent of the limit.
struct ProjectShare: View {
    let share: [(project: String, tokens: Double)]
    private let colors: [Color] = [Theme.amber, Theme.amberLight.opacity(0.55), Theme.secondary, Theme.border]

    var body: some View {
        let total = share.reduce(0) { $0 + $1.tokens }
        if total > 0 {
            let top = Array(share.prefix(2))
            let rest = max(0, total - top.reduce(0) { $0 + $1.tokens })
            let parts = top.map { ($0.project, $0.tokens) } + (rest > 0 ? [("other", rest)] : [])
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                            Rectangle().fill(colors[min(i, colors.count - 1)])
                                .frame(width: max(2, (geo.size.width - CGFloat(parts.count - 1) * 1.5) * p.1 / total))
                        }
                    }
                }
                .frame(height: 5)
                .clipShape(Capsule())
                HStack(spacing: 10) {
                    ForEach(Array(top.enumerated()), id: \.offset) { i, p in
                        HStack(spacing: 4) {
                            Circle().fill(colors[i]).frame(width: 6, height: 6)
                            Text(p.project).lineLimit(1).truncationMode(.middle)
                            Text("\(Int((p.tokens / total * 100).rounded()))%").fontWeight(.semibold).fixedSize()
                        }
                    }
                }
                .font(.ui(11))
                .foregroundStyle(Theme.secondary)
            }
            .help((["This 5-hour window by project (weighted tokens; cache reads count a tenth):"]
                   + share.prefix(6).map { "\($0.project): \(Int(($0.tokens / total * 100).rounded()))%" }).joined(separator: "\n"))
        }
    }
}
