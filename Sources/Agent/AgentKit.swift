import Foundation

/// The model's tools by group, each with a switch in Settings → Agent → Tools (all on at first). Every tool's description
/// goes into the model's prompt, so what's switched off leaves it more room.
enum ToolGroup: String, CaseIterable, Identifiable {
    case notes, files, memory, map, calculate, calendar, reminders, contacts, timer, schedule, clipboard, skills, studio, classify, chats

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notes: return "Notes"
        case .files: return "Files"
        case .memory: return "Memory"
        case .map: return "Map"
        case .calculate: return "Calculator"
        case .calendar: return "Calendar"
        case .reminders: return "Reminders"
        case .contacts: return "Contacts"
        case .timer: return "Timers"
        case .schedule: return "Scheduled tasks"
        case .clipboard: return "Clipboard"
        case .skills: return "Skills"
        case .studio: return "Documents, boards, widgets & apps"
        case .classify: return "Sorting"
        case .chats: return "Other chats"
        }
    }

    var hint: String {
        switch self {
        case .notes: return "Reads and writes your notes and lists."
        case .files: return "Makes files for you: documents, tables, code, PDFs."
        case .memory: return "Remembers what you tell it about yourself, for every chat."
        case .map: return "Shows places on a map, offline."
        case .calculate: return "Exact maths, dates and conversions (runs JavaScript on the phone)."
        case .calendar: return "Reads and adds events in your calendar (asks for access the first time)."
        case .reminders: return "Reads and adds to the Reminders app (asks for access the first time)."
        case .contacts: return "Looks up people's numbers, emails and birthdays (asks for access the first time)."
        case .timer: return "Timers and quick reminder notifications."
        case .schedule: return "Tasks for later: at the time you get a notification, and opening it runs the task."
        case .clipboard: return "Reads what you copied, or copies text for you."
        case .skills: return "Instructions for kinds of tasks (trip planning, a CV…): built in, saved by the model, or yours."
        case .studio: return "Writes documents and draws boards with you, shows live widgets in the chat, builds apps for your Home screen."
        case .classify: return "Sorts many items into labels (messages, reviews, rows of a table), a batch at a time."
        case .chats: return "Reads your other chats, and leaves a message in one for it to answer when you open it."
        }
    }

    /// The tool names in the group.
    var tools: [String] {
        switch self {
        case .notes: return ["notes"]
        case .files: return ["read", "write", "edit"]
        case .memory: return ["remember"]
        case .map: return ["map"]
        case .calculate: return ["calculate"]
        case .calendar: return ["calendar"]
        case .reminders: return ["reminders"]
        case .contacts: return ["contacts"]
        case .timer: return ["timer"]
        case .schedule: return ["schedule"]
        case .clipboard: return ["clipboard"]
        case .skills: return ["skill", "save_skill"]
        case .studio: return ["document", "canvas", "widget", "app"]
        case .classify: return ["classify"]
        case .chats: return ["chats"]
        }
    }

    static func of(_ tool: String) -> ToolGroup? { allCases.first { $0.tools.contains(tool) } }

    /// Used less often: in a small context only named, and loaded with more_tools.
    /// (Notes too: a small model given its schema up front reaches for it whatever the question.)
    var deferrable: Bool { ![.files, .memory, .map, .calculate].contains(self) }

    /// What a deferred group is, in a few words.
    var brief: String {
        switch self {
        case .notes: return "notes (the user's notes, lists and todos: only when they ask about them)"
        case .calendar: return "calendar (events)"
        case .reminders: return "reminders (the Reminders app)"
        case .contacts: return "contacts"
        case .timer: return "timer (timers, reminder notifications)"
        case .schedule: return "schedule (tasks to run later or regularly)"
        case .clipboard: return "clipboard"
        case .studio: return "document, canvas, widget, app (documents, whiteboards, live pages in the chat, Home screen apps)"
        case .classify: return "classify (sorting many items into labels)"
        case .chats: return "chats (the user's other chats: list, read, send one a message)"
        case .skills: return "skill, save_skill (instructions for trips, CVs, daily briefs, meal plans, email triage, studying, and saved ones)"
        default: return rawValue
        }
    }

    static let moreToolsSchema = ToolSchema.make("more_tools", "Load more tools by name; then call them.", [("names", "array", "")], required: ["names"])

    var key: String { "nc.tool." + rawValue }
    var on: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// On, and not memory or skills in a Nobody chat.
    static var enabled: [ToolGroup] { allCases.filter { $0.on && !(AgentContext.nobody && ($0 == .memory || $0 == .skills)) } }

    /// The function signatures for the prompt.
    var schemas: String {
        switch self {
        case .notes: return NotesStore.toolSchema.trimmingCharacters(in: .whitespacesAndNewlines)
        case .files: return AgentFiles.schemas
        case .memory: return Memory.schema
        case .map: return WorldMap.schema
        case .calculate: return Calculator.schema
        case .calendar: return PersonalTools.calendarSchema
        case .reminders: return PersonalTools.remindersSchema
        case .contacts: return PersonalTools.contactsSchema
        case .timer: return Timers.timerSchema
        case .schedule: return Timers.scheduleSchema
        case .clipboard: return PersonalTools.clipboardSchema
        case .skills: return Skills.schemas
        case .studio: return StudioTools.schemas
        case .classify: return Classify.schema
        case .chats: return ChatsTool.schema
        }
    }

    /// When to use them (lines for "When to use them:").
    var rules: String {
        switch self {
        case .notes: return "- Use notes only when the user asks about their notes, lists or todos, or to save something to one. Not for other questions. For a list (\"add milk to my shopping list\"), search notes first, then append to the right one.\n"
        case .files: return AgentFiles.rules
        case .memory: return Memory.rules
        case .map: return "- Asked where a place is, show it with map.\n"
        case .calculate: return "- Use calculate for arithmetic, percentages and date differences.\n"
        case .calendar: return ""
        case .reminders: return ""
        case .contacts: return ""
        case .timer: return ""
        case .schedule: return ""
        case .clipboard: return ""
        case .skills: return Skills.rules
        case .studio: return StudioTools.rules
        case .classify: return Classify.rules
        case .chats: return ChatsTool.rules
        }
    }
}

/// What the model knows from outside the chat (memory, the skills), as it was when the chat began: a fact saved or a
/// skill made during the chat is in the chat already, and the prompt staying the same keeps the model from reading
/// the whole chat again.
enum AgentContext {
    /// A Nobody chat: no memory and no skills.
    static var nobody = false
    /// The chat's scratch folder's name (its id; "unsaved" until it's saved).
    static var scratchID = "unsaved"
    /// The chat's prompt is the compact one (a small context): some tools are loaded with more_tools first.
    static var compactNow = false

    private static var frozen: String?

    /// Taken again for a new chat (or another chat opened).
    static func freeze() { frozenMemory = Memory.promptText(); frozen = frozenMemory! + Skills.promptText() }
    private static var frozenMemory: String?

    /// Only the memory (a compact prompt lists the skills when they're loaded).
    static var memoryText: String {
        if nobody { return "" }
        if frozenMemory == nil { freeze() }
        return frozenMemory ?? ""
    }

    static var text: String {
        if nobody { return "" }
        if frozen == nil { freeze() }
        return frozen ?? ""
    }

    /// The tools that are on, as a key: when it changes, the model is told about its tools again.
    static var toolsKey: String { ToolGroup.enabled.map(\.rawValue).joined(separator: ",") + (nobody ? " nobody" : "") }

    /// About how many tokens the tool descriptions take (3.3 characters a token).
    static func toolTokens(web: Bool, compact: Bool) -> Int { AgentTools.preamble(web: web, compact: compact).count * 10 / 33 }

    /// A context this small gets the compact prompt.
    static func compact(_ context: Int) -> Bool { context <= 4096 }
}

/// A tool's signature for the prompt, as short as it can be: every tool's goes into the model's context, and
/// Qwen4's is 4,096 tokens. `props`: (name, type, what it is); the type "string", "number", "integer", "boolean",
/// "array" (of strings), or "a|b|c" for one of those words.
enum ToolSchema {
    static func make(_ name: String, _ description: String, _ props: [(String, String, String)], required: [String] = []) -> String {
        func q(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") }
        let ps = props.map { n, t, d -> String in
            var body: String
            if t.contains("|") { body = #""type":"string","enum":["# + t.split(separator: "|").map { q(String($0)) }.joined(separator: ",") + "]" }
            else if t == "array" { body = #""type":"array","items":{"type":"string"}"# }
            else { body = #""type":"# + q(t) }
            if !d.isEmpty { body += #","description":"# + q(d) }
            return q(n) + ":{" + body + "}"
        }
        return #"{"type":"function","function":{"name":"# + q(name) + #","description":"# + q(description)
            + #","parameters":{"type":"object","properties":{"# + ps.joined(separator: ",") + "}"
            + (required.isEmpty ? "" : #","required":["# + required.map(q).joined(separator: ",") + "]") + "}}}"
    }
}
