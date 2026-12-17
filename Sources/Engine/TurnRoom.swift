import Foundation

/// Making room in a chat too long for the context, a step at a time, never losing what the user asked: first the
/// chat before the question goes (oldest first), then long tool results of this answer are cut short (oldest
/// first), then this answer's oldest tool steps go. The system message and the latest turn always stay.
enum TurnRoom {
    /// A user turn that isn't the user's own words: a tool's result, or the app nudging the model.
    static func isAside(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("<tool_response>") || asides.contains(t)
    }
    /// What the app says to the model in the user's place (not a question of the user's).
    static let asides: Set<String> = [AgentTools.readFirst, AgentTools.answerNow, ChatSession.continuePrompt, ChatSession.goOnPrompt]

    /// One step of room made; false when nothing more can go.
    static func makeRoom(_ turns: inout [(String, String)]) -> Bool {
        let last = turns.count - 1
        guard last >= 2 else { return false }
        // the question: the latest turn of the user's own (the latest turn itself, if nothing else is)
        let q = (1...last).reversed().first { turns[$0].0 == "user" && !isAside(turns[$0].1) } ?? last
        // the chat before it, a question and its answer at a time
        if q >= 3, turns[1].0 == "user" {
            turns.removeSubrange(1...2)
            return true
        }
        if q >= 2 {                                   // a lone turn before the question
            turns.remove(at: 1)
            return true
        }
        // a long tool result of this answer, cut short
        if q + 1 < last, let i = ((q + 1)..<last).first(where: { turns[$0].0 == "user" && isAside(turns[$0].1) && turns[$0].1.count > 900 }) {
            turns[i].1 = String(turns[i].1.prefix(600)) + "\n…(cut to make room)\n</tool_response>"
            return true
        }
        // this answer's oldest step: the call and what it gave
        if q + 2 < last {
            turns.removeSubrange((q + 1)...(q + 2))
            return true
        }
        return false
    }
}
