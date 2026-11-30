import SwiftUI
import NotchIslandCore

/// Claude's AskUserQuestion, answered from the island: one question at a time, each option a
/// button (checkboxes for multi-select), a free-text "Other" field, and a way out to the
/// terminal. When time runs out the hook hands over and Claude Code shows its own dialog.
struct QuestionContent: View {
    let alert: IslandAlert
    let questions: [ClaudeQuestion]
    @EnvironmentObject private var model: AppModel
    @State private var step = 0
    @State private var answers: [String: String] = [:]
    @State private var picks: Set<String> = []
    @State private var other = ""
    @FocusState private var otherFocused: Bool

    var body: some View {
        let q = questions[min(step, questions.count - 1)]
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: 24)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 4) {
                if let h = q.header, !h.isEmpty {
                    Text(h.uppercased())
                        .font(.ui(10, .semibold)).tracking(0.8)
                        .foregroundStyle(Theme.amberLight)
                }
                Text(q.question)
                    .font(.ui(14, .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 40, alignment: .topLeading)
            .padding(.top, 12)

            VStack(spacing: 6) {
                ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
                    OptionButton(index: i + 1, option: option, multi: q.multiSelect,
                                 selected: picks.contains(option.label)) {
                        if q.multiSelect {
                            if picks.contains(option.label) { picks.remove(option.label) } else { picks.insert(option.label) }
                        } else {
                            choose(option.label)
                        }
                    }
                }
            }
            .padding(.top, 12)

            footer(q)
                .frame(height: 32)
                .padding(.top, 12)
        }
        .animation(.easeOut(duration: 0.15), value: step)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let icon = model.appIcon(forPid: model.sessionPidFor(alert.sessionId)) {
                AppIconView(icon: icon, size: 18)
                    .overlay(alignment: .bottomTrailing) {
                        StatusDot(color: Theme.amber, pulsing: true, size: 7)
                            .padding(1.5)
                            .background(Circle().fill(Theme.shape))
                            .offset(x: 3, y: 3)
                    }
            } else {
                StatusDot(color: Theme.amber, pulsing: true)
            }
            (Text("Claude is asking").font(.ui(13.5, .semibold))
             + Text(alert.subtitle.isEmpty ? "" : "  ·  \(alert.subtitle)").font(.ui(13.5)).foregroundColor(Theme.secondary))
                .lineLimit(1)
            Spacer(minLength: 8)
            if questions.count > 1 {
                Text("\(step + 1) of \(questions.count)")
                    .font(.ui(11.5)).monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            }
            if let deadline = alert.deadline {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = max(0, Int(deadline.timeIntervalSince(ctx.date).rounded()))
                    Text("terminal in \(left)s")
                        .font(.ui(11.5)).monospacedDigit()
                        .foregroundStyle(left <= 8 ? Theme.amberLight : Theme.muted)
                        .help("If you don't answer here, Claude Code asks in the terminal instead.")
                }
            }
        }
    }

    private func footer(_ q: ClaudeQuestion) -> some View {
        HStack(spacing: 8) {
            TextField("Other answer…", text: $other)
                .textFieldStyle(.plain)
                .font(.ui(12.5))
                .focused($otherFocused)
                .onSubmit { submitOther(q) }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(otherFocused ? Theme.amber.opacity(0.6) : Theme.border, lineWidth: 1))
            if q.multiSelect || !other.trimmingCharacters(in: .whitespaces).isEmpty {
                let last = step == questions.count - 1
                PillButton(title: last ? "Send" : "Next", prominent: true, height: 32) { submitOther(q) }
                    .frame(width: 78)
                    .disabled(q.multiSelect && picks.isEmpty && other.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            PillButton(title: "In terminal", height: 32) { model.answerInTerminal(alert) }
                .frame(width: 104)
                .help("Stop waiting here; Claude Code shows the question in the terminal now.")
        }
    }

    /// Multi-select picks plus any typed text, or the typed text alone.
    private func submitOther(_ q: ClaudeQuestion) {
        let typed = other.trimmingCharacters(in: .whitespacesAndNewlines)
        var labels = q.options.map(\.label).filter { picks.contains($0) }
        if !typed.isEmpty { labels.append(typed) }
        guard !labels.isEmpty else { return }
        choose(ClaudeQuestion.join(labels))
    }

    private func choose(_ answer: String) {
        let q = questions[min(step, questions.count - 1)]
        answers[q.question] = answer
        picks = []
        other = ""
        if step < questions.count - 1 {
            step += 1
        } else {
            model.answer(alert, answers: answers)
        }
    }
}

private struct OptionButton: View {
    let index: Int
    let option: ClaudeQuestion.Option
    let multi: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if multi {
                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(selected ? Theme.amber : Theme.secondary)
                    } else {
                        Text("\(index)")
                            .font(.ui(11, .semibold)).monospacedDigit()
                            .foregroundStyle(hover ? Color.black : Theme.secondary)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(hover ? Theme.amber : Theme.border))
                    }
                }
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(.ui(13, .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if let d = option.description, !d.isEmpty {
                        Text(d)
                            .font(.ui(11.5))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: IslandLayout.questionOptionHeight)
            .background(hover ? Theme.border : Theme.control, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.amber.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .help(option.description ?? option.label)
    }
}
