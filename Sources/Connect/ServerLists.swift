import Foundation
import UserNotifications

/// Each connected server's chats for the sidebar (`/v1/sessions`), labelled by server: pinned ones first, the
/// ones answering, and the ones with an answer you haven't seen (a red dot, as the page keeps it).
@MainActor
final class ServerLists: ObservableObject {
    static let shared = ServerLists()

    struct Chat: Identifiable, Equatable {
        let id: String
        var title: String
        var updated: Date
        var model: String
        var pinned: Bool
        var running: Bool
    }

    @Published private(set) var chats: [UUID: [Chat]] = [:]
    @Published private(set) var problems: [UUID: String] = [:]
    /// When each chat was last seen here (server id + chat id → its `updated` then).
    @Published private var seenAt: [String: Double] = [:]
    private let seenKey = "nanolocal.servers.seen"

    private init() {
        seenAt = UserDefaults.standard.dictionary(forKey: seenKey) as? [String: Double] ?? [:]
    }

    func loadAll() async {
        for s in Connections.shared.servers { await load(s.id) }
    }

    func load(_ server: UUID) async {
        guard let c = Connections.shared.client(server) else { return }
        do {
            let j = try await c.get("/v1/sessions")
            let list = (j["sessions"] as? [JSON] ?? j["data"] as? [JSON] ?? []).compactMap { s -> Chat? in
                guard let id = s.str("id") else { return nil }
                let updated = s.num("updated").map { Date(timeIntervalSince1970: $0) }
                    ?? s.str("updated").flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date.distantPast
                return Chat(id: id, title: s.str("title") ?? "", updated: updated, model: s.str("model") ?? "",
                            pinned: s.bool("pinned"), running: s.bool("running"))
            }
            // the first time a chat is listed it counts as seen: only answers that came later are unread
            for chat in list where seenAt[key(server, chat.id)] == nil { seenAt[key(server, chat.id)] = chat.updated.timeIntervalSince1970 }
            chats[server] = list.sorted { ($0.pinned ? 1 : 0, $0.updated) > ($1.pinned ? 1 : 0, $1.updated) }
            problems[server] = nil
            persistSeen()
        } catch {
            problems[server] = error.localizedDescription
        }
    }

    private func key(_ server: UUID, _ id: String) -> String { server.uuidString + "/" + id }

    func unread(_ server: UUID, _ chat: Chat) -> Bool {
        guard !chat.running, let seen = seenAt[key(server, chat.id)] else { return false }
        return chat.updated.timeIntervalSince1970 > seen + 1
    }

    func seen(_ server: UUID, _ id: String) {
        let updated = chats[server]?.first { $0.id == id }?.updated.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        seenAt[key(server, id)] = max(updated, Date().timeIntervalSince1970)
        persistSeen()
    }

    private func persistSeen() { UserDefaults.standard.set(seenAt, forKey: seenKey) }

    func pin(_ server: UUID, _ id: String, _ on: Bool) async {
        guard let c = Connections.shared.client(server) else { return }
        _ = try? await c.post("/v1/sessions/" + ChatSession.path(id) + "/pin", ["pinned": on])
        await load(server)
    }

    func delete(_ server: UUID, _ id: String) async throws {
        guard let c = Connections.shared.client(server) else { return }
        try await c.call("DELETE", "/v1/sessions/" + ChatSession.path(id))
        await load(server)
    }
}

/// The model's questions waiting for an answer (`ask_user`), in every chat of every server (`/v1/inbox`), and the
/// phone's own (the local `ask_user` tool).
@MainActor
final class Inbox: ObservableObject {
    static let shared = Inbox()

    struct Question: Identifiable, Equatable {
        let id: String
        /// nil: a question of the phone's model.
        let server: UUID?
        let session: String
        let title: String
        let question: String
        let options: [String]
        let created: Date
    }

    @Published private(set) var questions: [Question] = []
    /// The phone's model waiting on you: answered with `answerLocal`.
    @Published var local: [Question] = []
    var all: [Question] { local + questions }

    func load() async {
        var out: [Question] = []
        for s in Connections.shared.servers {
            guard let c = Connections.shared.client(s.id), let j = try? await c.get("/v1/inbox") else { continue }
            for q in (j["questions"] as? [JSON] ?? j["inbox"] as? [JSON] ?? j["data"] as? [JSON] ?? []) {
                guard let id = q.str("id") else { continue }
                out.append(Question(id: id, server: s.id, session: q.str("session_id") ?? "", title: q.str("title") ?? "",
                                    question: q.str("question") ?? "", options: q["options"] as? [String] ?? [],
                                    created: Date(timeIntervalSince1970: q.num("created") ?? 0)))
            }
        }
        questions = out.sorted { $0.created > $1.created }
    }

    func answer(_ q: Question, _ text: String) async throws {
        if q.server == nil { LocalQuestions.shared.answer(q.id, text); local.removeAll { $0.id == q.id }; return }
        guard let s = q.server, let c = Connections.shared.client(s) else { return }
        _ = try await c.post("/v1/inbox/" + q.id + "/answer", ["answer": text])
        questions.removeAll { $0.id == q.id }
    }

    func decline(_ q: Question) async throws {
        if q.server == nil { LocalQuestions.shared.answer(q.id, nil); local.removeAll { $0.id == q.id }; return }
        guard let s = q.server, let c = Connections.shared.client(s) else { return }
        _ = try await c.post("/v1/inbox/" + q.id + "/decline")
        questions.removeAll { $0.id == q.id }
    }
}

/// The events a run brings besides the reply (documents, boards, apps, sub-agents, questions), for the windows
/// that show them.
@MainActor
final class ServerEvents: ObservableObject {
    static let shared = ServerEvents()
    @Published private(set) var last: (server: UUID, event: JSON)?
    /// Goes up with each event, for `onChange`.
    @Published private(set) var tick = 0

    func post(server: UUID, _ event: JSON) {
        last = (server, event)
        tick += 1
    }
}

extension AnswerBackground {
    /// A reply finished while the app was away: a notification says so.
    func notifyReady(title: String) {
        let c = UNMutableNotificationContent()
        c.title = "nanolocal"
        c.body = title.isEmpty ? "The reply is ready" : "The reply is ready: " + title
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
