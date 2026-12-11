import Foundation

/// Tells a waiting PermissionRequest hook that the request was answered in the terminal.
///
/// Claude Code shows its own dialog while the hook waits and does not stop the hook when you
/// answer there, so without this the notch kept asking until the hook timed out (20–27 s).
/// Any answer in the terminal (allow, deny, Esc, or picking an option of a question) writes a
/// `tool_result` for that tool call into the transcript; the hook looks for it.
public final class AnswerWatch {
    private let url: URL
    private let tool: String
    private let input: [String: Any]
    private var toolUseId: String?
    /// Bytes of the transcript already searched.
    private var offset: UInt64 = 0

    /// Reads the transcript's tail once to find the tool call that is waiting.
    public init(transcript: URL, tool: String, input: [String: Any]) {
        self.url = transcript
        self.tool = tool
        self.input = input
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd() else { return }
        let start = end > Self.tailBytes ? end - Self.tailBytes : 0
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd() else { return }
        guard let (text, used) = Self.wholeLines(data, droppingFirst: start > 0) else { return }
        offset = start + used
        // A matching call that already has a result is an older one with the same input.
        if let found = Self.lastToolUse(in: text, tool: tool, input: input), !found.answered {
            toolUseId = found.id
        }
    }

    /// True once the transcript holds a result for the waiting tool call. Reads only what
    /// was appended since the last call.
    public func answered() -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd(), end > offset,
              (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: Int(min(end - offset, Self.maxRead))),
              let (text, used) = Self.wholeLines(data, droppingFirst: false) else { return false }
        offset += used
        if let id = toolUseId { return Self.hasResult(in: text, for: id) }
        // The call was not in the transcript yet when the hook started.
        guard let found = Self.lastToolUse(in: text, tool: tool, input: input) else { return false }
        toolUseId = found.id
        return found.answered
    }

    static let tailBytes: UInt64 = 1 << 20
    static let maxRead: UInt64 = 8 << 20

    /// Complete lines only (a line still being written is read next time), and how many
    /// bytes they used. `droppingFirst` skips a line cut off by a tail read.
    static func wholeLines(_ data: Data, droppingFirst: Bool) -> (String, UInt64)? {
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return nil }
        var from = data.startIndex
        if droppingFirst, let firstNewline = data.firstIndex(of: 0x0A) { from = data.index(after: firstNewline) }
        let used = UInt64(data.distance(from: data.startIndex, to: lastNewline) + 1)
        guard from <= lastNewline else { return ("", used) }
        return (String(decoding: data[from..<lastNewline], as: UTF8.self), used)
    }

    /// The last `tool_use` of `tool` in these transcript lines, preferring one whose input
    /// equals `input`, and whether a result for it follows in the same lines.
    public static func lastToolUse(in text: String, tool: String, input: [String: Any]) -> (id: String, answered: Bool)? {
        var exact: String?
        var sameName: String?
        var results = Set<String>()
        let wanted = NSDictionary(dictionary: input)
        for line in text.split(separator: "\n") where line.contains("\"tool_use\"") || line.contains("\"tool_result\"") {
            for item in contentItems(line) {
                switch item["type"] as? String {
                case "tool_use":
                    guard (item["name"] as? String) == tool, let id = item["id"] as? String else { continue }
                    sameName = id
                    if let i = item["input"] as? [String: Any], wanted.isEqual(to: i) { exact = id }
                case "tool_result":
                    if let id = item["tool_use_id"] as? String { results.insert(id) }
                default:
                    continue
                }
            }
        }
        guard let id = exact ?? sameName else { return nil }
        return (id, results.contains(id))
    }

    /// A `tool_result` for `id` in these transcript lines.
    public static func hasResult(in text: String, for id: String) -> Bool {
        for line in text.split(separator: "\n") where line.contains(id) && line.contains("\"tool_result\"") {
            if contentItems(line).contains(where: { ($0["type"] as? String) == "tool_result" && ($0["tool_use_id"] as? String) == id }) {
                return true
            }
        }
        return false
    }

    private static func contentItems(_ line: Substring) -> [[String: Any]] {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let message = obj["message"] as? [String: Any] else { return [] }
        return (message["content"] as? [[String: Any]]) ?? []
    }
}
