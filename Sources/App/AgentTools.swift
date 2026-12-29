import Foundation

/// The model's tools, as nanocode's agent has them: it decides by itself when to search the web, read a page, or use
/// the notes, in Qwen's tool format (Hermes: <tools> in the system message, <tool_call> in its reply, <tool_response> back).
/// Its files (read, write, edit) stay in a folder of the app's own; it can't run commands here.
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
        var response: String
        let source: WebSource?
    }

    /// This phone's offset from UTC, "UTC+01:00".
    static var zone: String {
        let s = TimeZone.current.secondsFromGMT()
        return String(format: "UTC%@%02d:%02d", s < 0 ? "-" : "+", abs(s) / 3600, abs(s) % 3600 / 60)
    }

    /// The system message's tool part (Qwen's own wording), with when and how to use them.
    /// `compact`: for a small context (4K): the tools used less often are named, and the model loads their
    /// descriptions with more_tools when it needs one.
    static func preamble(web: Bool, compact: Bool = false) -> String {
        let all = ToolGroup.enabled
        let groups = compact ? all.filter { !$0.deferrable } : all
        let later = compact ? all.filter(\.deferrable) : []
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
        \(web ? webSchemas : "")\(groups.map(\.schemas).joined(separator: "\n"))\n\(askUserSchema)\(later.isEmpty ? "" : "\n" + ToolGroup.moreToolsSchema)\(Mail.config != nil ? "\n" + MailTools.schemas : "")
        </tools>

        For each function call, return a json object with function name and arguments within <tool_call></tool_call> XML tags:
        <tool_call>
        {"name": <function-name>, "arguments": <args-json-object>}
        </tool_call>

        When to use them:
        \(web ? webRules : "")\(groups.map(\.rules).joined())\(Mail.config != nil ? MailTools.rules : "- Email isn't connected: when the user asks about their email, tell them to connect it in Settings → Email first.\n")\(later.isEmpty ? "" : "- More tools, loaded with more_tools first: " + later.map(\.brief).joined(separator: "; ") + ".\n")- Times you pass are local (\(zone)); today is \(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())).
        - ask_user: only when you can't go on without the user's choice or a fact only they know (which of two plans, a missing detail). Give 2-4 short options when there are clear choices. Not for confirming what you can just do.
        - Don't use the tools for chatting or writing you can do yourself.
        - Make one call at a time and wait for its result.
        \(compact && later.contains(.skills) ? AgentContext.memoryText : AgentContext.text)
        """
    }

    /// nanocode's ask_user: the reply waits for your answer (in its chat, or the Inbox).
    static let askUserSchema = """
    {"type": "function", "function": {"name": "ask_user", "description": "Ask the user a question and wait for the answer. Use only when you can't go on without their choice.", "parameters": {"type": "object", "properties": {"question": {"type": "string"}, "options": {"type": "array", "items": {"type": "string"}, "description": "2-4 short choices, if there are clear ones"}}, "required": ["question"]}}}
    """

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
        // the first call closed, from the last <tool_call> before its close (a call started over: the whole one)
        guard let first = visible.range(of: "<tool_call>"),
              let close = visible.range(of: "</tool_call>", range: first.upperBound..<visible.endIndex),
              let open = visible.range(of: "<tool_call>", options: .backwards, range: first.lowerBound..<close.lowerBound) else { return nil }
        let body = visible[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = parseCall(body) { return c }
        // unreadable even repaired: the name, if it can be made out, so the model is told what to fix
        return Call(name: "", arguments: ["raw": body, "tool": guessName(body) ?? ""])
    }

    static func parseCall(_ raw: String) -> Call? {
        ToolCallText.parse(raw).map { Call(name: $0.name, arguments: $0.arguments) }
    }
    static func guessName(_ raw: String) -> String? { ToolCallText.guessName(raw) }

    /// Whether a call's result can be long (a page, a search, a file or mail read, notes listed).
    static func readsIn(_ call: Call) -> Bool {
        switch call.name {
        case "write", "edit", "remember", "map", "more_tools", "email_send", "email_draft": return false
        case "notes": return !["add", "append", "check", "update", "archive"].contains(NotesStore.normalized(call.arguments).action)
        default: return true
        }
    }

    /// Runs one call. `budget`: characters the result may take (what's left of the context).
    static func run(_ call: Call, budget: Int) async -> Outcome {
        // Short of room only matters for a call that reads something in: writing a file or a note, a map, a fact
        // to remember, an email sent, all answer in a line.
        if budget < 400, readsIn(call) {
            return Outcome(summary: "Context full", detail: "", response: "The context is nearly full. Don't call more tools: write your final answer now with what you have.", source: nil)
        }
        if !enabled && (call.name == "web_search" || call.name == "read_page") {
            return failed("The web tools are off (Settings → Web tools). Answer from what you know, and say it may be out of date.")
        }
        if let g = ToolGroup.of(call.name), !ToolGroup.enabled.contains(g) {
            return failed(g.on ? "This is a Nobody chat: no memory or skills, and nothing is kept. Help without them."
                               : "The \(g.title) tool is turned off (Settings → Agent → Tools). Tell the user, and help without it.")
        }
        if call.name == "more_tools" { return moreTools(call.arguments) }
        if let out = await agentTool(call) { return out }
        if AgentFiles.names.contains(call.name) {
            do {
                let (summary, text) = try await AgentFiles.run(call.name, call.arguments, budget: budget)
                return Outcome(summary: summary, detail: text, response: text, source: nil)
            } catch let e as AgentFiles.Failure {
                return failed(e.message)
            } catch {
                return failed(error.localizedDescription)
            }
        }
        if MailTools.names.contains(call.name) {
            do {
                let (summary, text) = try await MailTools.run(call.name, call.arguments, budget: budget)
                return Outcome(summary: summary, detail: text, response: text, source: nil)
            } catch let e as MailTools.Failure {
                return failed(e.message)
            } catch {
                return failed(error.localizedDescription)
            }
        }
        switch call.name {
        case "notes":
            let action = NotesStore.normalized(call.arguments).action
            do {
                let text = try await MainActor.run { try NotesStore.shared.runTool(call.arguments) }
                let first = text.components(separatedBy: "\n").first ?? ""
                let summary = ["add": "Added", "append": "Updated", "check": "Updated", "update": "Updated", "archive": "Archived"][action]
                    ?? (first.hasPrefix("no ") ? first : {
                        let n = text.components(separatedBy: "\n").filter { $0.hasPrefix("- [") }.count
                        return n == 1 ? "1 note" : "\(n) notes"
                    }())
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
            let guessed = call.arguments["tool"] as? String ?? ""
            return failed(call.name.isEmpty
                ? (guessed.isEmpty
                    ? "That tool call wasn't valid JSON. Use exactly: <tool_call>{\"name\": \"web_search\", \"arguments\": {\"query\": \"…\"}}</tool_call>"
                    : "Your \(guessed) call wasn't valid JSON, so it didn't run. Call it again as one JSON object: {\"name\": \"\(guessed)\", \"arguments\": {…}}. Inside a string, write each line break as \\n and each \" as \\\", and nothing outside the object.")
                : "There is no tool called \(call.name). The tools are " + ((enabled ? ["web_search", "read_page"] : []) + ToolGroup.enabled.flatMap(\.tools) + ["ask_user"] + (Mail.config != nil ? MailTools.names.sorted() : [])).joined(separator: ", ") + ".")
        }
    }

    /// The descriptions of tools left out of a compact prompt.
    private static func moreTools(_ a: [String: Any]) -> Outcome {
        let asked = (a["names"] as? [String]) ?? (a["names"] as? String).map { $0.components(separatedBy: CharacterSet(charactersIn: ", ")).filter { !$0.isEmpty } } ?? []
        let groups = ToolGroup.enabled.filter { g in g.deferrable && asked.contains { g.tools.contains($0) || g.rawValue == $0 } }
        guard !groups.isEmpty else {
            return failed("Name tools to load: " + ToolGroup.enabled.filter(\.deferrable).flatMap(\.tools).joined(separator: ", "))
        }
        let text = "You can call these now:\n<tools>\n" + groups.map(\.schemas).joined(separator: "\n") + "\n</tools>\n"
            + groups.map(\.rules).joined() + (groups.contains(.skills) ? Skills.promptText() : "")
        return Outcome(summary: groups.map(\.title).joined(separator: ", "), detail: text, response: text, source: nil)
    }

    /// The phone's tools (memory, map, calculator, calendar…): nil for the others.
    private static func agentTool(_ call: Call) async -> Outcome? {
        let a = call.arguments
        do {
            let r: (String, String)
            switch call.name {
            case "remember": r = await MainActor.run { Memory.shared.run(a) }
            case "map": r = await Task.detached { WorldMap.shared.run(a) }.value
            case "calculate": r = await Calculator.run(a["code"] as? String ?? a["expression"] as? String ?? "")
            case "calendar": r = try await PersonalTools.calendar(a)
            case "reminders": r = try await PersonalTools.reminders(a)
            case "contacts": r = try await PersonalTools.contacts(a)
            case "clipboard": r = try await MainActor.run { try PersonalTools.clipboard(a) }
            case "timer": r = try await Timers.timer(a)
            case "schedule": r = try await Timers.schedule(a)
            case "skill", "save_skill": r = try Skills.run(call.name, a)
            case "document", "canvas", "widget", "app": r = try await MainActor.run { try StudioTools.run(call.name, a) }
            case "chats": r = try await MainActor.run { try ChatsTool.run(a) }
            case "ask_user":
                let q = (a["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !q.isEmpty else { return failed("Give the question to ask.") }
                let options = (a["options"] as? [String]) ?? (a["options"] as? [Any])?.map { "\($0)" } ?? []
                if let answer = await LocalQuestions.shared.ask(q, options: Array(options.prefix(6)), chat: "") {
                    r = (answer, "The user answered: " + answer)
                } else {
                    r = ("Declined", "The user declined to answer. Go on with your best judgement, and say what you assumed.")
                }
            default: return nil
            }
            return Outcome(summary: r.0, detail: r.1, response: r.1, source: nil)
        } catch let e as PersonalTools.Failure {
            return failed(e.message)
        } catch let e as Timers.Failure {
            return failed(e.message)
        } catch let e as AgentFiles.Failure {
            return failed(e.message)
        } catch let e as Classify.Failure {
            return failed(e.message)
        } catch {
            return failed(error.localizedDescription)
        }
    }

    private static func failed(_ why: String) -> Outcome {
        Outcome(summary: "Error", detail: why, response: "Error: " + why, source: nil)
    }

    /// The step's title in the chat: "Searched the web" and what for.
    static func label(_ call: Call) -> (icon: String, title: String, subject: String) {
        if let l = StudioTools.label(call) { return l }
        switch call.name {
        case "web_search": return ("search", "Search", call.query)
        case "read_page": return ("globe", "Read", URL(string: call.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? call.url)
        case "notes":
            let action = NotesStore.normalized(call.arguments).action
            let what = (call.arguments["note"] as? String) ?? (call.arguments["title"] as? String) ?? (call.arguments["query"] as? String) ?? ""
            return ("note", "Notes", action + (what.isEmpty ? "" : " · " + what))
        case "read": return ("file", "Read", AgentFiles.pathArg(call.arguments))
        case "write": return ("file", "Write", AgentFiles.pathArg(call.arguments))
        case "edit": return ("pencil", "Edit", AgentFiles.pathArg(call.arguments))
        case "remember": return ("brain", Memory.isForget(call.arguments) ? "Forget" : "Remember",
                                 (call.arguments["fact"] ?? call.arguments["text"] ?? call.arguments["content"] ?? call.arguments["memory"]) as? String ?? "")
        case "map": return ("globe", "Map", WorldMap.placeArg(call.arguments) ?? "")
        case "calculate": return ("term", "Calculate", String((call.arguments["code"] as? String ?? "").prefix(60)))
        case "calendar": return ("clock", "Calendar", ([call.arguments["action"] as? String, call.arguments["title"] as? String].compactMap { $0 }).joined(separator: " · "))
        case "reminders": return ("checklist", "Reminders", ([call.arguments["action"] as? String, call.arguments["title"] as? String].compactMap { $0 }).joined(separator: " · "))
        case "contacts": return ("notebook", "Contacts", call.query)
        case "clipboard": return ("copy", "Clipboard", call.arguments["action"] as? String ?? "")
        case "timer": return ("bell", "Timer", (call.arguments["text"] as? String) ?? (call.arguments["minutes"].map { "\($0) min" } ?? (call.arguments["action"] as? String ?? "")))
        case "schedule": return ("clock", "Schedule", (call.arguments["task"] as? String) ?? (call.arguments["action"] as? String ?? ""))
        case "skill": return ("puzzle", "Skill", call.arguments["name"] as? String ?? "")
        case "ask_user": return ("help", "Ask you", call.arguments["question"] as? String ?? "")
        case "classify": return ("list", "Sort", ((call.arguments["labels"] as? [Any]) ?? []).map { "\($0)" }.joined(separator: " / "))
        case "chats": return ("chat", "Chats", [call.arguments["action"] as? String, call.arguments["chat"] as? String].compactMap { $0 }.joined(separator: " "))
        case "more_tools": return ("tools", "Load tools", ((call.arguments["names"] as? [String]) ?? []).joined(separator: ", "))
        case "save_skill": return ("puzzle", "Save skill", call.arguments["name"] as? String ?? "")
        case "email_list": return ("mail", "Email", (call.arguments["folder"] as? String) ?? "inbox")
        case "email_search": return ("search", "Email search", call.query)
        case "email_read": return ("mail", "Read email", "\(call.arguments["uid"] ?? "")")
        case "email_folders": return ("folder", "Email folders", "")
        case "email_draft": return ("pencil", "Email draft", "\(call.arguments["to"] ?? "")")
        case "email_send": return ("send", "Email to send", "\(call.arguments["to"] ?? "")")
        case "email_tag": return ("mail", "Email", "\(call.arguments["move_to"] as? String ?? "tag")")
        default: return ("tools", call.name.isEmpty ? "Tool call" : call.name, "")
        }
    }
}

/// A reply's parts: the thinking (<think>…</think>), the tool calls (<tool_call>…</tool_call>) and the answer.
enum ReplyText {
    /// A tool call being written (opened, not yet closed, outside the thinking): what's in it so far.
    static func pendingToolCall(_ text: String) -> String? {
        let t = withoutThinking(text)
        guard let open = t.range(of: "<tool_call>", options: .backwards) else { return nil }
        let rest = t[open.upperBound...]
        return rest.contains("</tool_call>") ? nil : String(rest)
    }

    /// What a call being written will do, for the step shown while it's written ("Write: report.pdf"), from the
    /// name and the short arguments already there.
    static func pendingLabel(_ partial: String) -> String? {
        guard let name = ToolCallText.guessName(partial) else { return nil }
        var args: [String: Any] = [:]
        for key in ["path", "file", "query", "place", "title", "url", "action", "note", "to", "subject", "names"] {
            if let r = partial.range(of: "\"\(key)\"\\s*:\\s*\"([^\"\\n]{1,80})\"", options: .regularExpression),
               let v = partial[r].split(separator: "\"", omittingEmptySubsequences: false).dropFirst(3).first {
                args[key] = String(v)
            }
        }
        let l = AgentTools.label(AgentTools.Call(name: name, arguments: args))
        return l.subject.isEmpty ? l.title : l.title + ": " + l.subject
    }

    /// A reply caught in a loop (a small model writing the same part again and again, "## 12. …", "## 13. …"):
    /// the last 100 characters of it, numbers aside, came again and again in the last 4000. Text that is mostly
    /// numbers or symbols (a table of figures) doesn't count.
    static func looping(_ text: String) -> Bool {
        guard text.count >= 400 else { return false }
        let tail = String(text.suffix(4000).filter { !$0.isNumber })
        let probe = String(tail.suffix(100))
        guard probe.count == 100, probe.filter(\.isLetter).count >= 25 else { return false }
        var starts: [Int] = []
        var from = tail.startIndex
        while let r = tail.range(of: probe, range: from..<tail.endIndex) {
            starts.append(tail.distance(from: tail.startIndex, to: r.lowerBound))
            from = tail.index(after: r.lowerBound)          // overlapping too: a line shorter than the probe
        }
        guard starts.count >= 4 else { return false }
        // a whole part copied (many lines): 4 times is a loop; one line again and again: 25 (a long numbered list is fine)
        let period = (starts.last! - starts.first!) / (starts.count - 1)
        return starts.count >= (period >= 160 ? 4 : 25)
    }

    /// The answer as it should be read or spoken: without the thinking, and without tool calls unless asked.
    static func visible(_ text: String, keepToolCalls: Bool = false) -> String {
        var out = withoutThinking(text)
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

    /// The text without any thinking. Every <think>…</think> goes, not only the first: an answer that went on after a
    /// pause (or the model writing an empty one mid-answer) has more than one. A </think> before any <think> closes
    /// thinking the template opened, so what's before it is thinking too; one still open hides the rest.
    static func withoutThinking(_ text: String) -> String {
        var out = text
        if let close = out.range(of: "</think>"), (out.range(of: "<think>")?.lowerBound ?? out.endIndex) > close.lowerBound {
            out = String(out[close.upperBound...].drop { $0 == "\n" })
        }
        while let open = out.range(of: "<think>") {
            guard let close = out.range(of: "</think>", range: open.upperBound..<out.endIndex) else {
                out = String(out[..<open.lowerBound])
                break
            }
            let rest = out[close.upperBound...].drop { $0 == "\n" }
            out = String(out[..<open.lowerBound]) + String(rest)
        }
        return out.replacingOccurrences(of: "</think>", with: "")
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

/// A tool call's text, read forgivingly.
enum ToolCallText {
    /// A call's JSON as a small model writes it, made readable: stray <tool_call> tags and ``` fences go, the
    /// object is what's between the first { and the last }, and broken JSON is repaired (a raw line break or a "
    /// inside a string, a Markdown \* escape, a trailing comma, a call cut off before its last }).
    static func parse(_ raw: String) -> (name: String, arguments: [String: Any])? {
        var b = raw.replacingOccurrences(of: "</?tool_call>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s*```[A-Za-z]*\s*$"#, with: "", options: .regularExpression)
        guard let start = b.firstIndex(of: "{") else { return nil }
        b = String(b[start...])
        if let end = b.lastIndex(of: "}") { b = String(b[...end]) }
        for text in [b, JSONRepair.repair(b)] {
            guard let d = text.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) as? [String: Any] else { continue }
            guard let name = (obj["name"] ?? obj["function"] ?? obj["tool"]) as? String, !name.isEmpty else { continue }
            let given = obj["arguments"] ?? obj["parameters"] ?? obj["args"] ?? obj["input"]
            var args = given as? [String: Any] ?? [:]
            if args.isEmpty, let t = given as? String {
                for a in [t, JSONRepair.repair(t)] {
                    if let d = a.data(using: .utf8), let p = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { args = p; break }
                }
            }
            // {"name": "write", "path": …}: the arguments written beside the name
            if given == nil { args = obj.filter { !["name", "function", "tool"].contains($0.key) } }
            return (name, args)
        }
        return loose(b)
    }

    /// The keys a call's one long text goes in (a file's content, a note's or an email's body).
    static let longKeys = ["content", "text", "body", "new_string", "new_text", "message"]

    /// A call too broken to repair, read field by field: the name, the short values ("path": "a.pdf"), numbers and
    /// true/false, and the one long text: from its key to its closing " (the last before the short fields that end
    /// the call, or before the call's own closing braces). Its escapes are undone where they're JSON's and kept
    /// where they're Markdown's. A "Key": "value" inside the long text stays text.
    static func loose(_ b: String) -> (name: String, arguments: [String: Any])? {
        guard let name = guessName(b) else { return nil }
        let ns = b as NSString
        let all = NSRange(location: 0, length: ns.length)
        let short = try! NSRegularExpression(pattern: #""([A-Za-z_]+)"\s*:\s*(?:"((?:[^"\\\n]|\\.){0,300})"|(true|false|-?\d+(?:\.\d+)?))"#)
        let longRx = try! NSRegularExpression(pattern: "\"(" + longKeys.joined(separator: "|") + ")\"\\s*:\\s*\"")
        let longMatch = longRx.firstMatch(in: b, range: all)
        let longStart = longMatch.map { $0.range.location + $0.range.length }
        // where the call's closing braces begin
        var tail = ns.length
        if let r = b.range(of: #"[\s}\]]*$"#, options: .regularExpression) { tail = (String(b[..<r.lowerBound]) as NSString).length }
        var args: [String: Any] = [:]
        func take(_ m: NSTextCheckingResult) {
            let key = ns.substring(with: m.range(at: 1))
            guard !["name", "function", "tool", "arguments", "parameters"].contains(key), !longKeys.contains(key) else { return }
            if m.range(at: 2).location != NSNotFound { args[key] = unescape(ns.substring(with: m.range(at: 2))); return }
            let v = ns.substring(with: m.range(at: 3))
            args[key] = v == "true" ? true : v == "false" ? false : (Int(v) as Any? ?? Double(v) as Any? ?? v)
        }
        let matches = short.matches(in: b, range: all)
        // before the long text: all fields; after it, only those that end the call, from the last one back
        for m in matches where longStart == nil || m.range.location < longStart! { take(m) }
        if let start = longStart, let key = longMatch.map({ ns.substring(with: $0.range(at: 1)) }) {
            var end = tail
            for m in matches.reversed() where m.range.location > start {
                let between = ns.substring(with: NSRange(location: m.range.location + m.range.length, length: max(0, end - m.range.location - m.range.length)))
                guard between.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t,}")).isEmpty else { break }
                take(m)
                end = m.range.location
            }
            // the long text ends at its closing " (with the comma before a field after it)
            var text = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
            if let r = text.range(of: #""?\s*,?\s*\}*\s*$"#, options: .regularExpression) { text = String(text[..<r.lowerBound]) }
            args[key] = unescape(text)
        }
        return (name, args)
    }

    /// JSON's escapes undone (\n \t \" \\ \/ \uXXXX); any other backslash stays (Markdown's \* is text).
    static func unescape(_ t: String) -> String {
        guard t.contains("\\") else { return t }
        var out = ""
        let c = Array(t)
        var i = 0
        while i < c.count {
            if c[i] == "\\", i + 1 < c.count {
                let n = c[i + 1]
                switch n {
                case "n": out.append("\n"); i += 2; continue
                case "t": out.append("\t"); i += 2; continue
                case "r": i += 2; continue
                case "\"", "\\", "/": out.append(n); i += 2; continue
                case "u" where i + 5 < c.count:
                    if let v = UInt32(String(c[(i + 2)...(i + 5)]), radix: 16), let u = Unicode.Scalar(v) {
                        out.unicodeScalars.append(u); i += 6; continue
                    }
                default: break
                }
            }
            out.append(c[i]); i += 1
        }
        return out
    }

    /// The tool's name in a call that isn't readable.
    static func guessName(_ raw: String) -> String? {
        guard let r = raw.range(of: #""(?:name|function)"\s*:\s*"([A-Za-z_]+)""#, options: .regularExpression) else { return nil }
        return raw[r].split(separator: "\"").dropFirst(2).first.map(String.init)
    }
}

/// JSON as a small model writes it, mended: inside strings a raw line break or tab is escaped, a " that doesn't end
/// the string (what follows isn't , } ] or :) is escaped, and an escape JSON doesn't have (Markdown's \* or \_)
/// keeps its backslash; outside them a comma before } or ] goes; a string or bracket left open is closed.
enum JSONRepair {
    static func repair(_ text: String) -> String {
        let c = Array(text)
        var out = ""
        var stack: [Character] = []
        var inString = false
        var isKey = false                                   // the string open is a key (it ends before a :)
        var i = 0
        func nextNonSpace(_ from: Int) -> Int {
            var j = from
            while j < c.count, c[j].isWhitespace { j += 1 }
            return j
        }
        // at k a "key": (a short name, then its :)
        func keyAhead(_ k: Int) -> Bool {
            var j = k + 1
            while j < c.count, j - k < 40, c[j] != "\"", c[j] != "\n" { j += 1 }
            guard j < c.count, c[j] == "\"", j > k + 1 else { return false }
            let n = nextNonSpace(j + 1)
            return n < c.count && c[n] == ":"
        }
        // at j a } or ] that, with what follows, only closes (the end of a value: "…"} or "…"}} at the call's end,
        // or "…"}, "next": …); a } inside the text is followed by more text
        func closesAll(_ j: Int) -> Bool {
            var n = j
            var closers = 0
            while n < c.count, c[n] == "}" || c[n] == "]" || c[n].isWhitespace {
                if !c[n].isWhitespace { closers += 1 }
                n += 1
            }
            if n >= c.count || closers >= stack.count { return true }   // the end, or the whole call closed
            if c[n] == "," { let k = nextNonSpace(n + 1); return k >= c.count || (c[k] == "\"" && keyAhead(k)) || c[k] == "{" }
            return false
        }
        while i < c.count {
            let ch = c[i]
            if inString {
                if ch == "\\" {
                    let n: Character? = i + 1 < c.count ? c[i + 1] : nil
                    if let n, "\"\\/bfnrt".contains(n) { out.append(ch); out.append(n); i += 2; continue }
                    if n == "u", i + 5 < c.count, c[(i + 2)...(i + 5)].allSatisfy(\.isHexDigit) { out.append(ch); i += 1; continue }
                    out += "\\\\"; i += 1; continue                  // \* → \\*: the backslash is text
                }
                if ch == "\"" {
                    // the end of the string only if what follows fits: a key ends before its :, a value before
                    // } ] the end, or a , and then the next key ("…": ) or value
                    let j = nextNonSpace(i + 1)
                    var ends: Bool
                    if isKey {
                        ends = j >= c.count || c[j] == ":"
                    } else {
                        ends = j >= c.count || ((c[j] == "}" || c[j] == "]") && closesAll(j))
                        if !ends, c[j] == "," {
                            let k = nextNonSpace(j + 1)
                            ends = k >= c.count || c[k] == "}" || c[k] == "]"
                                || (stack.last == "{" && c[k] == "\"" && keyAhead(k))
                                || (stack.last == "[" && (c[k] == "\"" || c[k] == "{" || c[k] == "[" || c[k].isNumber || c[k] == "-" || c[k] == "t" || c[k] == "f" || c[k] == "n"))
                        }
                    }
                    if ends { inString = false; out.append(ch) } else { out += "\\\"" }
                    i += 1; continue
                }
                if ch == "\n" { out += "\\n" } else if ch == "\r" { out += "\\r" } else if ch == "\t" { out += "\\t" }
                else { out.append(ch) }
                i += 1; continue
            }
            switch ch {
            case "\"":
                let before = out.last(where: { !$0.isWhitespace })
                isKey = stack.last == "{" && (before == "{" || before == ",")
                inString = true; out.append(ch)
            case "{", "[": stack.append(ch); out.append(ch)
            case "}", "]":
                guard !stack.isEmpty else { i += 1; continue }    // one too many: dropped
                while out.last?.isWhitespace == true { out.removeLast() }
                if out.last == "," { out.removeLast() }
                stack.removeLast()
                out.append(ch)
                if stack.isEmpty { return out }               // the call is whole: what's after it goes
            default: out.append(ch)
            }
            i += 1
        }
        if inString { out.append("\"") }
        while out.last?.isWhitespace == true { out.removeLast() }
        if out.last == "," { out.removeLast() }
        for open in stack.reversed() { out.append(open == "{" ? "}" : "]") }
        return out
    }
}
