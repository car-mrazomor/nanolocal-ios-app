import Foundation
import UIKit

/// The server side of the backend seam. A chat is either on this iPhone (the engines and tools in ChatSession, as
/// before) or on a nanocode server: then its turns are `POST /v1/runs` and the run's events (SSE, resumed with
/// `?after=` when the connection drops), and the chat itself lives on the server (`/v1/sessions…`). Nothing of a
/// phone chat goes to a server: only what is typed in a chat started on one.
@MainActor protocol ChatBackend {
    /// What the chat runs on, as the model pill shows it.
    var label: String { get }
}

/// A chat on a server: which server, which of its chats, and the turn being written.
struct RemoteChat: Equatable {
    let server: UUID
    /// The server's chat id: nil until the first turn starts it.
    var session: String?
    var title = ""
    /// The run being written, and the task following its events.
    var run: String?
    /// The server's model (`/v1/workspace`).
    var model = ""
    /// A message the server couldn't be reached for: it goes when it's back.
    var held: Held?
    /// `GET /v1/sessions/{id}/context`.
    var context: ContextInfo?
    /// A temporary chat (the Nobody chat on a server: never saved or listed).
    var temporary = false
    /// Answers only, normal, every step opened.
    var view = 0

    struct Held: Equatable {
        let body: [String: AnyHashable]
        let text: String
    }

    struct ContextInfo: Equatable {
        var used = 0, length = 0
        var percent: Double = 0
        var cost: Double = 0
        var autoCompact = false
    }
}

@MainActor extension RemoteChat: ChatBackend {
    var label: String { Connections.shared.server(server)?.name ?? "server" }
}

extension ChatSession {
    var onServer: Bool { remote != nil }
    var serverName: String? { remote.map { $0.label } }

    // MARK: Switching sides

    /// A new chat on a server (picked like a model). The phone's model stays loaded, parked, for the phone's chats.
    func useServer(_ id: UUID) {
        guard phase != .generating, phase != .loading else { return }
        if nobody { endNobody { self.useServer(id) }; return }
        park()
        followTask?.cancel()
        steering = []
        queued = []
        remote = RemoteChat(server: id)
        messages = []
        attachments = []
        closePeek()
        Task { await loadWorkspace() }
    }

    /// Back to this iPhone: a new chat with the phone's model.
    func usePhone() {
        guard remote != nil, phase != .generating else { return }
        leaveServer()
        newChat()
    }

    /// Leaving a server chat (for the phone, or another chat): the phone's model as it was.
    func leaveServer() {
        guard remote != nil else { return }
        followTask?.cancel()
        followTask = nil
        steering = []
        queued = []
        remote = nil
        messages = []
        phase = parkedPhase ?? .idle
        parkedPhase = nil
        typingLabel = Self.readingLabel
        if phase == .idle || phase.isFailure { load() }
    }

    private func park() {
        if remote == nil { parkedPhase = phase }
        phase = .ready
        typingLabel = Self.readingLabel
        status = ""
    }

    private var client: Client? { remote.flatMap { Connections.shared.client($0.server) } }

    func loadWorkspace() async {
        guard let c = client, let json = try? await c.get("/v1/workspace") else { return }
        remote?.model = json.str("model") ?? ""
        objectWillChange.send()
    }

    // MARK: Opening one of its chats

    /// Opens a chat of the server: its turns, and a reply still being written picked up where it is.
    func openRemote(server id: UUID, session: String) {
        guard phase != .generating || remote?.server == id else { return }
        if remote == nil {
            if nobody { endNobody { self.openRemote(server: id, session: session) }; return }
            park()
        }
        followTask?.cancel()
        let keepModel = remote?.server == id ? remote?.model ?? "" : ""
        remote = RemoteChat(server: id, session: session)
        remote?.model = keepModel
        phase = .ready
        messages = []
        closePeek()
        ServerLists.shared.seen(id, session)
        Task {
            if keepModel.isEmpty { await loadWorkspace() }
            await reloadRemote()
        }
    }

    /// The chat as the server has it now.
    func reloadRemote() async {
        guard let r = remote, let sid = r.session, let c = client else { return }
        let data: JSON
        do { data = try await c.get("/v1/sessions/" + Self.path(sid)) } catch {
            messages = [ChatMessage(role: .note, text: "Can't open this chat: " + error.localizedDescription)]
            return
        }
        guard remote?.session == sid else { return }
        remote?.title = data.str("title") ?? ""
        messages = Self.remoteMessages(data.arr("turns"))
        if let run = data.obj("run"), let runID = run.str("id") {
            messages.append(ChatMessage(role: .user, text: Self.splitFiles(run.str("prompt") ?? "").text, time: nil))
            follow(runID)
        }
        Task { await loadContext() }
    }

    /// A saved chat's turns as the chat shows them: your messages, replies, and each tool call as a step.
    static func remoteMessages(_ turns: [JSON]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var tools: [String: Int] = [:]
        for t in turns {
            let time = t.num("time").map { Date(timeIntervalSince1970: $0) }
            switch t.str("role") {
            case "user":
                let (text, files) = splitFiles(t.str("text") ?? "")
                var m = ChatMessage(role: .user, text: text, time: time)
                m.files = files
                out.append(m)
            case "assistant":
                out.append(ChatMessage(role: .assistant, text: t.str("text") ?? "", time: time))
            case "tool":
                let id = t.str("id") ?? UUID().uuidString
                out.append(toolStep(name: t.str("name") ?? "tool", arguments: t["arguments"], running: false))
                tools[id] = out.count - 1
            case "tool_result":
                if let i = tools[t.str("id") ?? ""] {
                    finish(&out[i], output: t.str("text") ?? "", error: t.bool("is_error"))
                }
            case "screen":
                out.append(ChatMessage(role: .note, text: t.str("text") ?? ""))
            default: break
            }
        }
        return out
    }

    /// A tool call as a step: the same icon and words as the phone's own tools.
    static func toolStep(name: String, arguments: Any?, running: Bool) -> ChatMessage {
        let args = arguments as? [String: Any] ?? [:]
        let label = AgentTools.label(AgentTools.Call(name: name, arguments: args))
        var row = ChatMessage(role: .tool, text: label.subject.isEmpty ? label.title : label.title + ": " + label.subject)
        row.icon = label.icon
        row.tool = name
        row.running = running
        if let d = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]) { row.args = String(data: d, encoding: .utf8) ?? "" }
        return row
    }

    static func finish(_ m: inout ChatMessage, output: String, error: Bool) {
        m.running = false
        m.summary = error ? "Error" : summary(output)
        m.detail = output
    }

    /// One line of what a tool gave back.
    static func summary(_ output: String) -> String {
        let first = output.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        if first.isEmpty { return "Done" }
        return first.count > 60 ? String(first.prefix(58)) + "…" : first
    }

    /// The page's splitFiles: a message's "[file: …]" lines are its attachments.
    static func splitFiles(_ text: String) -> (text: String, files: [String]) {
        var files: [String] = []
        var kept: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let r = line.range(of: #"^\[(?:file|attached|uploaded)[^\]]*: ([^\]]+)\]$"#, options: .regularExpression) {
                files.append(String(line[r]).replacingOccurrences(of: #"^\[[^:]*: |\]$"#, with: "", options: .regularExpression))
            } else { kept.append(line) }
        }
        return (kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), files)
    }

    static func path(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id }

    // MARK: Sending

    /// Your message on a server: a run in this chat. While a reply is being written it goes into it (the model
    /// reads it at its next step), or after it (`after: true`).
    func remoteSend(_ text: String, after: Bool = false) {
        guard var r = remote else { return }
        guard Connections.shared.role(r.server).canSend else {
            messages.append(ChatMessage(role: .note, text: "You can read along here, not send: you joined as a viewer."))
            return
        }
        let pics = attachments.filter { $0.kind == .picture }
        let others = attachments.filter { $0.kind != .picture }
        if phase == .generating, let run = r.run, pics.isEmpty, others.isEmpty {
            if after { queued.append(text) } else {
                steering.append(text)
                Task { await steer(run, text) }
            }
            return
        }
        guard phase != .generating else { return }
        var body: [String: Any]
        var shown = ChatMessage(role: .user, text: text)
        if pics.isEmpty && others.isEmpty {
            body = ["input": text]
        } else {
            var content: [[String: Any]] = [["type": "input_text", "text": text]]
            for a in pics {
                if let f = a.imageFile, let data = try? Data(contentsOf: ChatAttachment.url(f)) {
                    content.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + data.base64EncodedString()])
                    shown.images.append(f)
                }
            }
            for a in others {
                let data = a.stored.flatMap { try? Data(contentsOf: ChatAttachment.url($0)) } ?? Data(a.doc.pages.joined(separator: "\n\n").utf8)
                content.append(["type": "input_file", "filename": a.name, "file_data": "data:application/octet-stream;base64," + data.base64EncodedString()])
                shown.files.append(ChatAttachment.entry(a.name, a.stored))
            }
            body = ["input": [["role": "user", "content": content]]]
        }
        attachments = []
        if let s = r.session { body["session_id"] = s }
        if r.temporary { body["temporary"] = true }
        messages.append(shown)
        start(body, text: text)
    }

    private func start(_ body: [String: Any], text: String) {
        guard let c = client else {
            messages.append(ChatMessage(role: .note, text: "Not sent: this iPhone has no key for \(serverName ?? "the server") any more. Add it again in Servers."))
            return
        }
        phase = .generating
        typingLabel = "Sending"
        followTask = Task {
            let run: String
            do { run = try await c.post("/v1/runs", body).str("run_id") ?? "" } catch let e as Client.APIError {
                guard !Task.isCancelled else { return }
                phase = .ready
                typingLabel = Self.readingLabel
                if e.unreachable {
                    // goes when it's back
                    remote?.held = .init(body: Self.hashable(body), text: text)
                    messages.append(ChatMessage(role: .note, text: "Waiting for the connection: it's sent when \(serverName ?? "the server") is back."))
                    waitForServer()
                } else {
                    messages.append(ChatMessage(role: .note, text: "Not sent: " + e.message))
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                phase = .ready
                messages.append(ChatMessage(role: .note, text: "Not sent: " + error.localizedDescription))
                return
            }
            await followRun(run, text: text)
        }
    }

    private static func hashable(_ body: [String: Any]) -> [String: AnyHashable] {
        body.compactMapValues { v in
            if let h = v as? AnyHashable { return h }
            if let d = try? JSONSerialization.data(withJSONObject: v), let s = String(data: d, encoding: .utf8) { return AnyHashable("\u{1}json:" + s) }
            return nil
        }
    }

    private static func unhashable(_ body: [String: AnyHashable]) -> [String: Any] {
        body.mapValues { v in
            if let s = v as? String, s.hasPrefix("\u{1}json:"), let d = s.dropFirst(6).data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) { return o }
            return v
        }
    }

    /// The server came back: the waiting message goes.
    private func waitForServer() {
        Task {
            while let r = remote, r.held != nil {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let r = remote, let held = r.held, let c = client, phase == .ready else { continue }
                if (try? await c.get("/v1/capabilities")) != nil {
                    remote?.held = nil
                    if let i = messages.lastIndex(where: { $0.role == .note && $0.text.hasPrefix("Waiting for the connection") }) { messages.remove(at: i) }
                    start(Self.unhashable(held.body), text: held.text)
                    return
                }
            }
        }
    }

    /// A message into the running reply: the model reads it at its next step.
    private func steer(_ run: String, _ text: String) async {
        guard let c = client else { return }
        do {
            _ = try await c.post("/v1/runs/" + run + "/steer", ["text": text])
        } catch {
            // the reply ended first, or steering isn't offered: it goes as the next message
            steering.removeAll { $0 == text }
            queued.append(text)
            if phase != .generating { sendNextQueued() }
        }
    }

    // MARK: Following a run

    func follow(_ run: String) {
        followTask?.cancel()
        followTask = Task { await followRun(run, text: "") }
    }

    /// followRun: the reply, its tool calls, questions, sub-agents and documents; then the tokens and cost.
    private func followRun(_ run: String, text: String) async {
        guard let c = client, let server = remote?.server else { return }
        phase = .generating
        remote?.run = run
        typingLabel = typingLabel == "Sending" ? "Waiting" : "Thinking"
        var reply: Int?
        var tools: [String: Int] = [:]
        var gone = false
        do {
            try await c.events("/v1/runs/" + run + "/events", onReconnecting: { [weak self] in
                self?.typingLabel = "Reconnecting"
            }) { [weak self] ev in
                guard let self, self.remote?.run == run else { return }
                let name = ev.str("event") ?? ""
                switch name {
                case "run.started":
                    if let s = ev.str("session_id"), self.remote?.session != s {
                        self.remote?.session = s
                        if self.remote?.title.isEmpty ?? true { self.remote?.title = String(Self.splitFiles(text).text.prefix(60)) }
                        Task { await ServerLists.shared.load(server) }
                    }
                case "delta":
                    if reply == nil || reply! >= self.messages.count || self.messages[reply!].role != .assistant {
                        self.messages.append(ChatMessage(role: .assistant, text: ""))
                        reply = self.messages.count - 1
                    }
                    let piece = ev.str("text") ?? ""
                    self.messages[reply!].text += piece
                    self.onAssistantPiece?(piece)
                    self.typingLabel = Self.readingLabel
                case "text_end":
                    reply = nil
                case "status":
                    self.typingLabel = ev.str("text") ?? self.typingLabel
                case "tool.started":
                    reply = nil
                    self.messages.append(Self.toolStep(name: ev.str("name") ?? "tool", arguments: ev["arguments"], running: true))
                    tools[ev.str("id") ?? UUID().uuidString] = self.messages.count - 1
                    self.typingLabel = "Working"
                case "tool.completed":
                    if let i = tools[ev.str("id") ?? ""], i < self.messages.count {
                        Self.finish(&self.messages[i], output: ev.str("output") ?? "", error: ev.bool("is_error"))
                    }
                    self.typingLabel = "Thinking"
                    if ev.str("name") == "chats" { Task { await ServerLists.shared.load(server) } }
                    ServerEvents.shared.post(server: server, ev)
                case "steered":
                    reply = nil
                    let said = ev.str("text") ?? ""
                    if let i = self.steering.firstIndex(of: said) { self.steering.remove(at: i) }
                    self.messages.append(ChatMessage(role: .user, text: said))
                case "notice":
                    reply = nil
                    self.messages.append(ChatMessage(role: .note, text: "⎿ " + (ev.str("text") ?? "")))
                case "output":
                    self.messages.append(ChatMessage(role: .note, text: ev.str("text") ?? ""))
                case "question", "question.closed":
                    reply = nil
                    ServerEvents.shared.post(server: server, ev)
                    Task { await Inbox.shared.load() }
                case "run.completed", "run.failed", "run.cancelled":
                    let u = ev.obj("usage") ?? [:]
                    var parts: [String] = []
                    if name == "run.cancelled" { parts.append("stopped") }
                    if let i = u.num("input_tokens"), i > 0 {
                        parts.append(Self.tokens(i) + " in · " + Self.tokens(u.num("output_tokens") ?? 0) + " out")
                    }
                    if let cost = u.num("cost"), cost > 0 { parts.append(String(format: "$%.4f", cost)) }
                    self.status = parts.joined(separator: " · ")
                    if let err = ev.str("error") { self.messages.append(ChatMessage(role: .note, text: "⏺ " + err)) }
                default:
                    ServerEvents.shared.post(server: server, ev)
                }
            }
        } catch let e as Client.APIError {
            if e.gone { gone = true } else if !e.unauthorized, remote?.run == run {
                messages.append(ChatMessage(role: .note, text: "⏺ " + e.message))
            }
        } catch {}
        guard remote?.run == run else { return }
        remote?.run = nil
        for i in messages.indices where messages[i].running { messages[i].running = false; messages[i].summary = "Stopped" }
        phase = .ready
        typingLabel = Self.readingLabel
        onAssistantDone?()
        if let s = remote?.session { ServerLists.shared.seen(server, s) }
        Task { await ServerLists.shared.load(server) }
        Task { await loadContext() }
        if UIApplication.shared.applicationState != .active { AnswerBackground.shared.notifyReady(title: remote?.title ?? "") }
        if gone {
            messages.append(ChatMessage(role: .note, text: "That reply was interrupted: the server restarted. The chat is shown as it was saved."))
            await reloadRemote()
        }
        // (what came in too late for the reply, and what was queued, goes next: see `phase`)
    }

    static func tokens(_ n: Double) -> String { n >= 1000 ? String(format: "%.1fk", n / 1000) : String(Int(n)) }

    func remoteStop() -> Bool {
        guard let run = remote?.run, let c = client else { return false }
        typingLabel = "Stopping"
        Task { _ = try? await c.post("/v1/runs/" + run + "/stop") }
        return true
    }

    // MARK: The chat's context, and the message actions

    func loadContext() async {
        guard let sid = remote?.session, let c = client, let j = try? await c.get("/v1/sessions/" + Self.path(sid) + "/context") else { return }
        var info = RemoteChat.ContextInfo()
        info.used = Int(j.num("used_tokens") ?? 0)
        info.length = Int(j.num("context_length") ?? 0)
        info.percent = j.num("percent") ?? 0
        info.cost = j.num("cost") ?? 0
        info.autoCompact = j.bool("auto_compact")
        remote?.context = info
    }

    /// The user message's number among the chat's user messages (the API counts from 0).
    private func userNumber(_ index: Int) -> Int { messages[..<index].filter { $0.role == .user }.count }

    /// Edit, resend, regenerate: the server forgets from that message on, then it's sent again.
    func remoteResend(_ id: UUID, text: String? = nil, keepReply: Bool = false) {
        guard phase == .ready, let sid = remote?.session, let c = client, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let n = userNumber(i)
        let send = (text ?? messages[i].text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !send.isEmpty else { return }
        Task {
            do {
                _ = try await c.post("/v1/sessions/" + Self.path(sid) + "/remove", ["message": n, "following": true, "keep_reply": keepReply])
                messages.removeSubrange(i..<messages.count)
                remoteSend(send)
            } catch { messages.append(ChatMessage(role: .note, text: "Can't do that: " + error.localizedDescription)) }
        }
    }

    func remoteDelete(_ id: UUID) {
        guard phase == .ready, let sid = remote?.session, let c = client, var i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].role != .user { guard let q = question(before: i) else { return }; i = q }
        let n = userNumber(i)
        Task {
            do {
                _ = try await c.post("/v1/sessions/" + Self.path(sid) + "/remove", ["message": n])
                await reloadRemote()
            } catch { messages.append(ChatMessage(role: .note, text: "Can't delete it: " + error.localizedDescription)) }
        }
    }

    func remoteEditReply(_ id: UUID, text: String) {
        guard phase == .ready, let sid = remote?.session, let c = client, let i = messages.firstIndex(where: { $0.id == id }),
              let q = question(before: i) else { return }
        let n = userNumber(q)
        let part = messages[q..<i].filter { $0.role == .assistant }.count
        Task {
            do {
                _ = try await c.post("/v1/sessions/" + Self.path(sid) + "/edit-reply", ["message": n, "part": part, "text": text])
                messages[i].text = text
            } catch { messages.append(ChatMessage(role: .note, text: "Can't change it: " + error.localizedDescription)) }
        }
    }

    func remoteFork(_ id: UUID) {
        guard phase == .ready, let r = remote, let sid = r.session, let c = client, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let n = max(0, userNumber(i) - (messages[i].role == .user ? 0 : 1))
        Task {
            guard let j = try? await c.post("/v1/sessions/" + Self.path(sid) + "/fork", ["through": n]), let new = j.str("id") ?? j.str("session_id") else { return }
            await ServerLists.shared.load(r.server)
            openRemote(server: r.server, session: new)
        }
    }

    func remoteRename(_ title: String) {
        guard let r = remote, let sid = r.session, let c = client else { return }
        remote?.title = title
        Task {
            _ = try? await c.post("/v1/sessions/" + Self.path(sid) + "/rename", ["title": title])
            await ServerLists.shared.load(r.server)
        }
    }

    /// A new chat on the same server.
    func remoteNew() {
        guard let r = remote else { return }
        // a reply being written goes on on the server: it's there when its chat is opened again
        followTask?.cancel()
        followTask = nil
        remote = RemoteChat(server: r.server)
        remote?.model = r.model
        messages = []
        status = ""
        phase = .ready
        typingLabel = Self.readingLabel
    }

    /// Hand off: a new chat that starts from a summary of this one (`/handoff`).
    func remoteHandOff(focus: String = "") {
        guard phase == .ready, remote?.session != nil else { return }
        remoteCommand("/handoff" + (focus.isEmpty ? "" : " " + focus))
    }

    /// A slash command on the server; one that starts a turn streams it as a reply.
    func remoteCommand(_ text: String) {
        guard var body = Optional(["input": text, "command": true] as [String: Any]), remote != nil else { return }
        if let s = remote?.session { body["session_id"] = s }
        messages.append(ChatMessage(role: .user, text: text))
        start(body, text: text)
    }
}
