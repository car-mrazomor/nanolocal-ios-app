import SwiftUI

/// Search and do (⌘K), as the page's: what you can do, then the chats that mention your words (the phone's, and
/// the open server's), with the matching part.
struct CommandMenu: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    let open: (LocalWindow) -> Void
    let notes: () -> Void
    let close: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var serverHits: [JSON] = []

    struct Action: Identifiable {
        let id: String
        let icon: String
        let run: () -> Void
    }

    private var actions: [Action] {
        var a: [Action] = [
            Action(id: "New chat", icon: "plus") { chat.newChat() },
            Action(id: "Documents", icon: "note") { open(.documents) },
            Action(id: "Canvas", icon: "palette") { open(.canvas) },
            Action(id: "Home (apps)", icon: "grid") { open(.home) },
            Action(id: "Inbox", icon: "inbox") { open(.inbox) },
            Action(id: "Notes", icon: "notebook") { notes() },
            Action(id: "Files", icon: "folder") { open(.files) },
            Action(id: "Chats", icon: "chat") { open(.chats) },
            Action(id: "Servers", icon: "plug") { open(.servers) },
            Action(id: "Backups", icon: "archive") { open(.backups) },
            Action(id: "Theme", icon: "palette") { open(.theme) },
            Action(id: "Settings", icon: "gear") { open(.settings) },
        ]
        if !Connections.shared.servers.isEmpty { a.append(Action(id: "Server: changes, files, terminal", icon: "term") { open(.server) }) }
        if chat.messages.contains(where: { $0.role == .assistant }) {
            a.append(Action(id: "Hand off to a new chat", icon: "fork") { chat.handOff() })
        }
        if let id = chat.chatID, chat.remote == nil, let saved = ChatStore.shared.chats.first(where: { $0.id == id }) {
            a.append(Action(id: saved.pinned == true ? "Unpin this chat" : "Pin this chat", icon: "pin") { ChatStore.shared.setPinned(id, saved.pinned != true) })
        }
        return a
    }

    private var shownActions: [Action] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? actions : actions.filter { $0.id.lowercased().contains(q) }
    }

    /// The phone's chats with the words: in the title, or a message (with the part that matches).
    private var localHits: [(SavedChat, String)] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        var out: [(SavedChat, String)] = []
        for c in ChatStore.shared.chats {
            if c.title.localizedCaseInsensitiveContains(q) { out.append((c, "")); continue }
            if let m = c.messages.first(where: { $0.text.localizedCaseInsensitiveContains(q) }), let r = m.text.range(of: q, options: .caseInsensitive) {
                let start = m.text.index(r.lowerBound, offsetBy: -40, limitedBy: m.text.startIndex) ?? m.text.startIndex
                let end = m.text.index(r.upperBound, offsetBy: 60, limitedBy: m.text.endIndex) ?? m.text.endIndex
                out.append((c, (start > m.text.startIndex ? "…" : "") + m.text[start..<end].replacingOccurrences(of: "\n", with: " ") + "…"))
            }
            if out.count >= 20 { break }
        }
        return out
    }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon("search", size: 15, color: p.fg.alpha(0.5).color)
                TextField("", text: $query, prompt: Text("Search chats, or do something…").foregroundStyle(p.fg.alpha(0.35).color))
                    .font(theme.font(14)).foregroundStyle(p.fg.color).focused($focused)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onSubmit { if let first = shownActions.first, localHits.isEmpty { first.run(); close() } }
            }
            .padding(.horizontal, 10).frame(height: 38)
            .box(p.inputBg.color, border: p.inputBorder.color, radius: 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shownActions) { a in
                        row(icon: a.icon, title: a.id, detail: "") { a.run(); close() }
                    }
                    let hits = localHits
                    if !hits.isEmpty { header("Chats on this iPhone") }
                    ForEach(hits, id: \.0.id) { c, snippet in
                        row(icon: "chat", title: c.title, detail: snippet) { chat.open(c); close() }
                    }
                    if !serverHits.isEmpty, chat.remote != nil { header("Chats on " + (chat.serverName ?? "the server")) }
                    ForEach(serverHits.indices, id: \.self) { i in
                        let h = serverHits[i]
                        row(icon: "plug", title: h.str("title") ?? "untitled", detail: h.str("snippet") ?? h.str("match") ?? "") {
                            if let r = chat.remote, let id = h.str("id") ?? h.str("session_id") { chat.openRemote(server: r.server, session: id) }
                            close()
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 520)
        .onAppear { focused = true }
        .task(id: query) {
            guard let r = chat.remote, query.count >= 2, let c = Connections.shared.client(r.server) else { serverHits = []; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            serverHits = (try? await c.get("/v1/search?q=" + (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")).arr("data")) ?? []
        }
    }

    private func header(_ t: String) -> some View {
        Text(t.uppercased()).font(theme.rem(0.7)).tracking(0.5).foregroundStyle(theme.palette.fg.alpha(0.55).color).padding(.top, 10).padding(.bottom, 2)
    }

    private func row(icon: String, title: String, detail: String, _ action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            HStack(spacing: 10) {
                Icon(icon, size: 14, color: p.fg.alpha(0.6).color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(theme.font(13)).foregroundStyle(p.fg.color).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color).lineLimit(2) }
                }
                Spacer()
            }
            .padding(.vertical, 7).padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 6))
    }
}

/// With a keyboard (an iPad's, or one paired with the iPhone): ⌘K search and do, ⌘N a new chat, ⌘, Settings.
struct KeyShortcuts: ViewModifier {
    @Binding var window: LocalWindow?
    @ObservedObject var chat: ChatSession

    func body(content: Content) -> some View {
        content.background {
            Group {
                Button("Search and do") { withAnimation(.easeOut(duration: 0.2)) { window = window == .command ? nil : .command } }
                    .keyboardShortcut("k", modifiers: .command)
                Button("New chat") { chat.newChat() }.keyboardShortcut("n", modifiers: .command)
                Button("Settings") { withAnimation(.easeOut(duration: 0.2)) { window = .settings } }.keyboardShortcut(",", modifiers: .command)
            }
            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
