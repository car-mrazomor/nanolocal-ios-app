import Foundation

/// nanocode's chats tool on the phone: the model lists the other chats, reads one, or sends one a message. The phone
/// answers one chat at a time (one model), so a message sent waits in its chat, marked in the sidebar, and is
/// answered when that chat is opened.
@MainActor
enum ChatsTool {
    nonisolated static let schema = ToolSchema.make("chats",
        "The user's other chats on this iPhone, as if they were teammates. action: list (the recent chats: id, title), read (chat: its id; what was said in it), send (chat: its id, or 'new' for a new chat; text: the message, with everything it needs, since that chat doesn't see this one). A message sent waits in that chat and is answered when the user opens it.",
        [("action", "list|read|send", ""), ("chat", "string", "a chat's id (from list), or 'new' with send"), ("text", "string", "")],
        required: ["action"])

    nonisolated static let rules = "- chats: only when the user asks you to hand work to, ask, or tell another of their chats something, or to look at what was said in one.\n"

    static func run(_ a: [String: Any]) throws -> (String, String) {
        let me = AgentContext.scratchID
        let store = ChatStore.shared
        let chat = ((a["chat"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func find() throws -> SavedChat {
            guard let c = store.chats.first(where: { $0.id.uuidString.lowercased() == chat || $0.id.uuidString.lowercased().hasPrefix(chat) && chat.count >= 8 }) else {
                throw AgentFiles.Failure(message: chat.isEmpty ? "give the chat's id (action list shows them)" : "no chat \(chat) on this iPhone")
            }
            return c
        }
        switch a["action"] as? String ?? "" {
        case "list":
            let rows = store.chats.filter { $0.id.uuidString.lowercased() != me }.prefix(30).map {
                "- \($0.id.uuidString.lowercased()) · \($0.title)" + (($0.waiting ?? []).isEmpty ? "" : " · \($0.waiting!.count) message(s) waiting")
            }
            return ("\(rows.count) chats", rows.isEmpty ? "There are no other chats on this iPhone." : rows.joined(separator: "\n"))
        case "read":
            let c = try find()
            let turns = ChatSession.messages(of: c).compactMap { m -> String? in
                switch m.role {
                case .user: return "User: " + m.text
                case .assistant: let t = ReplyText.visible(m.text); return t.isEmpty ? nil : "Assistant: " + t
                default: return nil
                }
            }
            let body = String(turns.joined(separator: "\n\n").suffix(20_000))
            return (c.title, "Chat “\(c.title)” (\(c.id.uuidString.lowercased())):\n\n" + (body.isEmpty ? "(nothing said yet)" : body))
        case "send":
            let text = ((a["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw AgentFiles.Failure(message: "give the text to send") }
            guard !AgentContext.nobody else { throw AgentFiles.Failure(message: "a Nobody chat can't send to other chats") }
            let myTitle = store.chats.first { $0.id.uuidString.lowercased() == me }?.title ?? "new chat"
            let note = ChatLetter.note(from: myTitle, id: me, String(text.prefix(50_000)))
            if chat == "new" {
                let id = store.leaveInNew(note, title: "From “\(myTitle)”")
                return ("Sent to a new chat", "Sent: a new chat (\(id.uuidString.lowercased())) has it, marked in the sidebar. This iPhone answers one chat at a time, so it's answered when the user opens that chat; tell them.")
            }
            let c = try find()
            guard c.id.uuidString.lowercased() != me else { throw AgentFiles.Failure(message: "that's this chat") }
            store.leave(note, in: c.id)
            return ("Sent to “\(c.title)”", "Sent: it waits in chat “\(c.title)”, marked in the sidebar. This iPhone answers one chat at a time, so it's answered when the user opens that chat; tell them.")
        default:
            throw AgentFiles.Failure(message: "action is list, read or send")
        }
    }
}

#if DEBUG
extension ChatsTool {
    /// For testing in the simulator (no model there): a chat, messages sent to it and to a new one, then it opens.
    static func devTest(_ session: ChatSession) {
        let now = Date()
        let target = SavedChat(id: UUID(), title: "Trip to Split", model: "", created: now, updated: now,
                               messages: [.init(role: "user", text: "Plan a weekend in Split"), .init(role: "assistant", text: "Day one: the old town…")])
        ChatStore.shared.save(target)
        let list = (try? run(["action": "list"]))?.1 ?? "list failed"
        let read = (try? run(["action": "read", "chat": target.id.uuidString.lowercased()]))?.1 ?? "read failed"
        let sent = (try? run(["action": "send", "chat": String(target.id.uuidString.lowercased().prefix(8)), "text": "Add a ferry to Hvar on day two."]))?.1 ?? "send failed"
        let new = (try? run(["action": "send", "chat": "new", "text": "Start a packing list."]))?.1 ?? "new failed"
        try? ([list, read, sent, new].joined(separator: "\n---\n")).write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("chatstool.txt"), atomically: true, encoding: .utf8)
        if ProcessInfo.processInfo.environment["NANOCODE_DEV_OPENCHAT"] != nil, let c = ChatStore.shared.chats.first(where: { $0.id == target.id }) { session.open(c) }
    }
}
#endif

/// A message from another chat, as nanocode's server words it (so a server's and the phone's look the same).
enum ChatLetter {
    static func note(from title: String, id: String, _ text: String) -> String {
        // (a chat not saved yet has no id to answer to)
        "A message from the chat “\(title)”" + (id == "unsaved" ? "" : " (id \(id))") + ", sent by its model:\n\n" + text
    }

    /// Who sent it, and what it says; nil for the user's own words.
    static func parse(_ s: String) -> (from: String, body: String)? {
        let head = "A message from the chat “"
        guard s.hasPrefix(head), let close = s.range(of: "”"), let split = s.range(of: "sent by its model:\n\n") else { return nil }
        return (String(s[s.index(s.startIndex, offsetBy: head.count)..<close.lowerBound]), String(s[split.upperBound...]))
    }
}
