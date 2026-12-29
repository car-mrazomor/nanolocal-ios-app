import SwiftUI

/// @mentions, as the page has them: type @ in the box for notes, documents, files and other chats. On the phone the
/// one you pick goes with your message (its text, as an attachment); on a server, it's the server's own `@…`.
enum Mentions {
    struct Item: Identifiable, Hashable {
        var id: String { kind + ":" + key }
        let kind: String        // note, doc, chat, file, or a server's kind
        let key: String
        let label: String
        /// What replaces "@query" in the box.
        let insert: String
    }

    /// The word being typed, if it's an @mention: what follows @, at the end of the box.
    static func query(_ text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        let q = String(text[text.index(after: at)...])
        return q.contains(where: \.isNewline) || q.count > 40 || q.hasSuffix(" ") ? nil : q
    }

    @MainActor static func local(_ q: String, chat: ChatSession) -> [Item] {
        let ql = q.lowercased()
        func ok(_ s: String) -> Bool { ql.isEmpty || s.lowercased().contains(ql) }
        if !NotesStore.shared.loaded { NotesStore.shared.load() }
        var out: [Item] = []
        out += NotesStore.shared.list.filter { ok($0.title) && !$0.title.isEmpty }.prefix(6)
            .map { Item(kind: "note", key: $0.id, label: $0.title, insert: "@" + $0.title + " ") }
        out += LocalStudio.shared.docs.filter { ok($0.title) }.prefix(5)
            .map { Item(kind: "doc", key: $0.id, label: $0.title, insert: "@" + $0.title + " ") }
        out += ChatStore.shared.chats.filter { $0.id != chat.chatID && ok($0.title) }.prefix(5)
            .map { Item(kind: "chat", key: $0.id.uuidString, label: $0.title, insert: "@" + $0.title + " ") }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: AgentFiles.root.path)) ?? []
        out += files.filter { !$0.hasPrefix(".") && ok($0) }.sorted().prefix(5)
            .map { Item(kind: "file", key: $0, label: $0, insert: "@" + $0 + " ") }
        return out
    }

    @MainActor static func server(_ q: String, chat: ChatSession) async -> [Item] {
        guard let r = chat.remote, let c = Connections.shared.client(r.server),
              let j = try? await c.get("/v1/mentions?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) else { return [] }
        return (j.arr("data") ?? []).prefix(12).map {
            Item(kind: $0.str("kind") ?? "", key: $0.str("insert") ?? "", label: $0.str("label") ?? "", insert: ($0.str("insert") ?? "") + " ")
        }
    }

    /// On the phone: what goes with the message for a mention (a long chat cut to its last part).
    @MainActor static func attachment(_ item: Item) -> ChatAttachment? {
        var text = ""
        switch item.kind {
        case "note": text = NotesStore.shared.list.first { $0.id == item.key }.map { "# " + $0.title + "\n\n" + $0.content } ?? ""
        case "doc": text = LocalStudio.shared.doc(item.key).map { "# " + $0.title + "\n\n" + $0.content } ?? ""
        case "chat":
            guard let saved = ChatStore.shared.chats.first(where: { $0.id.uuidString == item.key }) else { return nil }
            text = saved.messages.filter { $0.role == "user" || $0.role == "assistant" }
                .map { ($0.role == "user" ? "User: " : "Assistant: ") + ReplyText.visible($0.text) }.joined(separator: "\n\n")
            if text.count > 12_000 { text = "…" + String(text.suffix(12_000)) }
        case "file":
            text = (try? String(contentsOf: AgentFiles.root.appendingPathComponent(item.key), encoding: .utf8)) ?? ""
        default: return nil
        }
        guard !text.isEmpty else { return nil }
        return ChatAttachment(kind: .file, name: item.label, doc: AttachedDocument(name: item.label, isPDF: false, pages: [text]))
    }
}

/// The list over the box while an @mention is typed.
struct MentionList: View {
    @Environment(ThemeStore.self) private var theme
    let items: [Mentions.Item]
    let pick: (Mentions.Item) -> Void

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { it in
                    Button { pick(it) } label: {
                        HStack(spacing: 8) {
                            Icon(icon(it.kind), size: 13, color: p.fg.alpha(0.6).color)
                            Text(it.label).font(theme.font(12.5)).foregroundStyle(p.fg.color).lineLimit(1)
                            Spacer()
                            Text(it.kind).font(theme.font(10)).foregroundStyle(p.fg.alpha(0.4).color)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(HoverTint(radius: 6))
                }
            }
        }
        .frame(maxHeight: 200)
        .fixedSize(horizontal: false, vertical: true)
        .box(p.panel.color, border: p.border.color, radius: 10)
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "note": return "note"
        case "doc": return "notebook"
        case "chat": return "chat"
        case "agent": return "bot"
        default: return "file"
        }
    }
}

extension ChatSession {
    /// Hand off: a new chat that starts from where this one got to. On a server, its own /handoff (a summary by
    /// the model); on the phone, what was asked and where it ended, in the box to send or add to.
    func handOff() {
        if remote != nil { remoteHandOff(); return }
        guard phase != .generating, messages.contains(where: { $0.role == .assistant }) else { return }
        let title = ChatStore.shared.chats.first { $0.id == chatID }?.title ?? "our last chat"
        let asked = messages.filter { $0.role == .user }.suffix(8).map { "- " + String($0.text.prefix(160)) }.joined(separator: "\n")
        let last = messages.last { $0.role == .assistant }.map { String(ReplyText.visible($0.text).prefix(1500)) } ?? ""
        newChat()
        StudioNav.shared.ask = "Let's carry on from “\(title)”. What I asked there:\n\(asked)\n\nWhere it ended:\n\(last)\n\nNext: "
    }
}
