import Foundation

/// Settings for GGUF models (llama.cpp), shared by the engine, the chat and the settings window.
public enum GGUFSettings {
    static let contextKey = "nc.gguf.context"
    static let thinkingKey = "nc.gguf.thinking"
    public static let contextChoices = [4096, 8192, 16384, 32768]

    /// Tokens the chat holds: its turns, a document or web pages, and the reply. More takes more memory.
    public static var contextTokens: Int {
        let saved = UserDefaults.standard.integer(forKey: contextKey)
        return contextChoices.contains(saved) ? saved : 8192
    }

    static let thinkKey = "nc.gguf.think"
    /// How hard a model that can think first (Qwen3, Qwen3.5…) does, as nanocode's /think: off answers at once.
    public static let thinkLevels = ["off", "low", "medium", "high"]
    public static let thinkHelp = ["off": "answer right away", "low": "a little thinking", "medium": "more thinking",
                                   "high": "think hard (slower)"]

    public static var think: String {
        if let s = UserDefaults.standard.string(forKey: thinkKey), thinkLevels.contains(s) { return s }
        // the earlier on/off setting
        return (UserDefaults.standard.object(forKey: thinkingKey) as? Bool ?? false) ? "medium" : "off"
    }

    public static var thinking: Bool { think != "off" }

    /// Thinking tokens before the model is made to answer: low and medium are capped, high is not.
    public static var thinkBudget: Int? { think == "low" ? 512 : think == "medium" ? 1536 : nil }

    /// Longest reply: thinking needs room before the answer starts.
    public static func replyTokens(context: Int, thinking: Bool) -> Int {
        min(context / 2, !thinking ? 2048 : think == "high" ? 6144 : 4096)
    }

    static func systemPrompt() -> String {
        let day = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        return "You are a helpful assistant, running offline on the user's iPhone. Today is \(day) "
            + "(time zone \(AgentTools.zone)). Answer clearly; use Markdown for lists and code."
            + "\n\n" + AgentTools.preamble(web: AgentTools.enabled, compact: AgentContext.compact(contextTokens))
    }
}

#if canImport(llama)
import llama

/// A GGUF model from Hugging Face run by llama.cpp (Metal on the iPhone's GPU). The chat's turns are kept here and
/// laid out with the model's own chat template; only what's new since the last turn is processed each time.
public final class LlamaEngine: ChatEngine, @unchecked Sendable {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var template = "chatml"
    private var hasThink = false
    private var nCtx = 4096
    /// The turns so far, system message first (role, content).
    private var turns: [(String, String)] = []
    /// The exact text the context holds, in the template's own layout.
    private var held: [UInt8] = []
    private var nPast = 0
    /// Set on the engine's queue before `generate`.
    public var thinking = false
    /// While thinking: this many tokens of it, then the thinking is closed and the model answers (nil: no limit).
    public var thinkBudget: Int?

    public var isLoaded: Bool { ctx != nil }
    public var keepsHistory: Bool { true }

    private static let backend: Void = { llama_backend_init() }()

    public init() {}

    public func load(config: EngineConfig) throws -> TurnStats {
        _ = Self.backend
        let started = Date()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 999
        guard let m = llama_model_load_from_file(config.modelDir.path, mp) else {
            throw EngineError.loadFailed("llama.cpp could not read \(config.modelDir.lastPathComponent)")
        }
        var cp = llama_context_default_params()
        let train = Int(llama_model_n_ctx_train(m))
        nCtx = train > 0 ? min(config.contextTokens, train) : config.contextTokens
        cp.n_ctx = UInt32(nCtx)
        cp.n_batch = 512
        cp.n_ubatch = 512
        let threads = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m)
            throw EngineError.loadFailed("not enough memory for a \(nCtx)-token context: try a smaller one in Settings")
        }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        if let t = llama_model_chat_template(m, nil) {
            template = String(cString: t)
        }
        hasThink = template.contains("<think>")
        turns = [("system", GGUFSettings.systemPrompt())]
        held = []
        nPast = 0
        var stats = TurnStats(rc: 0)
        stats.loadSeconds = Date().timeIntervalSince(started)
        stats.peakFootprintBytes = EngineMemory.footprint().peak
        stats.contextTokens = 0
        return stats
    }

    public func close() {
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        ctx = nil
        model = nil
        vocab = nil
    }

    public func reset() throws {
        guard let ctx else { throw EngineError.notLoaded }
        llama_memory_clear(llama_get_memory(ctx), true)
        turns = [("system", GGUFSettings.systemPrompt())]
        held = []
        nPast = 0
    }

    public func restore(_ history: [EngineTurn]) -> Bool {
        turns = [("system", GGUFSettings.systemPrompt())] + history.map { ($0.user ? "user" : "assistant", $0.text) }
        if let ctx { llama_memory_clear(llama_get_memory(ctx), true) }
        held = []
        nPast = 0
        return true
    }

    public func prime() -> TurnStats {
        guard ctx != nil, held.isEmpty, turns.count == 1 else { return TurnStats(rc: 0, contextTokens: nPast) }
        let started = Date()
        let text = format(turns, addAssistant: false)
        let tokens = tokenize(text, bos: true)
        guard decode(tokens) else { return TurnStats(rc: -1, errorName: "DecodeFailed") }
        held = text
        var stats = TurnStats(rc: 0, promptTokens: tokens.count, contextTokens: nPast)
        stats.prefillSeconds = Date().timeIntervalSince(started)
        return stats
    }

    public func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        guard let ctx, let vocab else { return TurnStats(rc: -1, errorName: "NotLoaded") }
        // the system message as it is now: tools turned on or off (email connected, web tools) since the chat began
        let system = GGUFSettings.systemPrompt()
        if turns.first?.0 == "system", turns[0].1 != system { turns[0].1 = system }
        let before = turns
        turns.append(("user", prompt))
        let forced: [UInt8] = hasThink && !thinking ? Array("<think>\n\n</think>\n\n".utf8) : []

        // What's new since the context was last filled; the whole chat again when its layout changed. A chat too
        // long for the context makes room (TurnRoom): never the system message, the user's question or this turn.
        var full: [UInt8] = []
        var tokens: [llama_token] = []
        // room kept for the reply (a quarter of the context, at least 256): only 64, a long answer after the tools
        // read pages ends mid-sentence when the context fills
        var reserve = min(maxTokens, max(256, nCtx / 4))
        while true {
            full = format(turns, addAssistant: true) + forced
            if !held.isEmpty, full.starts(with: held) {
                tokens = tokenize(Array(full[held.count...]), bos: false)
            } else {
                tokens = tokenize(full, bos: true)
                if nPast > 0 {
                    llama_memory_clear(llama_get_memory(ctx), true)
                    nPast = 0
                    held = []
                }
            }
            if nPast + tokens.count + reserve <= nCtx { break }
            // Too long: first the earlier replies lose their thinking (what Qwen's own template does with past
            // turns), then the oldest turns go.
            if let i = turns.indices.first(where: { turns[$0].0 == "assistant" && turns[$0].1.contains("</think>") }) {
                for j in i..<turns.count where turns[j].0 == "assistant" { turns[j].1 = Self.withoutThinking(turns[j].1) }
                llama_memory_clear(llama_get_memory(ctx), true)
                nPast = 0
                held = []
                continue
            }
            if TurnRoom.makeRoom(&turns) {
                llama_memory_clear(llama_get_memory(ctx), true)
                nPast = 0
                held = []
                continue
            }
            // nothing more can go: the reply makes do with less room (it goes on in another turn if it fills it)
            if reserve > 64 { reserve = 64; continue }
            // Too long even on its own: the chat stays as it was (read again in full next time).
            turns = before
            if !held.isEmpty, !full.starts(with: held) || nPast == 0 {
                llama_memory_clear(llama_get_memory(ctx), true)
                nPast = 0
                held = []
            }
            return TurnStats(rc: -1, promptTokens: tokens.count, contextTokens: nPast, errorName: "ContextFull")
        }

        let started = Date()
        guard decode(tokens) else {
            turns.removeLast()
            llama_memory_clear(llama_get_memory(ctx), true)
            nPast = 0
            held = []
            return TurnStats(rc: -1, errorName: "DecodeFailed")
        }
        let prefill = Date().timeIntervalSince(started)

        let sampler = makeSampler(temperature: temperature)
        defer { llama_sampler_free(sampler) }
        var reply: [UInt8] = []
        var pending: [UInt8] = []
        var generated = 0
        let limit = max(1, min(maxTokens, nCtx - nPast - 1))
        let decodeStart = Date()
        var stopped = false
        // the thinking budget: counted from <think> (the template may already have opened it) to </think>
        let tail = String(decoding: full.suffix(24), as: UTF8.self)
        var inThink = thinking && hasThink && tail.contains("<think>") && !tail.contains("</think>")
        var thinkTokens = 0
        while generated < limit {
            var tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            let bytes = piece(tok)
            reply += bytes
            pending += bytes
            generated += 1
            if let text = String(bytes: pending, encoding: .utf8) {
                pending = []
                if onToken(text) { stopped = true }
            } else {
                // whole characters go on; only the start of one still to come waits (never a "�")
                let cut = StreamCallbackBox.cutTail(pending)
                if cut < pending.count {
                    let text = String(decoding: pending.dropLast(cut), as: UTF8.self)
                    pending = Array(pending.suffix(cut))
                    if onToken(text) { stopped = true }
                }
            }
            // The token goes into the context even when the reply stops here (a tool call's last piece), so the
            // context holds exactly the text it was given.
            let ok = withUnsafeMutablePointer(to: &tok) { llama_decode(ctx, llama_batch_get_one($0, 1)) == 0 }
            if !ok { break }
            nPast += 1
            if stopped { break }
            if thinking, hasThink {
                if bytes.contains(UInt8(ascii: ">")) {
                    let recent = String(decoding: reply.suffix(16), as: UTF8.self)
                    if recent.contains("</think>") { inThink = false } else if recent.contains("<think>") { inThink = true }
                }
                if inThink {
                    thinkTokens += 1
                    // over budget: the thinking is closed here, and the model goes on with its answer
                    if let budget = thinkBudget, thinkTokens >= budget {
                        let close = Array("\n</think>\n\n".utf8)
                        if !pending.isEmpty { _ = onToken(String(decoding: pending, as: UTF8.self)); pending = [] }
                        guard decode(tokenize(close, bos: false)) else { break }
                        reply += close
                        if onToken(String(decoding: close, as: UTF8.self)) { stopped = true; break }
                        inThink = false
                    }
                }
            }
        }
        if !pending.isEmpty { _ = onToken(String(decoding: pending, as: UTF8.self)) }
        let decodeSeconds = Date().timeIntervalSince(decodeStart)

        // The context now holds the question and the reply up to its last processed piece.
        turns.append(("assistant", String(decoding: forced + reply, as: UTF8.self)))
        held = full + reply
        var stats = TurnStats(rc: 0)
        stats.promptTokens = tokens.count
        stats.generatedTokens = generated
        stats.cutByContext = !stopped && generated >= limit && limit < maxTokens
        stats.prefillSeconds = prefill
        stats.decodeSeconds = decodeSeconds
        stats.prefillTokPerSec = prefill > 0 ? Double(tokens.count) / prefill : 0
        stats.decodeTokPerSec = decodeSeconds > 0 ? Double(generated) / decodeSeconds : 0
        stats.contextTokens = nPast
        let fp = EngineMemory.footprint()
        stats.peakFootprintBytes = fp.peak
        stats.currentFootprintBytes = fp.now
        return stats
    }

    /// A reply without its <think>…</think> part.
    static func withoutThinking(_ text: String) -> String { ReplyText.withoutThinking(text) }

    // MARK: llama.cpp

    private func makeSampler(temperature: Float) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        if temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            // Qwen's suggested settings: top-k 20, top-p 0.8 (0.95 when thinking), a little presence penalty. The
            // penalties go first (llama.cpp's own order): after top-p a sure next token is the only one left, and
            // nothing could stop a loop. DRY stops the model copying a run of what it already wrote (a small model's
            // "## 12. …, ## 13. …" over and over) without punishing words and code that rightly come again.
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 256, 1.0, 0, 0.5))
            let names: [String] = ["\n", ":", "\"", "*"]
            var breakers: [UnsafePointer<CChar>?] = names.map { UnsafePointer(strdup($0)) }
            llama_sampler_chain_add(chain, llama_sampler_init_dry(vocab, 0.8, 1.75, 3, Int32(nCtx), &breakers, breakers.count))
            breakers.forEach { free(UnsafeMutablePointer(mutating: $0)) }
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(20))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(thinking ? 0.95 : 0.8, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max - 1)))
        }
        return chain
    }

    /// The chat laid out by the model's template (llama.cpp knows the common ones; ChatML when it doesn't).
    private func format(_ turns: [(String, String)], addAssistant: Bool) -> [UInt8] {
        let roles = turns.map { strdup($0.0)! }
        let contents = turns.map { strdup($0.1)! }
        defer { (roles + contents).forEach { free($0) } }
        var msgs = (0..<turns.count).map { llama_chat_message(role: roles[$0], content: contents[$0]) }
        func apply(_ tmpl: String) -> [UInt8]? {
            var buf = [CChar](repeating: 0, count: max(4096, turns.reduce(0) { $0 + $1.1.utf8.count } * 2 + 1024))
            var n = llama_chat_apply_template(tmpl, &msgs, msgs.count, addAssistant, &buf, Int32(buf.count))
            if n > buf.count {
                buf = [CChar](repeating: 0, count: Int(n) + 1)
                n = llama_chat_apply_template(tmpl, &msgs, msgs.count, addAssistant, &buf, Int32(buf.count))
            }
            guard n >= 0 else { return nil }
            return buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
        }
        return apply(template) ?? apply("chatml") ?? []
    }

    private func tokenize(_ bytes: [UInt8], bos: Bool) -> [llama_token] {
        guard let vocab, !bytes.isEmpty else { return [] }
        return bytes.withUnsafeBufferPointer { raw -> [llama_token] in
            let text = UnsafeRawPointer(raw.baseAddress!).assumingMemoryBound(to: CChar.self)
            var out = [llama_token](repeating: 0, count: bytes.count + 8)
            var n = llama_tokenize(vocab, text, Int32(bytes.count), &out, Int32(out.count), bos, true)
            if n < 0 {
                out = [llama_token](repeating: 0, count: Int(-n))
                n = llama_tokenize(vocab, text, Int32(bytes.count), &out, Int32(out.count), bos, true)
            }
            return Array(out.prefix(max(0, Int(n))))
        }
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, true)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, true)
        }
        return buf.prefix(max(0, Int(n))).map { UInt8(bitPattern: $0) }
    }

    /// Feeds tokens in batches the context accepts; false if llama.cpp refused one.
    private func decode(_ tokens: [llama_token]) -> Bool {
        guard let ctx else { return false }
        var tokens = tokens
        let step = Int(llama_n_batch(ctx))
        var i = 0
        while i < tokens.count {
            let n = min(step, tokens.count - i)
            let rc = tokens.withUnsafeMutableBufferPointer { buf in
                llama_decode(ctx, llama_batch_get_one(buf.baseAddress! + i, Int32(n)))
            }
            if rc != 0 { return false }
            nPast += n
            i += n
        }
        return true
    }
}
#endif
