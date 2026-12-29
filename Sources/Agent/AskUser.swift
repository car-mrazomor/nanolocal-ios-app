import Foundation

/// The phone's model asking you (`ask_user`): its reply waits until you answer or decline, in the chat's card or
/// the Inbox. nanocode's inbox, kept on this iPhone.
@MainActor
final class LocalQuestions {
    static let shared = LocalQuestions()
    private var waiting: [String: CheckedContinuation<String?, Never>] = [:]

    /// nil: declined (the model goes on with its best guess).
    func ask(_ question: String, options: [String], chat: String) async -> String? {
        let id = "local-" + UUID().uuidString.prefix(8).lowercased()
        return await withCheckedContinuation { cont in
            waiting[id] = cont
            Inbox.shared.local.append(.init(id: id, server: nil, session: "", title: chat, question: question,
                                            options: options, created: Date()))
        }
    }

    func answer(_ id: String, _ text: String?) {
        waiting.removeValue(forKey: id)?.resume(returning: text)
        Inbox.shared.local.removeAll { $0.id == id }
    }

    /// The reply ended (stopped) before an answer: the question goes.
    func dropAll() {
        for id in Array(waiting.keys) { answer(id, nil) }
    }
}
