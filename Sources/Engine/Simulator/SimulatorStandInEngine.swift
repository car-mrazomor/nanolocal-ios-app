#if targetEnvironment(simulator)
import Foundation

/// Simulator builds only, and only when launched with TF_SIM_STANDIN=1: a stand-in for the engine so the chat
/// screen can be tried without a model (the real engine does not run in the Simulator). It reports itself as a
/// loaded model and answers every message with a fixed line. Its token counts are rough estimates (characters / 4)
/// and its speeds are 0: nothing here is a measurement.
final class SimulatorStandInEngine: TensorFoldEngine, @unchecked Sendable {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["TF_SIM_STANDIN"] == "1" }
    static var modelDirectory: URL { FileManager.default.temporaryDirectory }

    let family: ModelFamily = .qwen4
    private(set) var isLoaded = false
    private var used = 0
    private let contextLimit = 32768

    func load(config: EngineConfig) throws -> TurnStats {
        isLoaded = true
        used = 0
        return TurnStats(rc: 0)
    }

    func prime() -> TurnStats {
        guard used == 0 else { return TurnStats(rc: 0, contextTokens: used) }
        used = 40
        return TurnStats(rc: 0, promptTokens: 40, contextTokens: used)
    }

    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        let promptTokens = max(1, prompt.count / 4)
        guard used + promptTokens + maxTokens + 1 <= contextLimit else {
            return TurnStats(rc: -1, errorName: "ContextFull")
        }
        // Tools (the agent): a question with "research" in it searches, then reads the first result, then answers.
        var toolReply: String?
        // reading in parts: notes for a part, merged notes, and the answer from them
        if let r = prompt.range(of: #"This is part (\d+) of (\d+)"#, options: .regularExpression) {
            toolReply = "- notes from \(prompt[r].dropFirst(8)): a fact, a name, a number"
        } else if prompt.contains("Put them together into one shorter list") {
            toolReply = "- merged notes"
        } else if prompt.contains("so it was read in") {
            toolReply = "**Read all of it.** (simulator stand-in: on an iPhone the model answers from the notes of every part here.)"
        }
        if prompt.contains("<tool_response>") && prompt.contains("updated:") {
            toolReply = "Done: **eggs** are on your *Shopping* list now."
        } else if prompt.contains("<tool_response>") {
            if prompt.contains("Results for"), let r = prompt.range(of: #"https?://[^\s]+"#, options: .regularExpression) {
                toolReply = "<think>\nThe first result looks useful; let me read it.\n</think>\n\n<tool_call>\n{\"name\": \"read_page\", \"arguments\": {\"url\": \"\(prompt[r])\"}}\n</tool_call>"
            } else {
                toolReply = "## What I found\n\nThe page says what it says (**simulator stand-in**: on an iPhone the model writes the report here).\n\n- one finding\n- another finding\n"
            }
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("shopping list") {
            toolReply = "<tool_call>\n{\"name\": \"notes\", \"arguments\": {\"action\": \"append\", \"note\": \"Shopping\", \"content\": \"- [ ] eggs\"}}\n</tool_call>"
        } else if let last = prompt.components(separatedBy: "---").last, last.lowercased().contains("research") {
            let q = last.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
            toolReply = "<tool_call>\n{\"name\": \"web_search\", \"arguments\": {\"query\": \"\(q)\"}}\n</tool_call>"
        }
        // A reply streamed a few characters at a time, with some Markdown, so the chat screen can be tried as it
        // would look (the words are not the model's).
        let reply = toolReply ?? "**Simulator stand-in.** The model doesn't run in the Simulator; on an iPhone its answer streams in here.\n\n"
            + "Things to check on screen:\n\n- the reply *streams* in\n- `code` and lists in the theme\n\n"
            + "```swift\nfunc isPalindrome(_ s: String) -> Bool {\n    let c = s.lowercased().filter(\\.isLetter)\n    return c == String(c.reversed())\n}\n```"
        var i = reply.startIndex
        while i < reply.endIndex {
            let j = reply.index(i, offsetBy: 6, limitedBy: reply.endIndex) ?? reply.endIndex
            if onToken(String(reply[i..<j])) { break }      // true: stopped
            i = j
            Thread.sleep(forTimeInterval: 0.03)
        }
        let generated = reply.count / 4
        used += promptTokens + generated
        return TurnStats(rc: 0, promptTokens: promptTokens, generatedTokens: generated, contextTokens: used)
    }

    func reset() throws { used = 0 }
    func close() { isLoaded = false }
    func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        GreedyCheckResult(lines: ["no engine in the Simulator"], matched: false)
    }
}
#endif
