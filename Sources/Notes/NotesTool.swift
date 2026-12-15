import Foundation

/// The model's notes tool (nanokit/notes.py tool_notes), on the notes kept on this phone.
extension NotesStore {
    nonisolated static let toolSchema = ToolSchema.make("notes",
        "The user's notes, lists and todos (only when they ask about them). action: list, search (query), read (note), add (title, content: Markdown, '- [ ] x' lines are a checklist; color; due_date for a reminder; repeat), append (note, content), check (note, item: number or text, done), update (note, fields), archive (note).",
        [("action", "list|search|read|add|append|check|update|archive", ""), ("note", "string", "id or title"), ("query", "string", ""),
         ("title", "string", ""), ("content", "string", ""), ("item", "string", ""), ("done", "boolean", ""),
         ("color", "none|red|orange|yellow|green|blue|purple", ""), ("pinned", "boolean", ""), ("archived", "boolean", ""),
         ("due_date", "string", "ISO 8601 with offset"), ("repeat", "none|daily|weekdays|weekly|monthly|yearly", "")], required: ["action"])

    struct ToolError: Error { let message: String }

    /// Runs one call; the text goes back to the model. Throws what the model should be told went wrong.
    /// A call as a small model may word it, made plain: the action (none: said by what's given; "create" is add…),
    /// and the note as title, id or name.
    nonisolated static func normalized(_ given: [String: Any]) -> (action: String, args: [String: Any]) {
        var args = given
        var action = (args["action"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if action.isEmpty {
            action = args["content"] != nil && args["note"] == nil ? "add"
                : args["query"] != nil ? "search"
                : (args["note"] ?? args["title"] ?? args["id"]) != nil ? "read" : "list"
        }
        if ["create", "new", "write", "make"].contains(action) { action = "add" }
        if ["show", "open", "get", "view"].contains(action) { action = "read" }
        if ["find"].contains(action) { action = "search" }
        if ["delete", "remove"].contains(action) { action = "delete" }
        if args["note"] == nil, action != "add", action != "update", let other = args["title"] ?? args["id"] ?? args["name"] {
            args["note"] = other
        }
        if action == "add", args["title"] == nil, let n = args["note"] ?? args["name"] { args["title"] = "\(n)" }
        if action == "search", args["query"] == nil, let q = args["note"] ?? args["title"] { args["query"] = "\(q)" }
        args["action"] = action
        return (action, args)
    }

    func runTool(_ given: [String: Any]) throws -> String {
        let (action, args) = Self.normalized(given)
        switch action {
        case "list":
            let archived = args["archived"] as? Bool ?? false
            let notes = list.filter { $0.archived == archived }
            return notes.isEmpty ? (archived ? "no archived notes" : "no notes yet") : notes.map(Self.brief).joined(separator: "\n")
        case "search":
            let words = (args["query"] as? String ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let found = list.filter { n in words.allSatisfy { (n.title + "\n" + n.content).lowercased().contains($0) } }
            return found.isEmpty ? "no note mentions that" : found.map(Self.brief).joined(separator: "\n")
        case "read":
            return Self.full(try find(args["note"]))
        case "add":
            var n = Note()
            try apply(args, to: &n)
            return "added:\n" + Self.full(replace(n))
        case "append":
            var n = try find(args["note"])
            let addition = (args["content"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            guard !addition.isEmpty else { throw ToolError(message: "append needs content: the lines to add") }
            let body = n.content.replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)
            n.content = (body.isEmpty ? "" : body + "\n") + addition
            return "updated:\n" + Self.full(replace(n))
        case "check":
            var n = try find(args["note"])
            let items = Note.tasks(n.content)
            let item = "\(args["item"] ?? "")".trimmingCharacters(in: .whitespaces)
            let index: Int
            if let i = Int(item) { index = i } else {
                let matches = items.enumerated().filter { !item.isEmpty && $0.element.text.lowercased().contains(item.lowercased()) }.map(\.offset)
                guard matches.count == 1 else {
                    throw ToolError(message: "\(matches.isEmpty ? "no" : "more than one") checklist item matches '\(item)': use its number from read")
                }
                index = matches[0]
            }
            guard index >= 0 && index < items.count else {
                throw ToolError(message: "the note has \(items.count) checklist item\(items.count == 1 ? "" : "s")")
            }
            n.content = Self.setTask(n.content, index, args["done"] as? Bool ?? true)
            return "updated:\n" + Self.full(replace(n))
        case "update":
            var n = try find(args["note"])
            let keys = ["title", "content", "color", "pinned", "due_date", "repeat", "archived"]
            guard keys.contains(where: { args[$0] != nil }) else {
                throw ToolError(message: "update needs something to change: title, content, color, pinned, due_date or repeat")
            }
            try apply(args, to: &n)
            if let a = args["archived"] as? Bool { n.archived = a }
            return "updated:\n" + Self.full(replace(n))
        case "archive":
            var n = try find(args["note"])
            n.archived = true
            return "archived:\n" + Self.full(replace(n))
        case "delete":
            throw ToolError(message: "deleting is for the user: tell them to delete it in Notes")
        default:
            throw ToolError(message: "unknown action '\(action)': use list, search, read, add, append, check, update or archive")
        }
    }

    private func apply(_ args: [String: Any], to n: inout Note) throws {
        if let v = args["title"] as? String { n.title = v }
        if let v = args["content"] as? String { n.content = v }
        if let v = args["color"] as? String { n.color = v == "none" ? "" : v }
        if let v = args["pinned"] as? Bool { n.pinned = v }
        if let v = args["repeat"] as? String { n.repeatRule = v }
        if let v = args["due_date"] {
            if let s = v as? String, !s.isEmpty {
                guard let d = parseISO(s) else { throw ToolError(message: "due_date isn't an ISO date-time: \(s)") }
                n.dueDate = isoLocal(d)
            } else { n.dueDate = nil; n.repeatRule = "none" }
        }
        if n.dueDate == nil { n.repeatRule = "none" }
    }

    /// A note by its id or title (exact, then the only one that contains it).
    private func find(_ key: Any?) throws -> Note {
        let k = "\(key ?? "")".trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { throw ToolError(message: "which note? give its id or title") }
        if let n = list.first(where: { $0.id == k }) { return n }
        let lower = k.lowercased()
        if let n = list.first(where: { $0.title.lowercased() == lower }) { return n }
        let some = list.filter { $0.title.lowercased().contains(lower) }
        if some.count == 1 { return some[0] }
        throw ToolError(message: some.isEmpty ? "no note called '\(k)' (use list or search)" : "more than one note matches '\(k)': use its id")
    }

    static func brief(_ n: Note) -> String {
        let first = n.content.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let items = Note.tasks(n.content)
        let marks = [n.pinned ? "pinned" : "", n.archived ? "archived" : "",
                     items.isEmpty ? "" : "\(items.filter(\.done).count)/\(items.count) done",
                     n.dueDate.map { "reminder \($0)" + (n.repeatRule != "none" ? " (\(n.repeatRule))" : "") } ?? ""].filter { !$0.isEmpty }
        return "- [\(n.id)] \(n.title.isEmpty ? "(untitled)" : n.title)" + (marks.isEmpty ? "" : " (\(marks.joined(separator: ", ")))")
            + (!first.isEmpty && first != n.title ? ": \(first.prefix(90))" : "")
    }

    static func full(_ n: Note) -> String {
        let items = Note.tasks(n.content)
        var meta = [n.color.isEmpty ? "" : "color \(n.color)", n.pinned ? "pinned" : "", n.archived ? "archived" : "",
                    n.dueDate.map { "reminder \($0)" + (n.repeatRule != "none" ? ", repeats \(n.repeatRule)" : "") } ?? ""]
        if !n.images.isEmpty { meta.append("\(n.images.count) picture\(n.images.count > 1 ? "s" : "") (you can't see them)") }
        meta = meta.filter { !$0.isEmpty }
        let numbered = items.enumerated().map { "  \($0.offset). [\($0.element.done ? "x" : " ")] \($0.element.text)" }.joined(separator: "\n")
        return "[\(n.id)] \(n.title.isEmpty ? "(untitled)" : n.title)" + (meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))")
            + "\n\n" + (n.content.isEmpty ? "(empty)" : n.content)
            + (items.isEmpty ? "" : "\n\nChecklist items, by number (for action check):\n" + numbered)
    }
}
