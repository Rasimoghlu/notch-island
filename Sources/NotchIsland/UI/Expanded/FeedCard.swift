import SwiftUI
import NotchIslandCore

/// Right column of the Overview: what needs you, across every active project.
///
/// **Needs attention** — waiting on you, no progress for 5+ min, finished with a failing last
/// command, finished (with Claude's own one-line summary), idle. **Working** — sessions doing
/// fine, one line each. Click any row to bring its terminal / IDE to the front.
struct FeedCard: View {
    let appeared: Bool
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let feed = model.feed(now: ctx.date)
            Card {
                if feed.attention.isEmpty && feed.working.isEmpty {
                    CardTitle(text: "Sessions").padding(.bottom, 10)
                    Text("No active Claude Code session")
                        .font(.ui(13)).foregroundStyle(Theme.secondary)
                    Text("Sessions idle for over 30 minutes are hidden.")
                        .font(.ui(11.5)).foregroundStyle(Theme.muted).padding(.top, 4)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            if !feed.attention.isEmpty {
                                sectionTitle("Needs attention", count: feed.attention.count)
                                VStack(spacing: 6) {
                                    ForEach(Array(feed.attention.enumerated()), id: \.element.id) { i, item in
                                        AttentionRow(item: item, now: ctx.date)
                                            .modifier(Stagger(index: i + 1, appeared: appeared))
                                    }
                                }
                            }
                            if !feed.working.isEmpty {
                                sectionTitle("Working", count: feed.working.count)
                                    .padding(.top, feed.attention.isEmpty ? 0 : 12)
                                VStack(spacing: 4) {
                                    ForEach(feed.working) { agent in
                                        WorkingRow(agent: agent, live: model.live[agent.id], now: ctx.date)
                                    }
                                }
                            }
                            if let solo = feed.solo, let live = model.live[solo.id] {
                                SessionDetail(live: live, room: soloRoom(feed))
                                    .modifier(Stagger(index: 2, appeared: appeared))
                            }
                        }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String, count: Int) -> some View {
        FeedSectionTitle(text: text, count: count)
    }

    /// Height left under the single row, so the detail fits without scrolling.
    private func soloRoom(_ feed: Feed) -> CGFloat {
        let row: CGFloat
        if let item = feed.attention.first {
            row = item.detail == nil ? IslandLayout.feedRowShort : IslandLayout.feedRowTall
        } else {
            row = IslandLayout.feedWorkingRow
        }
        return IslandLayout.feedAvailable + model.overviewExtra - IslandLayout.feedSectionTitle - row
    }
}

struct FeedSectionTitle: View {
    let text: String
    let count: Int

    var body: some View {
        Text("\(text.uppercased()) · \(count)")
            .font(.ui(11, .semibold)).tracking(0.9)
            .foregroundStyle(Theme.muted)
            .frame(height: IslandLayout.feedSectionTitle, alignment: .top)
    }
}

/// With a single session there is room to spare: show its subagents and the turn's latest steps.
/// Row counts shrink to fit `room`, so the island never grows or scrolls for this.
struct SessionDetail: View {
    let live: LiveSession
    let room: CGFloat

    var body: some View {
        let (agentCount, stepCount) = counts
        VStack(alignment: .leading, spacing: 0) {
            if agentCount > 0 {
                FeedSectionTitle(text: "Subagents", count: live.agents.count)
                    .padding(.top, IslandLayout.feedDetailGap)
                ForEach(orderedAgents.prefix(agentCount)) { SubagentRow(agent: $0) }
            }
            if stepCount > 0 {
                FeedSectionTitle(text: "This turn", count: live.activity.steps.count)
                    .padding(.top, IslandLayout.feedDetailGap)
                ForEach(live.activity.steps.suffix(stepCount).reversed()) { StepRow(step: $0) }
            }
        }
    }

    /// Running subagents first, then finished ones, each in launch order.
    private var orderedAgents: [LiveSession.Agent] {
        live.agents.filter(\.running) + live.agents.filter { !$0.running }
    }

    private var counts: (agents: Int, steps: Int) {
        let row = IslandLayout.feedDetailRow
        let header = IslandLayout.feedDetailGap + IslandLayout.feedSectionTitle
        var left = room
        var agents = 0
        if !live.agents.isEmpty {
            // Keep room for at least two steps when there are any.
            let reserve = live.activity.steps.isEmpty ? 0 : header + 2 * row
            agents = min(live.agents.count, max(0, Int((left - header - reserve) / row)))
            if agents > 0 { left -= header + CGFloat(agents) * row }
        }
        let steps = live.activity.steps.isEmpty ? 0 : min(live.activity.steps.count, max(0, Int((left - header) / row)))
        return (agents, steps)
    }
}

/// A subagent: running or finished, what it was asked to do, and what it is doing now.
private struct SubagentRow: View {
    let agent: LiveSession.Agent

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if agent.running {
                    StatusDot(color: Theme.amber, pulsing: true, size: 7)
                } else {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.green.opacity(0.85))
                }
            }
            .frame(width: 18)
            Text(agent.description)
                .font(.ui(12.5, .medium))
                .foregroundStyle(agent.running ? Theme.text : Theme.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            if let type = agent.type {
                Text(type)
                    .font(.ui(10.5, .medium)).foregroundStyle(Theme.muted)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).frame(height: 16)
                    .background(Theme.control.opacity(0.6), in: Capsule())
            }
            Spacer(minLength: 6)
            if agent.running, let step = agent.step {
                HStack(spacing: 5) {
                    Image(systemName: step.kind.symbol).font(.system(size: 9.5, weight: .semibold))
                    Text(step.title).lineLimit(1).truncationMode(.middle)
                }
                .font(.ui(11.5)).foregroundStyle(Theme.secondary)
            } else if !agent.running {
                Text("done").font(.ui(11.5)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: IslandLayout.feedDetailRow)
        .help(agent.description)
    }
}

/// One tool call of the current turn; the one still running is highlighted.
private struct StepRow: View {
    let step: LiveStep

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: step.kind.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(step.pending ? Theme.amberLight : Theme.muted)
                .frame(width: 18)
            Text(step.title)
                .font(.ui(12))
                .foregroundStyle(step.pending ? Theme.text : Theme.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if step.pending {
                StatusDot(color: Theme.amber, pulsing: true, size: 6)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: IslandLayout.feedDetailRow)
        .help(step.title)
    }
}

extension AgentInfo.State {
    var color: Color {
        switch self {
        case .needsYou, .thinking: return Theme.amber
        case .done: return Theme.green
        case .idle: return Theme.idleDot
        }
    }

    var pulsing: Bool { self == .needsYou || self == .thinking }
}

extension LiveStep.Kind {
    var symbol: String {
        switch self {
        case .edit: return "pencil"
        case .write: return "doc.badge.plus"
        case .read: return "doc.text"
        case .run: return "terminal"
        case .search: return "magnifyingglass"
        case .web: return "globe"
        case .agent: return "person.2"
        case .plan: return "checklist"
        case .ask: return "questionmark.bubble"
        case .message: return "paperplane"
        case .other: return "wrench.and.screwdriver"
        }
    }
}

/// Two lines: what state the project is in, then the one thing worth reading about it.
struct AttentionRow: View {
    let item: FeedItem
    let now: Date
    @EnvironmentObject private var model: AppModel
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                glyph.frame(width: 18, height: 18)
                Text(item.agent.name)
                    .font(.ui(13.5, .semibold))
                    .foregroundStyle(item.kind == .idle ? Theme.secondary : Theme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                status
                    .font(.ui(12))
                    .lineLimit(1)
                Spacer(minLength: 6)
                ModelChip(status: model.statusBySession[item.agent.id])
                if let ctx = model.contextBySession[item.agent.id] {
                    ContextRing(percent: ctx)
                        .help(ctx >= 80 ? "Context \(Int(ctx))% full: consider /compact before the next task" : "Context \(Int(ctx))% full")
                }
            }
            .frame(height: 20)
            if let detail = item.detail {
                Text(detail)
                    .font(detailMono ? .mono(11.5) : .ui(12))
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
                    .truncationMode(detailMono ? .middle : .tail)
                    .padding(.leading, 27)
                    .help(detail)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: item.detail == nil ? IslandLayout.feedRowShort : IslandLayout.feedRowTall)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if item.kind == .needsYou {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.amber.opacity(0.45), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .onTapGesture { model.focus(item.agent) }
    }

    @ViewBuilder
    private var glyph: some View {
        switch item.kind {
        case .needsYou:
            StatusDot(color: Theme.amber, pulsing: true, size: 9)
        case .stuck:
            Image(systemName: "hourglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.amber)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(Theme.red)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).foregroundStyle(Theme.green)
        case .idle:
            Image(systemName: "moon.zzz").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
        }
    }

    private var status: Text {
        let since = now.timeIntervalSince(item.agent.since)
        let files = item.live.map(\.activity.filesChanged) ?? 0
        let filesText = files > 0 ? " · \(files == 1 ? "1 file" : "\(files) files")" : ""
        switch item.kind {
        case .needsYou:
            let asking = model.island.alerts.contains { $0.sessionId == item.agent.id && $0.questions != nil }
            return Text("\(asking ? "is asking" : "needs you") · \(Fmt.minutes(since))").foregroundColor(Theme.amberLight)
        case .stuck:
            let quiet = item.live.map { now.timeIntervalSince($0.lastWrite) } ?? 0
            return Text("no progress for \(Fmt.minutes(quiet))").foregroundColor(Theme.amberLight)
        case .failed:
            return Text("finished \(Fmt.ago(since)) · failed").foregroundColor(Theme.red)
        case .done:
            return Text("finished \(Fmt.ago(since))\(filesText)").foregroundColor(Theme.green.opacity(0.9))
        case .idle:
            return Text("waiting for a prompt · \(Fmt.minutes(since))").foregroundColor(Theme.muted)
        }
    }

    private var detailMono: Bool { item.kind == .failed || (item.kind == .needsYou && !isQuestion) }
    private var isQuestion: Bool { model.island.alerts.contains { $0.sessionId == item.agent.id && $0.questions != nil } }

    private var detailColor: Color {
        switch item.kind {
        case .needsYou: return isQuestion ? Theme.text : Theme.amberLight
        case .failed: return Theme.red.opacity(0.9)
        case .stuck: return Theme.secondary
        case .done, .idle: return Theme.secondary
        }
    }

    private var background: Color {
        switch item.kind {
        case .needsYou: return Theme.amber.opacity(hover ? 0.13 : 0.08)
        case .failed: return Theme.red.opacity(hover ? 0.10 : 0.06)
        default: return Color.white.opacity(hover ? 0.075 : 0.045)
        }
    }
}

/// A session working normally: icon, name, current step, subagents, elapsed, context.
struct WorkingRow: View {
    let agent: AgentInfo
    let live: LiveSession?
    let now: Date
    @EnvironmentObject private var model: AppModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let image = model.appIcon(forPid: agent.pid) {
                    AppIconView(icon: image, size: 16)
                        .overlay(alignment: .bottomTrailing) {
                            StatusDot(color: Theme.amber, pulsing: true, size: 6)
                                .padding(1.5).background(Circle().fill(Color.black)).offset(x: 3, y: 3)
                        }
                } else {
                    StatusDot(color: Theme.amber, pulsing: true, size: 8)
                }
            }
            .frame(width: 18)
            Text(agent.name).font(.ui(13, .semibold)).lineLimit(1).layoutPriority(1)
            if let step = live?.activity.current {
                HStack(spacing: 5) {
                    Image(systemName: step.kind.symbol).font(.system(size: 10, weight: .semibold))
                    Text(step.title).lineLimit(1).truncationMode(.middle)
                }
                .font(.ui(12))
                .foregroundStyle(Theme.secondary)
            } else {
                Text("Thinking…").font(.ui(12)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 6)
            let running = live?.agents.filter(\.running).count ?? 0
            if running > 0 {
                Label("\(running)", systemImage: "person.2")
                    .font(.ui(11, .medium)).foregroundStyle(Theme.amberLight)
                    .help(live?.agents.filter(\.running).map(\.description).joined(separator: "\n") ?? "")
            }
            ModelChip(status: model.statusBySession[agent.id])
            Text(Fmt.clock(now.timeIntervalSince(live?.activity.turnStart ?? agent.since)))
                .font(.ui(11.5)).monospacedDigit().foregroundStyle(Theme.muted)
            if let ctx = model.contextBySession[agent.id] {
                ContextRing(percent: ctx)
                    .help(ctx >= 85 ? "Context \(Int(ctx))% full: auto-compact is close" : "Context \(Int(ctx))% full")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: IslandLayout.feedWorkingRow)
        .background(Color.white.opacity(hover ? 0.06 : 0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .onTapGesture { model.focus(agent) }
    }
}

/// The session's model and effort, as its status line last reported them: "Fable 5.2 · high".
/// Fast mode adds a bolt. Hidden until the session's status line has rendered once.
struct ModelChip: View {
    let status: SessionStatus?

    var body: some View {
        if let status, let name = status.model {
            HStack(spacing: 4) {
                if status.fast {
                    Image(systemName: "bolt.fill").font(.system(size: 8.5)).foregroundStyle(Theme.amberLight)
                }
                Text(name).foregroundStyle(Theme.text.opacity(0.85))
                if let effort = status.effort {
                    Text("·").foregroundStyle(Theme.muted)
                    Text(effort).foregroundStyle(effortColor(effort))
                }
            }
            .font(.ui(11, .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Theme.control.opacity(0.8), in: Capsule())
            .help(["Model: \(name)", status.effort.map { "Effort: \($0)" }, status.fast ? "Fast mode on" : nil]
                .compactMap { $0 }.joined(separator: "\n"))
        }
    }

    /// Higher effort spends more of the limit, so it gets warmer colours.
    private func effortColor(_ effort: String) -> Color {
        switch effort.lowercased() {
        case "max", "xhigh": return Theme.amberLight
        case "high": return Theme.text.opacity(0.85)
        default: return Theme.secondary
        }
    }
}

/// Small ring that fills with the session's context-window use (amber from 80%).
struct ContextRing: View {
    let percent: Double

    var body: some View {
        let f = min(max(percent / 100, 0), 1)
        ZStack {
            Circle().stroke(Theme.border, lineWidth: 2.5)
            Circle().trim(from: 0, to: f)
                .stroke(f >= 0.8 ? Theme.amber : Theme.secondary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.6), value: f)
            Text("\(Int((f * 100).rounded()))")
                .font(.ui(7.5, .semibold))
                .monospacedDigit()
                .foregroundStyle(f >= 0.8 ? Theme.amberLight : Theme.secondary)
        }
        .frame(width: 22, height: 22)
    }
}
