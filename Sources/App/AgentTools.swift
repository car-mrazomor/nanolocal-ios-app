import Foundation

/// The model's tools, as nanocode's agent has them: it decides by itself when to search the web, read a page, or use
/// the notes, in Qwen's tool format (Hermes: <tools> in the system message, <tool_call> in its reply, <tool_response> back).
/// The app can't write files or run commands here; these are the tools a phone can give it.
enum AgentTools {
    /// The web tools (web_search, read_page); the notes tool is always there (it never leaves the phone).
    static let enabledKey = "nc.agentTools"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    /// Tool calls in one answer, enough for a deep research.
    static let maxSteps = 12

    struct Call {
        let name: String
        let arguments: [String: Any]
        var query: String { (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var url: String { (arguments["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// What a tool step shows in the chat, and what goes back to the model.
    struct Outcome {
        let summary: String
        let detail: String
        let response: String
        let source: WebSource?
    }

    /// This phone's offset from UTC, "UTC+01:00".
    static var zone: String {
        let s = TimeZone.current.secondsFromGMT()
        return String(format: "UTC%@%02d:%02d", s < 0 ? "-" : "+", abs(s) / 3600, abs(s) % 3600 / 60)
    }

    /// The system message's tool part (Qwen's own wording), with when and how to use them.
    static func preamble(web: Bool) -> String {
        let webSchemas = """
        {"type": "function", "function": {"name": "web_search", "description": "Search the web. Returns titles, URLs and snippets of the top results.", "parameters": {"type": "object", "properties": {"query": {"type": "string", "description": "what to search for, a few keywords"}}, "required": ["query"]}}}
        {"type": "function", "function": {"name": "read_page", "description": "Read a web page as plain text. Use it on the most useful URLs from web_search.", "parameters": {"type": "object", "properties": {"url": {"type": "string", "description": "the full URL"}}, "required": ["url"]}}}

        """
        let webRules = """
        - Your knowledge stops at your training date, and today may be much later. Always search first when the question is about anything latest, newest, current, recent or "now": releases, versions, news, prices, weather, events, people's roles. Also search when the user asks you to look something up, or when you're not sure.
        - Deep research (when asked to research, compare or investigate something): search 2-4 times with different queries, read the 2-4 most useful pages, then write a structured report with headings, the key findings, and the sources as Markdown links.
        - After using web tools, answer from what they returned, and link the pages you used, like [title](url). If they didn't have the answer, say so.

        """
        return """
        # Tools

        You may call one or more functions to assist with the user query.

        You are provided with function signatures within <tools></tools> XML tags:
        <tools>
        \(web ? webSchemas : "")\(NotesStore.toolSchema.trimmingCharacters(in: .whitespacesAndNewlines))
        </tools>

        For each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:
        <tool_call>
        {"name": <function-name>, "arguments": <args-json-object>}
        </tool_call>

        When to use them:
        \(web ? webRules : "")- Use notes when the user mentions their notes, lists, todos or reminders ("add milk to my shopping list": search or list first, then append to the right note, or add one). A reminder is a due_date with the time zone offset.
        - Don't use the tools for chatting, writing, code or math you can do yourself.
        - Make one call at a time and wait for its result.
        """
    }

    /// Asked for research: words that mean the user wants pages read, not just a search.
    static func wantsResearch(_ question: String) -> Bool {
        let q = question.lowercased()
        return ["research", "investigate", "in depth", "in-depth", "compare", "report on", "look into"].contains { q.contains($0) }
    }

    /// Sent once when a research answer comes before any page was read.
    static let readFirst = "You haven't read any pages yet. Before answering, use read_page on the 2-3 most useful results (and search again if they weren't good), then write the report."

    /// Sent once when the reply after the tools has no answer in it (only thinking).
    static let answerNow = "Now write your answer for the user, from what the tools returned."

    /// The first tool call in a reply (outside its thinking), if it finished one.
    static func call(in reply: String) -> Call? {
        let visible = ReplyText.visible(reply, keepToolCalls: true)
        guard let open = visible.range(of: "<tool_call>"),
              let close = visible.range(of: "</tool_call>", range: open.upperBound..<visible.endIndex) else { return nil }
        let body = visible[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = obj["name"] as? String else {
            return Call(name: "", arguments: ["raw": body])
        }
        var args = obj["arguments"] as? [String: Any] ?? [:]
        if args.isEmpty, let text = obj["arguments"] as? String, let d = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            args = parsed
        }
        return Call(name: name, arguments: args)
    }

    /// Runs one call. `budget`: characters the result may take (what's left of the context).
    static func run(_ call: Call, budget: Int) async -> Outcome {
        if budget < 400 {
            return Outcome(summary: "Context full", detail: "", response: "The context is nearly full. Don't call more tools: write your final answer now with what you have.", source: nil)
        }
        if !enabled && (call.name == "web_search" || call.name == "read_page") {
            return failed("The web tools are off (Settings → Web tools). Answer from what you know, and say it may be out of date.")
        }
        switch call.name {
        case "notes":
            let action = call.arguments["action"] as? String ?? ""
            do {
                let text = try await MainActor.run { try NotesStore.shared.runTool(call.arguments) }
                let first = text.components(separatedBy: "\n").first ?? ""
                let summary = ["add": "Added", "append": "Updated", "check": "Updated", "update": "Updated", "archive": "Archived"][action]
                    ?? (first.hasPrefix("no ") ? first : "\(text.components(separatedBy: "\n").filter { $0.hasPrefix("- [") }.count) notes")
                let now = isoLocal(Date())
                return Outcome(summary: action == "read" ? "Read" : summary, detail: text,
                               response: text + "\n\n(now: \(now))", source: nil)
            } catch let e as NotesStore.ToolError {
                return failed(e.message)
            } catch {
                return failed(error.localizedDescription)
            }
        case "web_search":
            let q = call.query
            guard !q.isEmpty else { return failed("web_search needs a query.") }
            let results = await WebSearch.search(q)
            guard !results.isEmpty else {
                return Outcome(summary: "No results", detail: "", response: "No results for \"\(q)\" (the phone may be offline). Try other words, or answer from what you know.", source: nil)
            }
            var text = ""
            for (i, r) in results.enumerated() {
                let line = "\(i + 1). \(r.title)\n   \(r.url)\n   \(r.snippet.prefix(220))\n"
                if text.count + line.count > budget { break }
                text += line
            }
            return Outcome(summary: "\(results.count) results", detail: text, response: "Results for \"\(q)\":\n" + text, source: nil)
        case "read_page":
            var u = call.url
            if !u.hasPrefix("http") { u = "https://" + u }
            guard let url = URL(string: u) else { return failed("read_page needs a full URL.") }
            guard let page = await WebSearch.read(url) else {
                return Outcome(summary: "Couldn't read it", detail: "", response: "Could not load \(u). Use read_page on a URL exactly as it appears in the search results, or search again.", source: nil)
            }
            let limit = min(budget, 6000)
            let text = page.text.count > limit ? String(page.text.prefix(limit)) + "\n[… the page goes on]" : page.text
            let title = page.title.isEmpty ? (url.host ?? u) : page.title
            return Outcome(summary: "\(page.text.count.formatted()) characters", detail: text,
                           response: "\(title)\n\(u)\n\n" + (text.isEmpty ? "(no readable text on this page)" : text),
                           source: WebSource(title: title, url: u))
        default:
            return failed(call.name.isEmpty
                ? "That tool call wasn't valid JSON. Use exactly: <tool_call>{\"name\": \"web_search\", \"arguments\": {\"query\": \"…\"}}</tool_call>"
                : "There is no tool called \(call.name). The tools are \(enabled ? "web_search, read_page and notes" : "notes").")
        }
    }

    private static func failed(_ why: String) -> Outcome {
        Outcome(summary: "Error", detail: why, response: "Error: " + why, source: nil)
    }

    /// The step's title in the chat: "Searched the web" and what for.
    static func label(_ call: Call) -> (icon: String, title: String, subject: String) {
        switch call.name {
        case "web_search": return ("search", "Search", call.query)
        case "read_page": return ("globe", "Read", URL(string: call.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? call.url)
        case "notes":
            let action = call.arguments["action"] as? String ?? ""
            let what = (call.arguments["note"] as? String) ?? (call.arguments["title"] as? String) ?? (call.arguments["query"] as? String) ?? ""
            return ("note", "Notes", action + (what.isEmpty ? "" : " · " + what))
        default: return ("tools", call.name.isEmpty ? "Tool call" : call.name, "")
        }
    }
}

/// A reply's parts: the thinking (<think>…</think>), the tool calls (<tool_call>…</tool_call>) and the answer.
enum ReplyText {
    /// The answer as it should be read or spoken: without the thinking, and without tool calls unless asked.
    static func visible(_ text: String, keepToolCalls: Bool = false) -> String {
        var out = text
        if let open = out.range(of: "<think>") {
            if let close = out.range(of: "</think>", range: open.upperBound..<out.endIndex) {
                out = String(out[..<open.lowerBound]) + String(out[close.upperBound...].drop { $0 == "\n" })
            } else {
                out = String(out[..<open.lowerBound])
            }
        }
        guard !keepToolCalls else { return out }
        while let open = out.range(of: "<tool_call>") {
            if let close = out.range(of: "</tool_call>", range: open.upperBound..<out.endIndex) {
                out.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                out = String(out[..<open.lowerBound])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : out
    }

    /// The thinking part, and whether it is still going.
    static func thinking(_ text: String) -> (text: String, open: Bool)? {
        guard let open = text.range(of: "<think>") else { return nil }
        guard let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) else {
            return (String(text[open.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines), true)
        }
        return (String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), false)
    }
}
