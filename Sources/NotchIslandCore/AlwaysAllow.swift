import Foundation

/// Claude Code's "Yes, and don't ask again" choice, from the PermissionRequest hook's
/// `permission_suggestions`. The hook sends the same suggestions back as
/// `decision.updatedPermissions`, so the island never invents a rule: it only offers what the
/// terminal dialog would have offered.
public enum AlwaysAllow {
    /// The suggestions to offer, or none when Claude Code says not to offer a lasting rule
    /// (`suppress_always_allow_rule`) or there is nothing to offer.
    public static func suggestions(hookInput json: [String: Any]) -> [[String: Any]] {
        if (json["suppress_always_allow_rule"] as? Bool) == true { return [] }
        return (json["permission_suggestions"] as? [[String: Any]]) ?? []
    }

    /// A short label for the button: "Always allow npm test commands in api".
    public static func label(_ suggestions: [[String: Any]], cwd: String?) -> String? {
        guard !suggestions.isEmpty else { return nil }
        var things: [String] = []
        var commands: [String] = []
        var acceptEdits = false
        for s in suggestions {
            switch s["type"] as? String {
            case "addRules":
                guard (s["behavior"] as? String ?? "allow") == "allow" else { continue }
                for rule in (s["rules"] as? [[String: Any]]) ?? [] {
                    let tool = rule["toolName"] as? String ?? "this tool"
                    guard let content = rule["ruleContent"] as? String, !content.isEmpty else {
                        things.append("all \(tool) calls")
                        continue
                    }
                    if tool == "Bash" || tool == "PowerShell" {
                        commands.append(content.hasSuffix(":*") ? String(content.dropLast(2)) : content)
                    } else if content.hasPrefix("domain:") {
                        things.append("fetches from \(content.dropFirst(7))")
                    } else {
                        things.append("\(tool) on \(content)")
                    }
                }
            case "addDirectories":
                let dirs = ((s["directories"] as? [String]) ?? []).map { ($0 as NSString).lastPathComponent }
                if !dirs.isEmpty { things.append("access to \(dirs.joined(separator: ", "))") }
            case "setMode":
                if (s["mode"] as? String) == "acceptEdits" { acceptEdits = true }
            default:
                continue
            }
        }
        if !commands.isEmpty { things.insert("\(commands.joined(separator: ", ")) commands", at: 0) }

        let scope = scope(of: suggestions, cwd: cwd)
        if things.isEmpty {
            return acceptEdits ? "Allow all edits\(scope)" : "Always allow this\(scope)"
        }
        if acceptEdits { things.append("all edits") }
        return "Always allow \(things.joined(separator: ", "))\(scope)"
    }

    /// Where the rule is saved: " this session", " in api" (project) or " in every project".
    static func scope(of suggestions: [[String: Any]], cwd: String?) -> String {
        let destinations = Set(suggestions.compactMap { $0["destination"] as? String })
        if destinations == ["session"] { return " this session" }
        if destinations.contains("userSettings") { return " in every project" }
        if let project = Fmt.project(cwd) { return " in \(project)" }
        return ""
    }
}
