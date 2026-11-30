import Foundation

/// One question from Claude's `AskUserQuestion` tool, as it arrives in the PermissionRequest
/// hook's `tool_input.questions`.
public struct ClaudeQuestion: Codable, Equatable, Sendable, Identifiable {
    public struct Option: Codable, Equatable, Sendable {
        public var label: String
        public var description: String?

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public var question: String
    public var header: String?
    public var options: [Option]
    public var multiSelect: Bool

    public var id: String { question }

    public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }

    /// Reads `tool_input` of an AskUserQuestion call. Unknown shapes give an empty list.
    public static func parse(toolInput: [String: Any]) -> [ClaudeQuestion] {
        let raw = (toolInput["questions"] as? [[String: Any]]) ?? []
        return raw.compactMap { q in
            guard let text = q["question"] as? String, !text.isEmpty else { return nil }
            let options = ((q["options"] as? [[String: Any]]) ?? []).compactMap { o -> Option? in
                guard let label = o["label"] as? String, !label.isEmpty else { return nil }
                return Option(label: label, description: o["description"] as? String)
            }
            return ClaudeQuestion(question: text, header: q["header"] as? String, options: options,
                                  multiSelect: (q["multiSelect"] as? Bool) ?? false)
        }
    }

    /// The tool input Claude Code should run with: the original input plus `answers`
    /// (question text → chosen label; several labels comma-separated), the same shape its own
    /// terminal dialog fills in.
    public static func answeredInput(_ toolInput: [String: Any], answers: [String: String]) -> [String: Any] {
        var input = toolInput
        input["answers"] = answers
        return input
    }

    /// Joins multi-select picks the way Claude Code expects.
    public static func join(_ labels: [String]) -> String { labels.joined(separator: ", ") }
}
