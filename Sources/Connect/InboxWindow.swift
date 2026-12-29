import SwiftUI

/// Inbox: the questions the model waits on (`ask_user`), in every chat, the phone's and the servers'; and the
/// server chats with answers you haven't read. As the page's Inbox.
struct InboxWindow: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject var inbox = Inbox.shared
    @ObservedObject var lists = ServerLists.shared
    @ObservedObject var connections = Connections.shared
    let close: () -> Void

    var body: some View {
        let p = theme.palette
        let unread = connections.servers.flatMap { s in (lists.chats[s.id] ?? []).filter { lists.unread(s.id, $0) }.map { (s, $0) } }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if inbox.all.isEmpty && unread.isEmpty {
                    Text("Nothing waiting. When the model needs you to choose or tell it something, its question shows here and in its chat.")
                        .font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color).padding(.vertical, 20)
                }
                if !inbox.all.isEmpty {
                    Text("QUESTIONS").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color)
                    ForEach(inbox.all) { q in
                        QuestionCard(question: q, open: { go(q) })
                    }
                }
                if !unread.isEmpty {
                    Text("UNREAD ANSWERS").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color).padding(.top, 6)
                    ForEach(unread, id: \.1.id) { s, c in
                        Button { chat.openRemote(server: s.id, session: c.id); close() } label: {
                            HStack(spacing: 8) {
                                Circle().fill(p.red.color).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.title.isEmpty ? "untitled" : c.title).font(theme.font(13)).foregroundStyle(p.fg.color).lineLimit(1)
                                    Text(s.name + " · " + c.updated.formatted(.relative(presentation: .named)))
                                        .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 6)
        }
        .frame(maxHeight: 560)
        .task { await inbox.load(); await lists.loadAll() }
    }

    private func go(_ q: Inbox.Question) {
        guard let s = q.server, !q.session.isEmpty else { close(); return }
        if chat.remote?.server != s || chat.remote?.session != q.session { chat.openRemote(server: s, session: q.session) }
        close()
    }
}

/// One question of the model's: its choices or room for an answer, and Decline (it goes on with its best guess).
struct QuestionCard: View {
    @Environment(ThemeStore.self) private var theme
    let question: Inbox.Question
    var open: (() -> Void)? = nil
    @State private var answer = ""
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Icon("help", size: 13, color: p.red.color)
                Text(question.server == nil ? "The model asks" : (Connections.shared.server(question.server)?.name ?? "") + " · " + (question.title.isEmpty ? "a chat" : question.title))
                    .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color).lineLimit(1)
                Spacer()
                if let open { Button("Open", action: open).font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain) }
            }
            Text(question.question).font(theme.font(13.5)).foregroundStyle(p.fg.color).fixedSize(horizontal: false, vertical: true)
            if !question.options.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(question.options, id: \.self) { o in
                        Button(o) { reply(o) }.buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12.5))
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("", text: $answer, prompt: Text(question.options.isEmpty ? "Your answer" : "Or say something else")
                    .foregroundStyle(p.fg.alpha(0.35).color))
                    .font(theme.font(13)).foregroundStyle(p.fg.color).tint(p.red.color)
                    .padding(.horizontal, 10).frame(height: 32)
                    .box(p.inputBg.color, border: p.inputBorder.color, radius: 8)
                    .onSubmit { reply(answer) }
                Button("Answer") { reply(answer) }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12.5, primary: true))
                    .disabled(answer.trimmingCharacters(in: .whitespaces).isEmpty || sending)
                Button("Decline") {
                    sending = true
                    Task { do { try await Inbox.shared.decline(question) } catch { problem = error.localizedDescription }; sending = false }
                }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12.5))
                .disabled(sending)
            }
            if let problem { Text(problem).font(theme.font(11)).foregroundStyle(p.colorError.color) }
        }
        .padding(10)
        .box(p.red.alpha(0.05).color, border: p.red.alpha(0.35).color, radius: 10)
    }

    private func reply(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        sending = true
        Task {
            do { try await Inbox.shared.answer(question, t) } catch { problem = error.localizedDescription }
            sending = false
        }
    }
}

/// The questions of the chat on screen, over the message box: the model's reply waits for them.
struct ChatQuestions: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var inbox = Inbox.shared

    var body: some View {
        let mine = inbox.all.filter { q in
            if let s = q.server { return chat.remote?.server == s && chat.remote?.session == q.session }
            return chat.remote == nil && chat.phase == .generating
        }
        if !mine.isEmpty {
            VStack(spacing: 6) { ForEach(mine) { QuestionCard(question: $0) } }
                .padding(.bottom, 6)
        }
    }
}

/// The context gauge (as the page's): how full the chat's context is. Tapped: the chat's session info.
struct ContextGauge: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @State private var info = false

    var fill: (used: Int, length: Int) {
        if let c = chat.remote?.context, c.length > 0 { return (c.used, c.length) }
        if chat.remote == nil { return (chat.contextUsed, chat.contextLimit) }
        return (0, 0)
    }

    var body: some View {
        let p = theme.palette
        let f = fill
        let part = f.length > 0 ? min(1, Double(f.used) / Double(f.length)) : 0
        let tint = part > 0.85 ? p.colorError : part > 0.6 ? p.colorWarning : p.fg.alpha(0.55)
        if f.length > 0 && f.used > 0 {
            Button { info = true } label: {
                HStack(spacing: 5) {
                    ZStack {
                        Circle().stroke(p.fg.alpha(0.12).color, lineWidth: 2)
                        Circle().trim(from: 0, to: part).stroke(tint.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 12, height: 12)
                    Text("\(Int((part * 100).rounded()))%").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(p.fg.alpha(0.55).color)
                }
                .padding(.horizontal, 4).frame(height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Context \(Int((part * 100).rounded())) percent full. Session info")
            .popover(isPresented: $info) { SessionInfo(chat: chat).presentationCompactAdaptation(.popover) }
        }
    }
}

/// Session info: what the chat is, where it runs, how much of the context it fills and what it cost.
struct SessionInfo: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @State private var server: JSON = [:]

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Text("SESSION").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color).padding(.bottom, 2)
            ForEach(rows, id: \.0) { k, v in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(k).font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.5).color).frame(width: 78, alignment: .leading)
                    Text(v).font(theme.font(12)).foregroundStyle(p.fg.color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // a new chat from where this one got to
            Button("Hand off to a new chat") { chat.handOff() }
                .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                .disabled(chat.phase == .generating || !chat.messages.contains { $0.role == .assistant })
                .padding(.bottom, 12)
        }
        .padding(14).frame(width: 300, alignment: .leading)
        .background(p.panel.color)
        .task {
            guard let r = chat.remote, let s = r.session, let c = Connections.shared.client(r.server),
                  let j = try? await c.get("/v1/sessions/" + ChatSession.path(s) + "/info") else { return }
            server = j
        }
    }

    private var rows: [(String, String)] {
        var out: [(String, String)] = []
        let n = NumberFormatter.localizedString
        if let r = chat.remote {
            out.append(("Runs on", (chat.serverName ?? "server") + (Connections.shared.server(r.server).map { " · " + $0.shortAddress } ?? "")))
            out.append(("Model", server.str("model") ?? r.model))
            if let id = r.session { out.append(("Session", id)) }
            if let f = server.str("folder") { out.append(("Folder", f)) }
            if let used = server.num("used_tokens"), let len = server.num("context_length") {
                out.append(("Context", "\(n(NSNumber(value: used), .decimal)) of \(n(NSNumber(value: len), .decimal)) tokens" + (server.bool("auto_compact") ? " · compacts itself" : "")))
            }
            if let i = server.num("tokens_in") { out.append(("Tokens", ChatSession.tokens(i) + " in · " + ChatSession.tokens(server.num("tokens_out") ?? 0) + " out")) }
            if let cost = server.num("cost"), cost > 0 { out.append(("Cost", String(format: "$%.4f", cost))) }
            if let t = server.num("created") { out.append(("Started", Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened))) }
        } else {
            out.append(("Runs on", "This iPhone · nothing leaves it"))
            out.append(("Model", chat.modelName))
            out.append(("Context", "\(n(NSNumber(value: chat.contextUsed), .decimal)) of \(n(NSNumber(value: chat.contextLimit), .decimal)) tokens"))
            out.append(("Messages", "\(chat.messages.filter { $0.role == .user || $0.role == .assistant }.count)"))
            if let saved = ChatStore.shared.chats.first(where: { $0.id == chat.chatID }) {
                out.append(("Started", saved.created.formatted(date: .abbreviated, time: .shortened)))
            }
            let scratch = AgentFiles.scratchFiles(AgentContext.scratchID)
            out.append(("Scratch", scratch.isEmpty ? "empty (the model's own scratch/ for this chat)" : scratch.prefix(8).joined(separator: ", ") + (scratch.count > 8 ? " …" : "")))
        }
        return out
    }
}
