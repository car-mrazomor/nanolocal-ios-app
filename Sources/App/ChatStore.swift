import Foundation

/// One saved chat: what was said, with which model, and when. A JSON file per chat in Application Support/chats.
struct SavedChat: Codable, Identifiable, Equatable {
    struct Message: Codable, Equatable {
        let role: String
        let text: String
        var sources: [WebSource]?
        var icon: String?
        var summary: String?
        var detail: String?
        var tool: String?
        var args: String?
        var images: [String]?
        var files: [String]?
        /// What the model was given for a question with attachments (their text, then the question).
        var prompt: String?
        /// When it was said (seconds since 1970); chats saved before this kept no time.
        var time: Double?
    }

    let id: UUID
    var title: String
    var model: String
    let created: Date
    var updated: Date
    var messages: [Message]
    /// Named by you (Rename): the title stays.
    var renamed: Bool?
    /// Kept at the top of the list (Pin).
    var pinned: Bool?
    /// Answered while you were in another chat: a dot until it's opened.
    var unread: Bool?
    /// Messages from other chats (the chats tool), answered when it's opened.
    var waiting: [String]?
}

/// The saved chats, newest first. Chats stay on the phone.
@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()

    @Published private(set) var chats: [SavedChat] = []

    private let dir: URL

    private init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        chats = files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(SavedChat.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
        sweepFiles()
    }

    /// Pictures, videos and files no saved chat uses any more (a chat deleted, a chip taken off with ×), a day old:
    /// they go, so the phone doesn't fill up with them.
    private func sweepFiles() {
        var used = Set<String>()
        for c in chats {
            for m in c.messages {
                for i in m.images ?? [] { used.insert(i) }
                for f in m.files ?? [] {
                    let parts = f.components(separatedBy: "\u{1F}")
                    if parts.count > 1, let top = parts[1].split(separator: "/").first { used.insert(String(top)) }
                }
            }
        }
        let folder = ChatAttachment.folder
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let dayAgo = Date().addingTimeInterval(-86_400)
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for e in entries where !used.contains(e.lastPathComponent) {
                let changed = (try? e.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if changed < dayAgo { try? fm.removeItem(at: e) }
            }
        }
    }

    private func url(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString + ".json") }

    func save(_ chat: SavedChat) {
        chats.removeAll { $0.id == chat.id }
        chats.insert(chat, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(chat) { try? data.write(to: url(chat.id), options: .atomic) }
    }

    func setPinned(_ id: UUID, _ on: Bool) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].pinned = on ? true : nil
        write(chats[i])
    }

    func setUnread(_ id: UUID, _ on: Bool) {
        guard let i = chats.firstIndex(where: { $0.id == id }), (chats[i].unread == true) != on else { return }
        chats[i].unread = on ? true : nil
        write(chats[i])
    }

    func rename(_ id: UUID, to title: String) {
        guard var c = chats.first(where: { $0.id == id }) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        c.title = t
        c.renamed = true
        let i = chats.firstIndex { $0.id == id }!
        chats[i] = c
        write(c)
    }

    /// A chat as Markdown, for Export.
    static func markdown(_ c: SavedChat) -> String {
        var out = "# \(c.title)\n\n"
        for m in c.messages {
            switch m.role {
            case "user": out += "**You**\n\n\(m.text)\n\n"
            case "assistant":
                let a = ReplyText.visible(m.text)
                if !a.isEmpty { out += "**\(c.model)**\n\n\(a)\n\n" }
            case "tool":
                // the step, what it was asked, and why it failed: an export shows what went wrong
                out += "> \(m.text)\(m.summary.map { " → " + $0 } ?? "")\n"
                if let a = m.args, !a.isEmpty, a != "{}" { out += "> `\(m.tool ?? "tool") \(a.prefix(m.summary == "Error" ? 8000 : 300))`\n" }
                if m.summary == "Error", let d = m.detail, !d.isEmpty { out += "> \(d.prefix(300))\n" }
                out += "\n"
            case "note": out += "_\(m.text)_\n\n"
            default: break
            }
        }
        return out
    }

    /// A message from another chat, left to be answered when this one is opened.
    func leave(_ message: String, in id: UUID) {
        guard let i = chats.firstIndex(where: { $0.id == id }) else { return }
        chats[i].waiting = (chats[i].waiting ?? []) + [message]
        chats[i].unread = true
        write(chats[i])
    }

    /// A new chat with only a message waiting in it.
    func leaveInNew(_ message: String, title: String) -> UUID {
        let now = Date()
        let c = SavedChat(id: UUID(), title: title, model: "", created: now, updated: now, messages: [], renamed: true, unread: true, waiting: [message])
        save(c)
        return c.id
    }

    /// What's waiting in a chat, taken (it's being answered).
    func takeWaiting(_ id: UUID) -> [String] {
        guard let i = chats.firstIndex(where: { $0.id == id }), let w = chats[i].waiting, !w.isEmpty else { return [] }
        chats[i].waiting = nil
        write(chats[i])
        return w
    }

    private func write(_ chat: SavedChat) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(chat) { try? data.write(to: url(chat.id), options: .atomic) }
    }

    func delete(_ id: UUID) {
        chats.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: url(id))
    }

    /// "Explain why the sky is blue…": the first question, on one line.
    static func title(from text: String) -> String {
        var t = text
        if t.hasPrefix("📄 "), let nl = t.firstIndex(of: "\n") { t = String(t[t.index(after: nl)...]) }
        t = t.split(whereSeparator: \.isNewline).first.map(String.init) ?? t
        t = t.trimmingCharacters(in: .whitespaces)
        return t.count > 60 ? String(t.prefix(58)) + "…" : (t.isEmpty ? "New chat" : t)
    }
}
