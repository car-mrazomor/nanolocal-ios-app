#if targetEnvironment(simulator)
import Foundation

/// Simulator builds only, and only when launched with TF_SIM_STANDIN=1: a stand-in for the engine so the chat
/// screen can be tried without a model (the real engine does not run in the Simulator). It reports itself as a
/// loaded model and answers every message with a fixed line. Its token counts are rough estimates (characters / 4)
/// and its speeds are 0: nothing here is a measurement.
final class SimulatorStandInEngine: TensorFoldEngine, @unchecked Sendable {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["TF_SIM_STANDIN"] == "1" }
    static var modelDirectory: URL { FileManager.default.temporaryDirectory }

    let family: ModelFamily = .qwen4
    private(set) var isLoaded = false
    private var used = 0
    private let contextLimit = Int(ProcessInfo.processInfo.environment["TF_SIM_STANDIN_CONTEXT"] ?? "") ?? 32768

    func load(config: EngineConfig) throws -> TurnStats {
        isLoaded = true
        used = 0
        return TurnStats(rc: 0)
    }

    func prime() -> TurnStats {
        guard used == 0 else { return TurnStats(rc: 0, contextTokens: used) }
        used = 40
        return TurnStats(rc: 0, promptTokens: 40, contextTokens: used)
    }

    /// "stubborn laundry": the same failing notes call again and again, whatever the tool says.
    private var stubborn: String?
    private var cutNow = false

    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        if !prompt.contains("<tool_response>") {
            // the user's latest words only (a chat started over in short has the earlier ones above them)
            let q = (prompt.components(separatedBy: "The user now says:\n").last ?? prompt).lowercased()
            stubborn = q.contains("stubborn laundry") ? #"{"name": "notes", "arguments": {"action": "tidy", "note": "Laundry"}}"#
                : q.contains("stubborn list") ? #"{"name": "notes", "arguments": {"action": "list"}}"#
                : q.contains("stubborn invoice") ? ##"{"name": "write", "arguments": {"path": "invoice.pdf", "content": "# Invoice\n\n| Item | Price |\n|---|---|\n| Test | 10 |"}}"## : nil
        }
        let promptTokens = max(1, prompt.count / 4)
        guard used + promptTokens + maxTokens + 1 <= contextLimit else {
            return TurnStats(rc: -1, errorName: "ContextFull")
        }
        // Tools (the agent): a question with "research" in it searches, then reads the first result, then answers.
        var toolReply: String?
        // reading in parts: notes for a part, merged notes, and the answer from them
        if let r = prompt.range(of: #"This is part (\d+) of (\d+)"#, options: .regularExpression) {
            toolReply = "- notes from \(prompt[r].dropFirst(8)): a fact, a name, a number"
        } else if prompt.contains("Put them together into one shorter list") {
            toolReply = "- merged notes"
        } else if prompt.contains("so it was read in") {
            toolReply = "**Read all of it.** (simulator stand-in: on an iPhone the model answers from the notes of every part here.)"
        }
        if let call = stubborn {
            toolReply = "<tool_call>\n" + call + "\n</tool_call>"
        } else if prompt.contains("Continue your answer exactly where it stopped") {
            toolReply = " …and here the answer goes on after the pause."
        } else if prompt.contains("<tool_response>") && prompt.contains("wrote report.pdf") {
            toolReply = "Here's **report.pdf**: two pages with the summary, a table of the numbers and the next steps."
        } else if prompt.contains("<tool_response>") && prompt.contains("wrote prices.csv") {
            toolReply = "Done: **prices.csv** has the three items with their prices."
        } else if prompt.contains("<tool_response>") && prompt.contains("edited prices.csv") {
            toolReply = "Changed: the milk is 1.29 now."
        } else if prompt.contains("<tool_response>") && prompt.contains("not sent yet") {
            toolReply = "Your email to Bob is ready in the chat: check it and send it when you're happy."
        } else if prompt.contains("<tool_response>") && prompt.contains("<email-content") {
            toolReply = "Ana asks whether you're free for **lunch tomorrow at 12**."
        } else if prompt.contains("<tool_response>") && prompt.contains("updated:") {
            toolReply = "Done: **eggs** are on your *Shopping* list now."
        } else if prompt.contains("<tool_response>"), let r = prompt.range(of: "<tool_response>\n"), !prompt.contains("Results for"), !prompt.contains("http") {
            // the phone's tools: the answer quotes what the tool gave
            let body = prompt[r.upperBound...].components(separatedBy: "\n</tool_response>").first ?? ""
            toolReply = "**Tool said:** " + (body.components(separatedBy: "\n").first ?? "")
        } else if prompt.contains("<tool_response>") {
            if prompt.contains("Results for"), let r = prompt.range(of: #"https?://[^\s]+"#, options: .regularExpression) {
                toolReply = "<think>\nThe first result looks useful; let me read it.\n</think>\n\n<tool_call>\n{\"name\": \"read_page\", \"arguments\": {\"url\": \"\(prompt[r])\"}}\n</tool_call>"
            } else {
                toolReply = "## What I found\n\nThe page says what it says (**simulator stand-in**: on an iPhone the model writes the report here).\n\n- one finding\n- another finding\n"
            }
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("shopping list") {
            toolReply = "<tool_call>\n{\"name\": \"notes\", \"arguments\": {\"action\": \"append\", \"note\": \"Shopping\", \"content\": \"- [ ] eggs\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("make a pdf") {
            toolReply = "<tool_call>\n{\"name\": \"write\", \"arguments\": {\"path\": \"report.pdf\", \"content\": \"# Quarterly report\\n\\nSales went **up 12%** this quarter, mostly from *new customers*.\\n\\n## Numbers\\n\\n| Month | Sales | Change |\\n|---|---|---|\\n| July | 1,200 | +4% |\\n| August | 1,350 | +12% |\\n| September | 1,510 | +12% |\\n\\n## Next steps\\n\\n1. Hire one more person\\n2. Try the new ads\\n   - on Instagram\\n   - on YouTube\\n3. Check again in January\\n\\n- [x] Q3 done\\n- [ ] Q4 plan\\n\\n> Keep it simple.\\n\\n```\\ntotal = 4060\\n```\\n\\nMore at [the site](https://example.com).\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("make a csv") {
            toolReply = "<tool_call>\n{\"name\": \"write\", \"arguments\": {\"path\": \"prices.csv\", \"content\": \"item,price\\nmilk,1.19\\nbread,2.40\\ncoffee,6.99\\n\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("milk costs more") {
            toolReply = "<tool_call>\n{\"name\": \"edit\", \"arguments\": {\"path\": \"prices.csv\", \"old\": \"milk,1.19\", \"new\": \"milk,1.29\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("email the report") {
            toolReply = "<tool_call>\n{\"name\": \"email_send\", \"arguments\": {\"to\": \"bob@example.com\", \"subject\": \"Quarterly report\", \"body\": \"Hi Bob,\\n\\nHere's the report.\\n\\nBest\", \"attachments\": [\"report.pdf\", \"prices.csv\"]}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("email bob") {
            toolReply = "<tool_call>\n{\"name\": \"email_send\", \"arguments\": {\"to\": \"bob@example.com\", \"subject\": \"Lunch on Friday\", \"body\": \"Hi Bob,\\n\\nAre you free for lunch on Friday?\\n\\nBest\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("read my email") {
            toolReply = "<tool_call>\n{\"name\": \"email_read\", \"arguments\": {\"uid\": 1, \"folder\": \"INBOX\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, let call = Self.agentCall(last.lowercased()) {
            toolReply = "<tool_call>\n" + call + "\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("broken pdf") {
            // a small model's PDF call: the tag twice, raw line breaks and quotes in the JSON (the app must mend it)
            toolReply = "Sure, making it now.\n<tool_call>\n<tool_call>\n{\"name\": \"write\", \"arguments\": {\"path\": \"laundry.pdf\", \"content\": \"# Laundry\n\nSort \"whites\" first, then wash at 40.\n\n- whites\n- colours\n- \\*delicates\\* by hand\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("long link") {
            toolReply = "Companies House has it: https://find-and-update.company-information.service.gov.uk/company/16675986-laintek-ltd/officers?page=1\n\n**Website:** <https://www.laintek.co.uk/products/industrial-cleaning-equipment/overview>\n\n**https://opengovuk.com/company/16675986/laintek-ltd-bury-st-edmunds-suffolk**\n\nRegistry:https://www.companieshouse.gov.uk/search/companies?q=laintek+ltd+bury+st+edmunds.\n\nIn code: `https://laintek.en.alibaba.com/company_profile.html?spm=a2700.shop_index.88.1`\n\n| Source | Link |\n|---|---|\n| Gov |https://find-and-update.company-information.service.gov.uk/company/16675986 |"
        } else if prompt.contains("Continue it exactly where it stopped") {
            toolReply = " a clean table, with the total at the bottom."
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("cut by context") {
            // the context fills mid-sentence (the chat goes on after making room)
            toolReply = "I've created a test invoice. The PDF is formatted in"
            cutNow = true
        } else if prompt.contains("(The request before this one was stopped") {
            toolReply = "Told the last request was stopped: leaving it."
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("messy invoice") {
            // the worst of a small model's call: quotes, a "Key": "value" in the text, a brace, an extra }, a closing
            // remark after it
            toolReply = ##"<tool_call>{"name": "write", "arguments": {"path": "invoice_test.pdf", "content": "# INVOICE\n\n**Client:** Test Company | 123 Test Street\n\n| Item | Qty | Price |\n|---|---|---|\n| Widget "Pro" | 2 | $49.99 |\n| Set {A} | 1 | $10.00 |\n\n**Terms:** "Net 30", "Net 60" accepted\n"Note": pay by card\n\n**Total:** $109.98"}}}</tool_call>"##
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("repeat yourself") {
            // a small model's loop: the same part again and again (the chat must stop it)
            toolReply = "# Parsing XML\n\n" + (1...30).map { "## \($0). Using `xml` with `lxml` (for complex XML with XPath)\n\n```python\nimport xml.etree.ElementTree as ET\n\net = ET.parse('data.xml')\nroot = et.getroot()\nprint(root.find('.//element').text)\n```\n\n" }.joined()
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("research") {
            let q = last.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
            toolReply = "<tool_call>\n{\"name\": \"web_search\", \"arguments\": {\"query\": \"\(q)\"}}\n</tool_call>"
        }
        // A reply streamed a few characters at a time, with some Markdown, so the chat screen can be tried as it
        // would look (the words are not the model's).
        let reply = toolReply ?? "**Simulator stand-in.** The model doesn't run in the Simulator; on an iPhone its answer streams in here.\n\n"
            + "Things to check on screen:\n\n- the reply *streams* in\n- `code` and lists in the theme\n\n"
            + "```swift\nfunc isPalindrome(_ s: String) -> Bool {\n    let c = s.lowercased().filter(\\.isLetter)\n    return c == String(c.reversed())\n}\n```"
        var i = reply.startIndex
        while i < reply.endIndex {
            let j = reply.index(i, offsetBy: 6, limitedBy: reply.endIndex) ?? reply.endIndex
            if onToken(String(reply[i..<j])) { break }      // true: stopped
            i = j
            Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["TF_SIM_STANDIN_DELAY"] ?? "") ?? 0.03)
        }
        let generated = reply.count / 4
        used += promptTokens + generated
        var stats = TurnStats(rc: 0, promptTokens: promptTokens, generatedTokens: generated, contextTokens: used)
        stats.cutByContext = cutNow
        cutNow = false
        return stats
    }

    /// The phone's tools, for trying them: a phrase in the question, the call the model would make.
    private static func agentCall(_ q: String) -> String? {
        func at(_ days: Int, _ h: Int, _ m: Int = 0) -> String {
            let d = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date().addingTimeInterval(Double(days) * 86400))!
            return isoLocal(d)
        }
        func json(_ name: String, _ a: [String: Any]) -> String {
            let d = try! JSONSerialization.data(withJSONObject: ["name": name, "arguments": a], options: [.sortedKeys])
            return String(decoding: d, as: UTF8.self)
        }
        let map: [(String, () -> String)] = [
            ("where is china", { json("map", ["place": "China"]) }),
            ("show texas", { json("map", ["place": "Texas"]) }),
            ("where is paris", { json("map", ["place": "Paris"]) }),
            ("show the sahara", { json("map", ["place": "Sahara"]) }),
            ("where is atlantis", { json("map", ["place": "Atlantis"]) }),
            ("where is fiji", { json("map", ["place": "Fiji"]) }),
            ("stubborn laundry", { json("notes", ["action": "tidy", "note": "Laundry"]) }),
            ("stubborn list", { json("notes", ["action": "list"]) }),
            ("read laundry", { json("notes", ["title": "Laundry"]) }),
            ("new note groceries", { json("notes", ["action": "create", "title": "Groceries", "content": "- [ ] eggs"]) }),
            ("remember mia text", { json("remember", ["text": "The user's daughter is Mia (7)"]) }),
            ("forget mia text", { json("remember", ["fact": "The user's daughter is Mia (7)", "forget": "true"]) }),
            ("remember that", { json("remember", ["fact": "The user's daughter is Mia (7)"]) }),
            ("forget mia", { json("remember", ["fact": "The user's daughter is Mia (7)", "forget": true]) }),
            ("15% of", { json("calculate", ["code": "(1299 * 0.15).toFixed(2)"]) }),
            ("loop forever", { json("calculate", ["code": "while (true) {}"]) }),
            ("days until", { json("calculate", ["code": "console.log('days:'); Math.round((new Date('2027-01-01') - new Date('2026-12-15')) / 864e5)"]) }),
            ("load the calendar", { json("more_tools", ["names": ["calendar"]]) }),
            ("my calendar", { json("calendar", ["action": "list"]) }),
            ("add dentist", { json("calendar", ["action": "add", "title": "Dentist", "from": at(1, 10), "location": "Main St 4"]) }),
            ("remind me to buy", { json("reminders", ["action": "add", "title": "Buy flowers", "due": at(1, 9)]) }),
            ("my reminders", { json("reminders", ["action": "list"]) }),
            ("set a timer", { json("timer", ["action": "set", "minutes": 10, "text": "Pasta is ready"]) }),
            ("quick timer", { json("timer", ["action": "set", "minutes": 0.1, "text": "Tea is ready"]) }),
            ("every morning", { json("schedule", ["action": "add", "task": "Give me a daily brief", "at": at(1, 8), "repeat": "daily"]) }),
            ("in a minute run", { json("schedule", ["action": "add", "task": "Where is China?", "at": isoLocal(Date().addingTimeInterval(65)), "repeat": "none"]) }),
            ("phone number of kate", { json("contacts", ["query": "Kate"]) }),
            ("what did i copy", { json("clipboard", ["action": "read"]) }),
            ("copy the address", { json("clipboard", ["action": "copy", "text": "Main St 4, Springfield"]) }),
            ("plan a trip", { json("skill", ["name": "trip-planner"]) }),
            ("save a skill", { json("save_skill", ["name": "Weekly Review", "description": "a review of my week", "instructions": "1. calendar list for the last 7 days\n2. Summarize."]) }),
        ]
        return map.first { q.contains($0.0) }?.1()
    }

    func reset() throws { used = 0 }
    func close() { isLoaded = false }
    func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        GreedyCheckResult(lines: ["no engine in the Simulator"], matched: false)
    }
}
#endif
