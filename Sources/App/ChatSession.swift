import Darwin
import Foundation
import SwiftUI

struct ChatMessage: Identifiable {
    enum Role: String { case user, assistant, note, tool }
    let id = UUID()
    let role: Role
    var text: String
    /// The pages an answer was based on.
    var sources: [WebSource] = []
    /// A tool step: its icon, what came back (one line, and in full), and whether it's still running.
    var icon = ""
    var summary = ""
    var detail = ""
    var running = false
    /// A tool step: the tool and its arguments (JSON), when it started and took.
    var tool = ""
    var args = ""
    var started = Date()
    /// A question's pictures (files in Application Support/chat-files) and the other files sent with it.
    var images: [String] = []
    var files: [String] = []
    /// What the model was given for this question when it differs from what's shown (a document's text with it).
    var prompt: String? = nil
    /// When it was said: now for a new message, the saved time in a chat opened again (none in older chats).
    var time: Date? = Date()
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isStopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Small on-device event log, so a problem seen on the phone can be read back over the cable afterwards.
/// It holds what happened and when (turn started, stopped, microphone, voice), never the text of a chat.
/// File: Library/Caches/tf-events.log in the app's container; it starts over when it passes 300 KB.
enum EventLog {
    private static let queue = DispatchQueue(label: "tensorfold.eventlog")
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("tf-events.log")

    static func add(_ text: String) {
        let now = Date()
        queue.async {
            let ms = Int(now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) * 1000)
            let line = now.ISO8601Format() + String(format: " .%03d ", ms) + text + "\n"
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 300_000 {
                try? fm.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}

@MainActor
final class ChatSession: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, ready, generating, failed(String)
        var isFailure: Bool { if case .failed = self { return true } else { return false } }
    }

    nonisolated static let contextTokens = 4096
    nonisolated static let replyTokens = 512

    @Published var selectedModel: ModelFamily
    @Published var availableModels: [ModelFamily] = []
    @Published var cacheMB: Int
    /// Qwen4 fast mode (4-bit always-loaded weights, 2-bit experts; faster and less exact). See `FastMode`.
    @Published var fastMode = FastMode.isOn
    /// Files, pictures and long pastes waiting in the message box.
    @Published var attachments: [ChatAttachment] = []
    /// Tokens the engine's stream holds now (system message and the chat so far), as the last turn or priming
    /// reported them; 0 before the first report. Sets how much of an attached document fits.
    @Published private(set) var contextUsed = 0
    @Published var messages: [ChatMessage] = []
    @Published var phase: Phase = .idle {
        didSet {
            // the reply ended: what came in too late for it, then what was queued, goes as the next message
            // (or the model just loaded with messages waiting from another chat)
            if phase == .ready, oldValue == .generating || oldValue == .loading, !steering.isEmpty || !queued.isEmpty {
                queued.insert(contentsOf: steering, at: 0)
                steering = []
                DispatchQueue.main.async { self.sendNextQueued() }
            }
            // a Nobody chat ended while its answer was being written: gone once the answer has stopped
            if phase == .ready, let next = afterNobody {
                afterNobody = nil
                DispatchQueue.main.async { self.finishNobody(); next() }
            }
            // the context size changed while it answered: loaded again with it now
            if phase == .ready, reloadWhenReady {
                reloadWhenReady = false
                DispatchQueue.main.async { if self.phase == .ready { self.reload() } }
            }
            // the chat on screen was deleted while it answered: a new one once the answer has stopped
            if phase == .ready, forgotten {
                DispatchQueue.main.async {
                    self.forgotten = false
                    self.chatID = nil
                    self.newChat()
                }
            }
        }
    }
    /// The chat on screen was deleted mid-answer: nothing of it is saved again.
    private var forgotten = false
    /// The context size changed mid-answer: the model is loaded again after it.
    private var reloadWhenReady = false
    /// A Nobody chat (nanocode's temporary chat, Odysseus's "Nobody"): no memory or skills, never saved or listed.
    /// Leaving it (a new chat, another chat, its marker) ends it for good.
    @Published private(set) var nobody = false { didSet { AgentContext.nobody = nobody; toolsSent = false } }
    private var afterNobody: (() -> Void)?
    @Published var status = ""
    /// The last load's note for the stats line (fast mode's expert source; empty in exact mode).
    private var engineNote = ""
    @Published var sampling = false
    @Published var checkLines: [String] = []
    @Published var checkMatched = false
    @Published var checking = false

    /// A GGUF model from Hugging Face (llama.cpp) when one is picked; nil: the TensorFold model `selectedModel`.
    @Published private(set) var gguf: GGUFModel?
    @Published private(set) var ggufModels: [GGUFModel] = []
    /// The model's web tools (web_search, read_page): it decides when to use them. Off: nothing leaves the phone.
    @Published var webTools = AgentTools.enabled {
        didSet {
            guard webTools != oldValue else { return }
            UserDefaults.standard.set(webTools, forKey: AgentTools.enabledKey)
            toolsSent = false
            // The system message changes: the model takes the chat again with it.
            if gguf != nil, phase == .ready { pendingRestore = history(); applyPendingRestore() }
        }
    }
    /// Qwen4 (TensorFold) keeps its own system message: the tools go before the chat's first question instead.
    private var toolsSent = false
    /// Which tools the chat was last told about (web tools on, email connected): told again when that changes.
    private var toolsSentFor = ""
    /// Times this answer started over in short because the context was full (a few are allowed, not one).
    private var refits = 0
    /// The engine was used for something else mid-answer (classify): the next step starts over in short.
    private var carryNext = false
    /// Times this answer went on after the context cut it off.
    private var continued = 0
    /// The last answer was stopped with its tool call undone: the next question says so to the model, so it
    /// doesn't go back to it.
    private var droppedTask = false
    nonisolated static let maxRefits = 3
    /// The pages read during one answer, shown under it.
    private var agentSources: [WebSource] = []
    /// This answer is a research: it should read pages, not only search. Nudged once if it doesn't.
    private var researching = false
    private var nudged = false
    /// The tools are over for this answer (the limit, or the same call failing again): another call ends it.
    private var toolsOver = false
    private var lastFailedCall = ""
    /// This answer's calls that worked (name and arguments) and what they gave: the same call again isn't run.
    private var doneCalls: [String: AgentTools.Outcome] = [:]
    /// Why the tools are over, when it isn't the model calling too many: the note says so.
    private var overWhy: String?
    /// Files written in this answer, by path: written again, the model is told it's done.
    private var writtenPaths: [String: Int] = [:]
    private var pushedAnswer = false
    /// What the dots say before the first word of an answer.
    @Published var typingLabel = ChatSession.readingLabel
    nonisolated static let readingLabel = "Reading your message"
    /// The saved chat on screen (nil until its first message).
    @Published private(set) var chatID: UUID? {
        didSet {
            // (a new chat's scratch has moved to its id before it's set): what's left unsaved goes
            if chatID != oldValue { AgentFiles.dropUnsavedScratch() }
            AgentContext.scratchID = chatID?.uuidString.lowercased() ?? "unsaved"
        }
    }
    /// A chat on a nanocode server (Connect/ServerChat.swift); nil: on this iPhone, as before.
    @Published var remote: RemoteChat?
    /// The phone's model state while a server chat is on screen, and the server run being followed.
    var parkedPhase: Phase?
    var followTask: Task<Void, Never>?
    /// Messages sent while a reply is written: into it at its next step (steering), or after it (queued).
    @Published var steering: [String] = []
    @Published var queued: [String] = []
    /// A saved chat opened to read while a reply is being written in this one: shown instead of it, read-only.
    @Published private(set) var peek: SavedChat?
    @Published private(set) var peekMessages: [ChatMessage] = []
    private var chatCreated = Date()
    /// A saved chat's turns for the engine, handed over once it's loaded.
    private var pendingRestore: [EngineTurn]?
    /// For an engine that can't take earlier turns: a short transcript put before the next question.
    private var pendingTranscript: String?
    private var spokenChars = 0
    /// The answer stopped because the app left the screen (iOS doesn't let it use the GPU there): how it goes on
    /// when the app is back.
    private var pausedForBackground = false
    private var resume: (() -> Void)?
    /// A reply cut off by the full context: room is made, and it goes on.
    nonisolated static let goOnPrompt = "(Your reply was cut off: the context filled up.) Continue it exactly where it stopped, without repeating what you already wrote."
    nonisolated static let continuePrompt = "(The app was in the background, which paused you.) Continue your answer exactly where it stopped, without repeating what you already wrote."

    private let queue = DispatchQueue(label: "tensorfold.engine.serial", qos: .userInitiated)
    private nonisolated(unsafe) var engine: ChatEngine?
    private var stopFlag: StopFlag?
    private var turnStartedAt = Date.distantPast

    /// Streaming hooks (used by VoiceChat). Called on the main actor.
    var onAssistantPiece: ((String) -> Void)?
    /// Called when a turn starts generating (not for headless benchmark turns).
    var onTurnStart: (() -> Void)?
    /// Headless voice test (launch environment TF_VOICE_TEST): true while an answer is still being spoken.
    var voiceBusy: (() -> Bool)?
    nonisolated static let voiceTest = ProcessInfo.processInfo.environment["TF_VOICE_TEST"] != nil
    var onAssistantDone: (() -> Void)?

    init() {
        let env = ProcessInfo.processInfo.environment
        let detected = ModelDiscovery.availableFamilies()
        self.availableModels = detected

        let initial: ModelFamily
        if let requested = env["TF_AUTOCHAT_MODEL"]?.lowercased(), let family = ModelFamily(rawValue: requested) {
            initial = family
        } else if env["TF_QWEN4_AUTOCHAT"] != nil {
            initial = .qwen4
        } else if let saved = UserDefaults.standard.string(forKey: "tf.selectedModel"),
                  let family = ModelFamily(rawValue: saved),
                  detected.contains(family) {
            initial = family
        } else {
            initial = detected.first ?? .qwen4
        }

        self.selectedModel = initial
        self.cacheMB = EngineMemory.effectiveCacheMB(for: initial)
        let ggufs = GGUFLibrary.installed()
        self.ggufModels = ggufs
        // A choice saved by an older build may be a full path: only the part inside Documents counts.
        if var path = UserDefaults.standard.string(forKey: Self.ggufKey) {
            if let r = path.range(of: "/Documents/", options: .backwards) { path = String(path[r.upperBound...]) }
            UserDefaults.standard.set(path, forKey: Self.ggufKey)
        }
        if let path = UserDefaults.standard.string(forKey: Self.ggufKey), let g = ggufs.first(where: { $0.path == path }) {
            self.gguf = g
        } else if detected.isEmpty, autochatPrompt() == nil, let g = ggufs.first {
            self.gguf = g
        }
        let built = Bundle.main.executablePath.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
        EventLog.add("app start, built \(built?.ISO8601Format() ?? "?"), model \(initial.rawValue)")
    }

    private func autochatPrompt() -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["TF_AUTOCHAT", "TF_QWEN4_AUTOCHAT"] {
            if let q = env[key], !q.isEmpty { return q }
        }
        return nil
    }

    nonisolated static let ggufKey = "nc.gguf.selected"

    /// A model is on this iPhone and picked. Until one is downloaded, no model is named anywhere.
    var hasModel: Bool { remote != nil || gguf != nil || availableModels.contains(selectedModel) }
    var modelName: String {
        if let r = remote { return r.model.isEmpty ? r.label : r.model }
        return gguf?.displayName ?? (hasModel ? selectedModel.displayName : "No model")
    }
    var modelShort: String {
        if let r = remote { return r.label + (r.model.isEmpty ? "" : " · " + r.model) }
        return gguf?.displayName ?? (hasModel ? selectedModel.shortName : "")
    }
    var modelSubtitle: String { gguf?.subtitle ?? selectedModel.specSubtitle }
    /// Tokens the chat can hold, and the longest reply, for the model in use.
    var contextLimit: Int { gguf != nil ? GGUFSettings.contextTokens : Self.contextTokens }
    var replyLimit: Int {
        gguf != nil ? GGUFSettings.replyTokens(context: GGUFSettings.contextTokens, thinking: GGUFSettings.thinking) : Self.replyTokens
    }

    func switchModel(to family: ModelFamily) {
        if remote != nil, phase != .generating { leaveServer(); newChat() }
        guard family != selectedModel || gguf != nil, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(family.rawValue, forKey: "tf.selectedModel")
        UserDefaults.standard.removeObject(forKey: Self.ggufKey)
        selectedModel = family
        gguf = nil
        cacheMB = EngineMemory.effectiveCacheMB(for: family)
        modelChanged()
    }

    func switchModel(to model: GGUFModel) {
        if remote != nil, phase != .generating { leaveServer(); newChat() }
        guard model != gguf, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(model.path, forKey: Self.ggufKey)
        gguf = model
        modelChanged()
    }

    private func modelChanged() {
        contextUsed = 0
        checkLines = []
        checkMatched = false
        if messages.contains(where: { $0.role == .user }) {
            messages.append(ChatMessage(role: .note, text: "Now: \(modelName)"))
        }
        reload()
    }

    /// Looks for GGUF models again (a download finished, one was deleted or copied in).
    func refreshModels() {
        ggufModels = GGUFLibrary.installed()
        availableModels = ModelDiscovery.availableFamilies()
        // The first model downloaded: start with it.
        if gguf == nil, !hasModel, phase != .loading, phase != .generating, let first = ggufModels.first {
            switchModel(to: first)
            return
        }
        if let g = gguf, !ggufModels.contains(g) {
            if let same = ggufModels.first(where: { $0.path == g.path }) { gguf = same } else {
                gguf = nil
                UserDefaults.standard.removeObject(forKey: Self.ggufKey)
                engine.map { old in queue.async { old.close() } }
                engine = nil
                phase = .idle
                load()
            }
        }
    }

    /// A different context size for GGUF models: loaded again with it, the chat kept.
    func setGGUFContext(_ tokens: Int) {
        UserDefaults.standard.set(tokens, forKey: GGUFSettings.contextKey)
        objectWillChange.send()
        guard gguf != nil else { return }
        // mid-answer (or mid-load): loaded again with it once that's over, so the engine and the chat agree
        if phase == .generating || phase == .loading { reloadWhenReady = true }
        else if phase == .ready || phase.isFailure { reload() }
    }

    /// The brain button: how hard the model thinks (off, low, medium, high), from the next message on.
    func setThink(_ level: String) {
        guard GGUFSettings.thinkLevels.contains(level) else { return }
        UserDefaults.standard.set(level, forKey: GGUFSettings.thinkKey)
        objectWillChange.send()
    }

    /// Turns Qwen4 fast mode on or off and loads the model again with it. The cache size is the mode's own.
    func setFastMode(_ on: Bool) {
        guard on != fastMode, phase != .generating, phase != .loading else { return }
        UserDefaults.standard.set(on, forKey: FastMode.defaultsKey)
        fastMode = on
        cacheMB = EngineMemory.effectiveCacheMB(for: selectedModel)
        EventLog.add("fast mode \(on ? "on" : "off"), cache \(cacheMB) MB")
        if gguf == nil, phase == .ready || phase.isFailure {
            reload()
        }
    }

    func updateCacheMB(_ newMB: Int) {
        UserDefaults.standard.set(newMB, forKey: selectedModel.cacheDefaultsKey)
        cacheMB = EngineMemory.effectiveCacheMB(for: selectedModel, requestedMB: newMB)
        if gguf == nil, phase == .ready || phase.isFailure {
            reload()
        }
    }

    func reload() {
        guard phase != .generating, phase != .loading else { return }
        let old = engine
        engine = nil
        phase = .idle
        contextUsed = 0
        // The chat on screen goes on with the model loaded next.
        if pendingRestore == nil, messages.contains(where: { $0.role == .user }) { pendingRestore = history() }
        toolsSent = false
        queue.async {
            old?.close()
            DispatchQueue.main.async { self.load() }
        }
    }

    func load() {
        guard phase == .idle || phase.isFailure else { return }
        availableModels = ModelDiscovery.availableFamilies()
        ggufModels = GGUFLibrary.installed()
        // No Qwen4 here but a GGUF model is: that one, rather than a model that isn't on the phone.
        if gguf == nil, !availableModels.contains(selectedModel), let first = ggufModels.first {
            gguf = first
            UserDefaults.standard.set(first.path, forKey: Self.ggufKey)
        }
        if let g = gguf { loadGGUF(g); return }
        let family = selectedModel
        guard let dir = ModelDiscovery.directory(for: family) else {
            phase = .failed("No model on this iPhone yet.")
            status = ""
            return
        }

        let effectiveCache = EngineMemory.effectiveCacheMB(for: family, requestedMB: cacheMB)
        cacheMB = effectiveCache
        phase = .loading
        status = "loading \(family.shortName) · cache \(EngineMemory.formatMB(effectiveCache)) · limit \(EngineMemory.formatGiB(EngineMemory.availableBytes()))"
        print("TF before load [\(family.rawValue)]: \(status), footprint \(EngineMemory.formatGiB(EngineMemory.footprint().now)), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")

        let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens, cacheMB: effectiveCache)
        let newEngine = EngineFactory.make(family)
        engineNote = ""
        // Fast mode's first load writes the 2-bit expert file (about 8 GB, 18 s on an iPhone 16 Pro Max): a progress
        // line from the size of the file being written, until the load ends.
        nonisolated(unsafe) var progressTimer: Timer?
        if fastMode, family == .qwen4, ProcessInfo.processInfo.environment["TF_QWEN4_EXPERT_Q2"] == nil,
           FastMode.experts(in: dir) == .writeTwoBitFile {
            let total = Double(FastMode.q2FileBytes) / 1e9
            status = String(format: "Fast Mode, first use: preparing the 2-bit experts (%.1f GB, once)...", total)
            progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .loading, let f = FastMode.q2WriteProgress(in: dir) else { return }
                    self.status = String(format: "Fast Mode, first use: preparing the 2-bit experts %.1f of %.1f GB (%d%%), once",
                                         f * total, total, Int(f * 100))
                }
            }
        }

        queue.async {
            do {
                let stats = try newEngine.load(config: config)
                self.primeLater(newEngine)
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.engine = newEngine
                    self.contextUsed = 0
                    self.phase = .ready
                    self.engineNote = stats.note
                    self.status = String(
                        format: "loaded %@ in %.1f s · cache %@ · peak %@",
                        dir.lastPathComponent,
                        stats.loadSeconds,
                        EngineMemory.formatMB(effectiveCache),
                        EngineMemory.formatGiB(stats.peakFootprintBytes)
                    ) + (stats.note.isEmpty ? "" : " · " + stats.note)
                    print("TF " + self.status)
                    self.applyPendingRestore()
                    if let q = self.autochatPrompt() { self.send(q) }
                }
            } catch {
                let fp = EngineMemory.footprint()
                let msg = error.localizedDescription
                print("TF load failed [\(family.rawValue)]: \(msg), peak \(EngineMemory.formatGiB(fp.peak)), now \(EngineMemory.formatGiB(fp.now)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes())), cache \(effectiveCache) MB")
                DispatchQueue.main.async {
                    progressTimer?.invalidate()
                    self.phase = .failed(msg)
                }
            }
        }
    }

    /// Queues the system message's processing behind the load or reset that just ran: the app is ready at once, and a
    /// message sent meanwhile simply waits its turn on the same queue (no longer than it would have without this).
    static func makeGGUFEngine() -> ChatEngine? {
        #if canImport(llama)
        return LlamaEngine()
        #elseif targetEnvironment(simulator)
        return SimulatorStandInEngine.isRequested ? SimulatorStandInEngine() : nil
        #else
        return nil
        #endif
    }

    private func loadGGUF(_ g: GGUFModel) {
        guard FileManager.default.fileExists(atPath: g.url.path) else {
            phase = .failed("\(g.displayName) isn't on this iPhone any more. Pick another model, or download it again.")
            return
        }
        guard let newEngine = Self.makeGGUFEngine() else {
            phase = .failed("GGUF models run on the iPhone: this build (the Simulator) has no llama.cpp.")
            return
        }
        let tokens = GGUFSettings.contextTokens
        phase = .loading
        status = "loading \(g.displayName) · \(ByteCount.short(g.bytes)) · ctx \(tokens) · limit \(EngineMemory.formatGiB(EngineMemory.availableBytes()))"
        let config = EngineConfig(modelDir: g.url, contextTokens: tokens, cacheMB: 0)
        engineNote = ""
        queue.async {
            do {
                let stats = try newEngine.load(config: config)
                self.primeLater(newEngine)
                DispatchQueue.main.async {
                    // another model was picked meanwhile: this one goes, and that one loads
                    guard self.gguf == g else {
                        self.queue.async { newEngine.close() }
                        if self.phase == .loading { self.phase = .idle; self.load() }
                        return
                    }
                    self.engine = newEngine
                    self.contextUsed = 0
                    self.phase = .ready
                    self.status = String(format: "loaded %@ in %.1f s · ctx %d · peak %@", g.displayName, stats.loadSeconds,
                                         tokens, EngineMemory.formatGiB(stats.peakFootprintBytes))
                    EventLog.add("gguf loaded " + self.status)
                    self.applyPendingRestore()
                }
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    // MARK: Saved chats

    /// The chat's turns as the engine should see them (answers without their thinking).
    private func history() -> [EngineTurn] {
        messages.compactMap { m in
            switch m.role {
            case .user: return EngineTurn(user: true, text: m.prompt ?? m.text)
            case .assistant:
                let answer = Self.visibleText(m.text)
                return answer.isEmpty ? nil : EngineTurn(user: false, text: answer)
            case .note, .tool: return nil
            }
        }
    }

    private func applyPendingRestore() {
        guard let turns = pendingRestore, let eng = engine else { return }
        pendingRestore = nil
        pendingTranscript = nil
        toolsSent = false
        contextUsed = 0
        if !turns.isEmpty && !eng.keepsHistory {
            pendingTranscript = Self.transcript(turns, maxChars: Int(Double(contextLimit) * Self.capCharsPerToken * 0.3))
        }
        queue.async {
            try? eng.reset()
            if !(eng.keepsHistory && eng.restore(turns)) { self.primeLater(eng) }
        }
    }

    /// After a full context: the chat before this question in short, the question, what the tools returned for it so
    /// far (they are not run again), then `next` (the question itself, or the latest tool result).
    private func carryOver(before index: Int, then next: String, step: Int) -> String {
        let room = Double(contextLimit) * Self.capCharsPerToken
        let qi = messages[..<index].lastIndex { $0.role == .user } ?? 0
        let earlier = Self.transcript(Array(messages[..<qi]).compactMap { m -> EngineTurn? in
            switch m.role {
            case .user: return EngineTurn(user: true, text: m.text)
            case .assistant:
                let a = Self.visibleText(m.text)
                return a.isEmpty ? nil : EngineTurn(user: false, text: a)
            default: return nil
            }
        }, maxChars: Int(room * 0.15))
        var out = earlier.isEmpty ? "" : "Earlier in this chat (in short):\n" + earlier + "\n\n"
        guard step > 0, qi < messages.count else { return out + (out.isEmpty ? "" : "The user now says:\n") + next }
        let q = messages[qi]
        // the tools before the latest one (its result is `next`), each in short
        let done = Array(messages[(qi + 1)..<index].filter { $0.role == .tool && !$0.running }.dropLast())
        let each = Int(room * 0.15) / max(1, done.count)
        let used = done.map { "- \($0.tool) \($0.args): " + String($0.detail.prefix(each)) }
        out += "The user asked:\n" + (q.prompt ?? q.text)
        if !used.isEmpty { out += "\n\nTools you already used for it (done, don't repeat them):\n" + used.joined(separator: "\n") }
        let latest = next.count > Int(room * 0.25) ? String(next.prefix(Int(room * 0.25))) + "\n…(cut)\n</tool_response>" : next
        return out + "\n\nThe latest tool result:\n" + latest
    }

    /// The last turns that fit in `maxChars`, as lines the model can read before the next question.
    static func transcript(_ turns: [EngineTurn], maxChars: Int) -> String {
        var lines: [String] = []
        var used = 0
        for t in turns.reversed() {
            let line = (t.user ? "User: " : "Assistant: ") + t.text
            if used + line.count > maxChars {
                if lines.isEmpty { lines.append(String(line.suffix(maxChars))) }
                break
            }
            lines.insert(line, at: 0)
            used += line.count + 1
        }
        return lines.joined(separator: "\n")
    }

    /// Opens a saved chat: its messages on screen, its turns handed to the engine.
    func open(_ saved: SavedChat) {
        // a phone chat: the server chat on screen is left (its reply goes on on the server)
        if remote != nil { guard phase != .generating || remote?.run != nil else { return }; leaveServer() }
        // leaving a Nobody chat ends it
        if nobody { endNobody { self.open(saved) }; return }
        // While a reply is being written: the chat opens to read (the reply goes on in its own); this one, back to it.
        guard phase != .generating else {
            if saved.id == chatID { closePeek() } else { peek = saved; peekMessages = Self.messages(of: saved) }
            return
        }
        peek = nil
        peekMessages = []
        resume = nil
        AgentContext.freeze()
        ChatStore.shared.setUnread(saved.id, false)
        messages = Self.messages(of: saved)
        chatID = saved.id
        chatCreated = saved.created
        attachments = []
        pendingRestore = history()
        if phase == .ready { applyPendingRestore() }
        // messages other chats left here (the chats tool): answered now, in turn
        let waiting = ChatStore.shared.takeWaiting(saved.id)
        if !waiting.isEmpty {
            queued.append(contentsOf: waiting)
            DispatchQueue.main.async { self.sendNextQueued() }
        }
    }

    /// Back from a chat opened to read, to the one with the reply.
    func closePeek() {
        peek = nil
        peekMessages = []
    }

    static func messages(of saved: SavedChat) -> [ChatMessage] {
        saved.messages.map {
            ChatMessage(role: ChatMessage.Role(rawValue: $0.role) ?? .note, text: $0.text, sources: $0.sources ?? [],
                        icon: $0.icon ?? "", summary: $0.summary ?? "", detail: $0.detail ?? "",
                        tool: $0.tool ?? "", args: $0.args ?? "", images: $0.images ?? [], files: $0.files ?? [], prompt: $0.prompt,
                        time: $0.time.map { Date(timeIntervalSince1970: $0) })
        }
    }

    /// A saved chat was deleted: if it's the one on screen, a new chat starts.
    func forget(_ id: UUID) {
        if peek?.id == id { closePeek() }
        guard chatID == id else { return }
        if phase == .generating {
            // stopped first: the answer's end must not save it again as a new chat
            forgotten = true
            resume = nil
            stopFlag?.isStopped = true
        } else {
            chatID = nil
            newChat()
        }
    }

    private func persist() {
        guard !nobody, !forgotten, remote == nil else { return }
        guard let first = messages.first(where: { $0.role == .user }) else { return }
        if chatID == nil {
            let id = UUID()
            AgentFiles.adoptScratch(id)
            chatID = id
            chatCreated = Date()
        }
        // a chat you renamed keeps its name
        let was = ChatStore.shared.chats.first { $0.id == chatID }
        let saved = SavedChat(
            id: chatID!, title: was?.renamed == true ? was!.title : ChatStore.title(from: first.text), model: modelName,
            created: chatCreated, updated: Date(),
            messages: messages.map {
                .init(role: $0.role.rawValue, text: $0.text, sources: $0.sources.isEmpty ? nil : $0.sources,
                      icon: $0.icon.isEmpty ? nil : $0.icon, summary: $0.summary.isEmpty ? nil : $0.summary,
                      detail: $0.detail.isEmpty ? nil : $0.detail, tool: $0.tool.isEmpty ? nil : $0.tool,
                      args: $0.args.isEmpty ? nil : $0.args, images: $0.images.isEmpty ? nil : $0.images,
                      files: $0.files.isEmpty ? nil : $0.files, prompt: $0.prompt,
                      time: $0.time?.timeIntervalSince1970)
            },
            renamed: was?.renamed, pinned: was?.pinned,
            // answered while another chat was open to read: unread until it's opened
            unread: phase != .generating && peek != nil && peek?.id != chatID ? true : was?.unread)
        ChatStore.shared.save(saved)
    }

    /// An answer as it should be read or spoken: without the thinking and the tool calls.
    nonisolated static func visibleText(_ text: String) -> String { ReplyText.visible(text) }

    /// The thinking part of an answer, and whether it is still going.
    nonisolated static func thinkingText(_ text: String) -> (text: String, open: Bool)? { ReplyText.thinking(text) }

    // MARK: Turns

    nonisolated private func primeLater(_ eng: ChatEngine) {
        queue.async {
            let stats = eng.prime()
            guard stats.rc != 0 || stats.promptTokens > 0 else { return }
            if stats.rc == 0 {
                let held = stats.contextTokens
                DispatchQueue.main.async { self.contextUsed = held }
            }
            EventLog.add("primed, rc \(stats.rc) \(stats.errorName), \(stats.promptTokens) tok" + String(format: " %.2f s", stats.prefillSeconds))
        }
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        resume = nil
        pausedForBackground = false
        if remote != nil {
            if !text.isEmpty || !attachments.isEmpty { remoteSend(text) }
            return
        }
        if !attachments.isEmpty {
            sendDocument(question: text)
            return
        }
        guard phase == .ready, !text.isEmpty, engine != nil else { return }
        runTurn(prompt: text)
    }

    /// A message while a reply is written: into it (`after` false: the model reads it at its next step) or after it.
    func sendWhileBusy(_ rawText: String, after: Bool) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phase == .generating else { return }
        if remote != nil { remoteSend(text, after: after); return }
        if after { queued.append(text) } else { steering.append(text) }
    }

    /// A queued (or not yet read) message back, to change it in the box or drop it.
    func unqueue(_ text: String) {
        if let i = queued.firstIndex(of: text) { queued.remove(at: i) } else if let i = steering.firstIndex(of: text) { steering.remove(at: i) }
    }

    func sendNextQueued() {
        guard phase == .ready, !queued.isEmpty else { return }
        let next = queued.removeFirst()
        send(next)
    }

    // MARK: Attached document

    /// Characters per token the cap assumes. The shown estimate uses 4 (English prose is about that); 3.5 leaves
    /// room for text that splits into more tokens, so a document cut to the cap still fits.
    nonisolated static let capCharsPerToken = 3.5
    /// Room kept for the system message before the engine has reported what it holds.
    nonisolated static let systemReserveTokens = 256
    /// Room kept for the chat template and the line that names the document.
    nonisolated static let documentFramingTokens = 32

    /// How many characters of a document fit this chat now, next to a question of `questionChars` characters and a
    /// full-length reply. The engine refuses a turn whose prompt plus `replyTokens` would pass `contextTokens`.
    func documentBudgetChars(questionChars: Int = 0) -> Int {
        let held = contextUsed > 0 ? contextUsed : Self.systemReserveTokens
        let question = max(64, Int((Double(questionChars) / 3.0).rounded(.up)))
        let tokens = contextLimit - held - replyLimit - 1 - Self.documentFramingTokens - question
        return max(0, Int(Double(tokens) * Self.capCharsPerToken))
    }

    /// The fit the chip shows: what would be sent with a short question.
    var attachedDocumentFit: AttachedDocument.Fit? {
        attachments.isEmpty ? nil : ChatAttachment.combined(attachments).fitted(maxChars: documentBudgetChars())
    }

    /// "report.pdf (12 pages)", or "(first 5 of 12 pages)" when the rest did not fit.
    static func documentLabel(_ doc: AttachedDocument, _ fit: AttachedDocument.Fit) -> String {
        guard doc.isPDF else { return fit.truncated ? "\(doc.name) (first part)" : doc.name }
        let total = doc.pageCount == 1 ? "1 page" : "\(doc.pageCount) pages"
        if !fit.truncated { return "\(doc.name) (\(total))" }
        if fit.pages == 0 { return "\(doc.name) (part of page 1 of \(doc.pageCount))" }
        return "\(doc.name) (first \(fit.pages) of \(total))"
    }

    private func sendDocument(question rawQuestion: String) {
        guard phase == .ready, engine != nil, !attachments.isEmpty else { return }
        let list = attachments
        let doc = ChatAttachment.combined(list)
        let onlyPictures = list.allSatisfy { $0.kind == .picture }
        let onlyVideos = list.allSatisfy { $0.kind == .video }
        let question = !rawQuestion.isEmpty ? rawQuestion
            : onlyPictures ? "What does it say? Summarize the text in it."
            : onlyVideos ? "What can you tell about this video?"
            : list.count == 1 ? AttachedDocument.defaultQuestion : "Summarize these in a few bullet points each."
        let fit = doc.fitted(maxChars: documentBudgetChars(questionChars: question.count))
        guard !fit.text.isEmpty else {
            messages.append(ChatMessage(role: .note, text: "No room left in this chat for \(doc.name): start a new chat."))
            return
        }
        attachments = []
        // too big to give the model at once: it reads it all, a part at a time
        if fit.truncated {
            let files = list.filter { $0.imageFile == nil }.map { a in
                ChatAttachment.entry(a.kind == .pasted ? "Pasted text (\(a.lines) lines)" : a.name, a.stored)
            }
            readInParts(doc, question: question, shownText: rawQuestion.isEmpty ? question : rawQuestion,
                        images: list.compactMap(\.imageFile), files: files)
            return
        }
        var prompt = (list.count == 1 && list[0].kind == .file ? "Document: \(doc.name)\n\n" : "") + fit.text + "\n\n"
        if fit.truncated { prompt += "(The rest didn't fit: only this first part is included.)\n\n" }
        prompt += question
        let files = list.filter { $0.imageFile == nil }.map { a in
            ChatAttachment.entry(a.kind == .pasted ? "Pasted text (\(a.lines) lines)" : list.count == 1 ? Self.documentLabel(a.doc, fit) : a.name,
                                 a.stored)
        }
        EventLog.add("attachments turn, \(list.count), \(fit.text.count) chars sent")
        runTurn(prompt: prompt, shownText: rawQuestion.isEmpty ? question : rawQuestion, images: list.compactMap(\.imageFile), files: files)
        status = "reading \(doc.name), about \(fit.approxTokens) tok..."
    }

    // MARK: Reading in parts

    /// Notes per part are kept to this many tokens at most (fewer when there are many parts).
    nonisolated static let partNotesTokens = 450

    /// A document (a long paste, a big file) too big for the chat's context: the model reads all of it, a part at a
    /// time, each on its own (the engine reset), writing notes on what matters for the question. If the notes are
    /// too long together, they're merged. Then the chat is put back in the engine and the question is asked with
    /// the notes. It shows as a step in the chat ("Reading … part 3 of 12"); Stop stops it.
    private func readInParts(_ doc: AttachedDocument, question: String, shownText: String, images: [String], files: [String]) {
        guard let eng = engine else { return }
        let full = doc.pages.joined(separator: "\n\n")
        let before = history()
        let questionTokens = question.count / 3 + 64
        // the room the answer turn has for the notes, and each part on a fresh context
        let finalRoom = max(400, contextLimit - Self.systemReserveTokens - replyLimit - questionTokens - 200
                            - Self.historyTokens(before))
        let partRoom = max(500, contextLimit - Self.systemReserveTokens - Self.partNotesTokens - questionTokens - 200)
        let partChars = min(48_000, Int(Double(partRoom) * Self.capCharsPerToken))
        let parts = Self.split(full, maxChars: partChars)
        let notesTokens = max(120, min(Self.partNotesTokens, finalRoom / max(1, parts.count)))
        let finalChars = Int(Double(finalRoom) * Self.capCharsPerToken)
        let mergeChars = Int(Double(partRoom) * Self.capCharsPerToken)

        var q = ChatMessage(role: .user, text: shownText)
        q.images = images
        q.files = files
        messages.append(q)
        let qIndex = messages.count - 1
        var row = ChatMessage(role: .tool, text: "Reading \(doc.name): \(parts.count) parts")
        row.icon = "file"
        row.tool = "read"
        let title = (doc.name == "pasted text" ? "Pasted text" : doc.name) + " · \(parts.count) parts"
        if let d = try? JSONSerialization.data(withJSONObject: ["title": title, "characters": full.count, "parts": parts.count],
                                               options: [.sortedKeys]) { row.args = String(data: d, encoding: .utf8) ?? "" }
        row.running = true
        messages.append(row)
        let rowIndex = messages.count - 1
        phase = .generating
        typingLabel = "Reading"
        turnStartedAt = Date()
        status = "reading \(doc.name) in \(parts.count) parts..."
        onTurnStart?()
        let flag = StopFlag()
        stopFlag = flag
        let thinking = GGUFSettings.thinking
        EventLog.add("read in parts: \(full.count) chars, \(parts.count) parts of \(partChars), notes \(notesTokens) tok")

        queue.async {
            #if canImport(llama)
            (eng as? LlamaEngine)?.thinking = false
            #endif
            // one pass on a fresh context: its text, without any thinking
            func pass(_ prompt: String, _ maxTokens: Int) -> (String, TurnStats) {
                try? eng.reset()
                var out = ""
                let st = eng.generate(prompt: prompt, maxTokens: maxTokens, temperature: 0.2) { piece in
                    out += piece
                    return flag.isStopped
                }
                return (ReplyText.visible(out).trimmingCharacters(in: .whitespacesAndNewlines), st)
            }
            var notes: [String] = []
            var failed: String?
            for (i, part) in parts.enumerated() {
                if flag.isStopped { break }
                DispatchQueue.main.async {
                    guard rowIndex < self.messages.count else { return }
                    self.messages[rowIndex].summary = "part \(i + 1) of \(parts.count)"
                    self.status = "reading part \(i + 1) of \(parts.count)..."
                }
                let (text, st) = pass(Self.partPrompt(part, index: i, count: parts.count, name: doc.name, question: question), notesTokens)
                if st.rc != 0 { failed = st.errorName; break }
                notes.append(text.isEmpty ? "nothing relevant" : text)
            }
            // the notes too long for the answer: merged, a group at a time, until they fit
            var merged = notes.enumerated().map { "Part \($0.offset + 1):\n\($0.element)" }
            var rounds = 0
            while failed == nil, !flag.isStopped, merged.joined(separator: "\n\n").count > finalChars, merged.count > 1, rounds < 4 {
                rounds += 1
                DispatchQueue.main.async { self.status = "putting the notes together..." }
                var groups: [[String]] = [[]]
                for n in merged {
                    if !groups[groups.count - 1].isEmpty, (groups[groups.count - 1] + [n]).joined(separator: "\n\n").count > mergeChars { groups.append([]) }
                    groups[groups.count - 1].append(n)
                }
                var next: [String] = []
                for g in groups {
                    if flag.isStopped { break }
                    let (text, st) = pass(Self.mergePrompt(g.joined(separator: "\n\n"), question: question), notesTokens * 2)
                    if st.rc != 0 { failed = st.errorName; break }
                    next.append(text)
                }
                merged = next
            }
            #if canImport(llama)
            (eng as? LlamaEngine)?.thinking = thinking
            #endif
            // the chat back in the engine, as it was before this question
            try? eng.reset()
            let restored = !before.isEmpty && eng.keepsHistory && eng.restore(before)
            if before.isEmpty || !restored { _ = eng.prime() }
            let notesText = String(merged.joined(separator: "\n\n").prefix(finalChars))
            DispatchQueue.main.async {
                guard rowIndex < self.messages.count, qIndex < self.messages.count else { return }
                self.messages[rowIndex].running = false
                self.messages[rowIndex].summary = flag.isStopped ? "stopped" : failed != nil ? "error: \(failed!)" : "read \(parts.count) parts"
                self.messages[rowIndex].detail = notesText
                self.toolsSent = false
                self.contextUsed = 0
                if !before.isEmpty, !restored {
                    self.pendingTranscript = Self.transcript(before, maxChars: Int(Double(self.contextLimit) * Self.capCharsPerToken * 0.3))
                }
                if flag.isStopped || failed != nil {
                    // (reading in parts doesn't go on after the background: it stops there)
                    self.pausedForBackground = false
                    self.stopFlag = nil
                    self.phase = .ready
                    self.typingLabel = Self.readingLabel
                    self.messages.append(ChatMessage(role: .note, text: flag.isStopped ? "Stopped." : "error: \(failed!)"))
                    self.onAssistantDone?()
                    self.persist()
                    return
                }
                let prompt = "\(doc.name) was too long to read at once (\(full.count) characters), so it was read in \(parts.count) parts. "
                    + "Notes from all of it, in order:\n\n" + notesText + "\n\n" + question
                self.messages[qIndex].prompt = prompt
                self.messages.append(ChatMessage(role: .assistant, text: ""))
                self.typingLabel = "Thinking"
                self.runTurn(prompt: prompt, reuse: self.messages.count - 1, flag: flag)
            }
        }
    }

    nonisolated static func partPrompt(_ part: String, index: Int, count: Int, name: String, question: String) -> String {
        "You are reading \(name), a long text, in \(count) parts, to answer this later: \"\(question)\"\n\n"
            + "This is part \(index + 1) of \(count):\n\n<part>\n\(part)\n</part>\n\n"
            + "Write short notes of everything in this part that matters for that: facts, names, numbers, steps, "
            + "anything you'd need to answer. Only the notes, as a list, no introduction, no tool calls. "
            + "If nothing in it matters, write: nothing relevant."
    }

    nonisolated static func mergePrompt(_ notes: String, question: String) -> String {
        "These are notes taken from parts of a long text, to answer: \"\(question)\"\n\n\(notes)\n\n"
            + "Put them together into one shorter list of notes. Keep every fact, name and number that matters for the "
            + "question, in order; drop repeats and what doesn't matter. Only the notes, no introduction."
    }

    /// The text cut into parts of at most `maxChars`, at line ends where it can.
    nonisolated static func split(_ text: String, maxChars: Int) -> [String] {
        var parts: [String] = []
        var cur = ""
        for line in text.components(separatedBy: "\n") {
            var l = Substring(line)
            while l.count > maxChars {
                if !cur.isEmpty { parts.append(cur); cur = "" }
                parts.append(String(l.prefix(maxChars)))
                l = l.dropFirst(maxChars)
            }
            if cur.count + l.count + 1 > maxChars, !cur.isEmpty { parts.append(cur); cur = "" }
            cur += cur.isEmpty ? String(l) : "\n" + l
        }
        if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(cur) }
        return parts.isEmpty ? [""] : parts
    }

    /// About how many tokens the chat so far takes.
    nonisolated static func historyTokens(_ turns: [EngineTurn]) -> Int {
        Int(Double(turns.reduce(0) { $0 + $1.text.count + 16 }) / 3.5)
    }

    // MARK: Message actions (nanocode's: under each message)

    /// The chat as it was up to `index` (not included): the messages go, the model takes the rest again.
    private func rewind(to index: Int) {
        resume = nil
        messages.removeSubrange(index..<messages.count)
        pendingRestore = history()
        applyPendingRestore()
    }

    /// The question a reply answers.
    func question(before index: Int) -> Int? {
        guard index > 0 else { return nil }
        return messages[..<index].lastIndex { $0.role == .user }
    }

    /// Resend a question (or send it edited): what came after it goes.
    func resend(_ id: UUID, text: String? = nil) {
        if remote != nil { remoteResend(id, text: text); return }
        guard phase == .ready, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        let m = messages[i]
        let edited = text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let edited, edited.isEmpty { return }
        rewind(to: i)
        if let edited, edited != m.text {
            // the attachments stay: their text, then the new question
            if let full = m.prompt, full.hasSuffix(m.text) {
                runTurn(prompt: String(full.dropLast(m.text.count)) + edited, shownText: edited, images: m.images, files: m.files)
            } else {
                runTurn(prompt: edited, shownText: edited, images: m.images, files: m.files)
            }
        } else {
            runTurn(prompt: m.prompt ?? m.text, shownText: m.text, images: m.images, files: m.files)
        }
    }

    /// Regenerate a reply: its question is asked again.
    func regenerate(_ id: UUID) {
        if remote != nil {
            if let i = messages.firstIndex(where: { $0.id == id }), let q = question(before: i) { remoteResend(messages[q].id, keepReply: true) }
            return
        }
        guard phase == .ready, let i = messages.firstIndex(where: { $0.id == id }), let q = question(before: i) else { return }
        resend(messages[q].id)
    }

    /// Delete a question and its answer (or, from a reply, the question it answers and the reply).
    func deleteMessage(_ id: UUID) {
        if remote != nil { remoteDelete(id); return }
        guard phase == .ready, var i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].role != .user { guard let q = question(before: i) else { return }; i = q }
        var end = i + 1
        while end < messages.count && messages[end].role != .user { end += 1 }
        messages.removeSubrange(i..<end)
        resume = nil
        pendingRestore = history()
        applyPendingRestore()
        persistOrForget()
    }

    /// A reply edited by you: the model sees your version from the next message on.
    func editReply(_ id: UUID, text: String) {
        if remote != nil { remoteEditReply(id, text: text); return }
        guard phase == .ready, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].text = text
        resume = nil
        pendingRestore = history()
        applyPendingRestore()
        persist()
    }

    /// Rewrite shorter, Explain simpler: asked as your next message.
    func askAbout(_ prompt: String) {
        if remote != nil { remoteSend(prompt); return }
        guard phase == .ready, engine != nil else { return }
        runTurn(prompt: prompt)
    }

    /// Fork: a copy of the chat up to this reply, opened, to try another direction.
    func fork(_ id: UUID) {
        if remote != nil { remoteFork(id); return }
        guard phase == .ready, !nobody, let i = messages.firstIndex(where: { $0.id == id }) else { return }
        persist()
        let kept = Array(messages[...i])
        let title = (ChatStore.shared.chats.first { $0.id == chatID }?.title ?? ChatStore.title(from: kept.first { $0.role == .user }?.text ?? ""))
        let copy = SavedChat(
            id: UUID(), title: title + " (fork)", model: modelName, created: Date(), updated: Date(),
            messages: kept.map {
                .init(role: $0.role.rawValue, text: $0.text, sources: $0.sources.isEmpty ? nil : $0.sources,
                      icon: $0.icon.isEmpty ? nil : $0.icon, summary: $0.summary.isEmpty ? nil : $0.summary,
                      detail: $0.detail.isEmpty ? nil : $0.detail, tool: $0.tool.isEmpty ? nil : $0.tool,
                      args: $0.args.isEmpty ? nil : $0.args, images: $0.images.isEmpty ? nil : $0.images,
                      files: $0.files.isEmpty ? nil : $0.files, prompt: $0.prompt,
                      time: $0.time?.timeIntervalSince1970)
            },
            renamed: true)
        ChatStore.shared.save(copy)
        open(copy)
    }

    /// Rename the chat on screen.
    func rename(_ title: String) {
        if remote != nil { remoteRename(title); return }
        guard let id = chatID else { return }
        ChatStore.shared.rename(id, to: title)
    }

    /// The chat on screen, saved (or, emptied, deleted).
    private func persistOrForget() {
        guard !nobody else { return }
        if messages.contains(where: { $0.role == .user }) { persist() }
        else if let id = chatID { ChatStore.shared.delete(id); chatID = nil }
    }

    /// One reply. `step` counts the tool calls so far in this answer: a reply that ends in a tool call runs the tool
    /// and comes back here with the result, until the model answers without one.
    private func runTurn(prompt rawText: String, shownText: String? = nil, reuse: Int? = nil, flag existing: StopFlag? = nil,
                         step: Int = 0, images: [String] = [], files: [String] = []) {
        guard let eng = engine else { return }
        let index: Int
        if let reuse {
            index = reuse
        } else {
            var question = ChatMessage(role: .user, text: shownText ?? rawText)
            question.images = images
            question.files = files
            if let shownText, shownText != rawText { question.prompt = rawText }
            messages.append(question)
            messages.append(ChatMessage(role: .assistant, text: ""))
            index = messages.count - 1
            turnStartedAt = Date()
            // a new question: an answer paused in the background doesn't go on any more (its place has moved)
            resume = nil
            pausedForBackground = false
        }
        phase = .generating
        spokenChars = 0
        var text = rawText
        if let earlier = pendingTranscript {
            pendingTranscript = nil
            text = "Earlier in this chat:\n" + earlier + "\n\nThe user now says:\n" + rawText
        }
        if reuse == nil, droppedTask {
            droppedTask = false
            text = "(The request before this one was stopped: its tool call didn't work. Leave it, unless the user asks for it again.)\n\n" + text
        }
        let tools = autochatPrompt() == nil
        if step == 0 {
            agentSources = []
            researching = tools && webTools && AgentTools.wantsResearch(rawText)
            nudged = false
            pushedAnswer = false
            toolsOver = false
            lastFailedCall = ""
            doneCalls = [:]
            writtenPaths = [:]
            overWhy = nil
            continued = 0
            if reuse == nil { refits = 0 }
        }
        // classify used the engine: the chat is gone from it, so the answer goes on from the question in short
        if carryNext, step > 0 {
            carryNext = false
            text = carryOver(before: index, then: rawText, step: step)
        }
        // The context nearly full (a 4K model fills it in a few turns): before it overflows, the model starts over
        // with the chat in short and goes on, rather than failing with "context full". (GGUF drops its oldest turns.)
        if gguf == nil, contextUsed > 0, refits < Self.maxRefits {
            let preamble = tools && !toolsSent ? AgentContext.toolTokens(web: webTools, compact: AgentContext.compact(contextLimit)) : 0
            let need = Int(Double(text.count) / Self.capCharsPerToken) + preamble + replyLimit + 64
            if contextUsed + need > contextLimit {
                refits += 1
                let carry = carryOver(before: index, then: rawText, step: step)
                EventLog.add("context nearly full (\(contextUsed) used, \(need) more needed): starting over in short, step \(step)")
                contextUsed = 0
                toolsSent = false
                typingLabel = "Thinking"
                queue.async {
                    try? eng.reset()
                    DispatchQueue.main.async { self.runTurn(prompt: carry, reuse: index, flag: existing, step: step) }
                }
                return
            }
        }
        AgentContext.compactNow = AgentContext.compact(contextLimit)
        let toolsNow = "\(webTools) \(Mail.config != nil) \(AgentContext.toolsKey) \(AgentContext.text.hashValue)"
        if tools, gguf == nil, !toolsSent || toolsSentFor != toolsNow {
            text = AgentTools.preamble(web: webTools, compact: AgentContext.compact(contextLimit)) + "\n\n---\n\n" + text
            toolsSent = true
            toolsSentFor = toolsNow
        }
        EventLog.add("turn start, prompt \(text.count) chars, message \(index), step \(step)")
        let expected = Double(max(replyLimit, 1) * 4)
        AnswerBackground.shared.began(progress: { [weak self] in
            guard let self, index < self.messages.count else { return 0 }
            return min(0.95, Double(self.messages[index].text.count) / expected)
        }, stop: { [weak self] in self?.pauseForBackground() })
        if step == 0, autochatPrompt() == nil || Self.voiceTest { onTurnStart?() }

        let flag = existing ?? StopFlag()
        self.stopFlag = flag
        // the Nobody chat was ended between two turns of this answer: this one stops at once
        if afterNobody != nil || forgotten { flag.isStopped = true }
        let isGGUF = gguf != nil
        let thinking = GGUFSettings.thinking
        let thinkBudget = GGUFSettings.thinkBudget
        let temperature: Float = isGGUF ? (thinking ? 0.6 : 0.7) : (sampling ? 0.7 : 0)
        let maxTokens = replyLimit
        let contextLimit = contextLimit
        let isAutochat = autochatPrompt() != nil
        let toolStop = StopFlag()
        let heard = ReplyBox()
        // the whole reply, for the loop check (at each new line)
        let written = ReplyBox()
        let looped = StopFlag()

        queue.async {
            #if canImport(llama)
            (eng as? LlamaEngine)?.thinking = thinking
            (eng as? LlamaEngine)?.thinkBudget = thinkBudget
            #endif
            // What's written reaches the screen in batches (the first piece at once, then at most every 50 ms): each
            // change to the chat lays it out again, and a token at a time is most of the phone's work besides the model.
            // The checks below (a tool call ended, a loop) still see every piece.
            let batch = UIBatch()
            let show: (String) -> Void = { piece in
                DispatchQueue.main.async {
                    guard index < self.messages.count else { return }
                    if self.messages[index].text.isEmpty {
                        EventLog.add(String(format: "first token %.2f s after turn start", Date().timeIntervalSince(self.turnStartedAt)))
                    }
                    self.messages[index].text += piece
                    // a tool call being written (a whole document for a PDF takes a while): its step shows now
                    if tools, piece.contains("\"") || piece.contains(">"),
                       let partial = ReplyText.pendingToolCall(self.messages[index].text) {
                        let label = ReplyText.pendingLabel(partial) ?? "Preparing a tool"
                        if self.typingLabel != label { self.typingLabel = label }
                    }
                    // Voice reads the answer, not the thinking before it.
                    let visible = Self.visibleText(self.messages[index].text)
                    if visible.count > self.spokenChars {
                        let new = String(visible.dropFirst(self.spokenChars))
                        self.spokenChars = visible.count
                        self.onAssistantPiece?(new)
                    }
                }
            }
            let stats = eng.generate(prompt: text, maxTokens: maxTokens, temperature: temperature) { piece in
                if let chunk = batch.add(piece) { show(chunk) }
                // A finished tool call ends the reply here: the tool runs, then the model goes on.
                if tools, piece.contains(">") {
                    heard.text += piece
                    if ReplyText.visible(heard.text, keepToolCalls: true).contains("</tool_call>") { toolStop.isStopped = true }
                } else if tools {
                    heard.text += piece
                }
                written.text += piece
                if piece.contains("\n"), ReplyText.looping(written.text) { looped.isStopped = true }
                return flag.isStopped || toolStop.isStopped || looped.isStopped
            }
            // the rest of what was written, before the turn's end is handled (the same queue: in order)
            if let rest = batch.rest() { show(rest) }
            // While the answer is still being read out: what the next turn starts with, whatever is said.
            if !isAutochat { self.primeLater(eng) }
            DispatchQueue.main.async {
                let stopped = flag.isStopped
                if stats.rc == 0 { self.contextUsed = stats.contextTokens }
                // a call the model ended without its </tool_call> (it stopped by itself, not at the length limit): run too
                let reply = index < self.messages.count ? self.messages[index].text : ""
                // The context filled up mid-reply: room is made and the reply goes on (twice at most)
                if stats.cutByContext, !stopped, !looped.isStopped, stats.rc == 0, !toolStop.isStopped,
                   self.continued < 2, index < self.messages.count {
                    self.continued += 1
                    EventLog.add("reply cut off by the full context: going on (\(self.continued))")
                    self.runTurn(prompt: Self.goOnPrompt, reuse: index, flag: flag, step: step)
                    return
                }
                let unclosed = tools && !toolStop.isStopped && stats.generatedTokens < maxTokens && !stats.cutByContext
                    && ReplyText.pendingToolCall(reply) != nil
                if toolStop.isStopped || unclosed, !stopped, stats.rc == 0, index < self.messages.count,
                   let call = AgentTools.call(in: unclosed ? reply + "\n</tool_call>" : reply) {
                    self.runTool(call, step: step, flag: flag)
                    return
                }
                // A research answer without a single page read: once, the model is told to read some first.
                if tools, self.researching, !self.nudged, self.agentSources.isEmpty, !stopped, stats.rc == 0,
                   step < AgentTools.maxSteps, index < self.messages.count {
                    self.nudged = true
                    self.messages.remove(at: index)
                    self.messages.append(ChatMessage(role: .assistant, text: ""))
                    self.runTurn(prompt: AgentTools.readFirst, reuse: self.messages.count - 1, flag: flag, step: step + 1)
                    return
                }
                // After the tools, a reply with no answer in it (only thinking): asked once to write it.
                if tools, step > 0, !self.pushedAnswer, !stopped, stats.rc == 0, index < self.messages.count,
                   Self.visibleText(self.messages[index].text).isEmpty {
                    self.pushedAnswer = true
                    self.messages.append(ChatMessage(role: .assistant, text: ""))
                    self.runTurn(prompt: AgentTools.answerNow, reuse: self.messages.count - 1, flag: flag, step: step + 1)
                    return
                }
                // The context is full: once, the model starts over with the chat in short (and what the tools gave
                // so far in this answer), and goes on from there.
                if stats.rc != 0, stats.errorName == "ContextFull", self.refits < Self.maxRefits, !stopped, index < self.messages.count {
                    self.refits += 1
                    self.messages[index].text = ""
                    let carry = self.carryOver(before: index, then: rawText, step: step)
                    EventLog.add("context full: starting over in short, step \(step)")
                    self.typingLabel = "Thinking"
                    self.contextUsed = 0
                    self.toolsSent = false
                    self.pendingTranscript = nil
                    self.queue.async {
                        try? eng.reset()
                        DispatchQueue.main.async {
                            self.runTurn(prompt: carry, reuse: index, flag: flag, step: step)
                        }
                    }
                    return
                }
                if stats.cutByContext, !stopped, stats.rc == 0, !toolStop.isStopped {
                    self.messages.append(ChatMessage(role: .note, text: "The reply was cut off: the context is full. Start a new chat" + (isGGUF ? ", or pick a bigger context in Settings." : ".")))
                }
                // caught repeating itself: stopped, and said so (asking again usually goes better)
                if looped.isStopped, !stopped, stats.rc == 0 {
                    EventLog.add("reply stopped: it was repeating itself")
                    self.messages.append(ChatMessage(role: .note, text: "Stopped: the model started repeating itself. Ask again, or in other words."))
                }
                if step > 0, stats.rc == 0, index < self.messages.count, !self.agentSources.isEmpty {
                    self.messages[index].sources = self.agentSources
                }
                self.stopFlag = nil
                self.phase = .ready
                self.typingLabel = Self.readingLabel
                // Paused by the app leaving the screen: it goes on when the app is back.
                if stopped, stats.rc == 0, self.pausedForBackground, index < self.messages.count {
                    self.pausedForBackground = false
                    AnswerBackground.shared.ended()
                    EventLog.add("paused in the background, message \(index)")
                    if ReplyText.thinking(self.messages[index].text)?.open == true { self.messages[index].text = "" }
                    self.resume = { [weak self] in
                        self?.runTurn(prompt: Self.continuePrompt, reuse: index, step: step + 1)
                    }
                    if !isAutochat { self.persist() }
                    return
                }
                self.onAssistantDone?()
                EventLog.add("turn end, rc \(stats.rc) \(stats.errorName), prefill \(stats.promptTokens) tok" + String(format: " %.2f s, decode ", stats.prefillSeconds) + "\(stats.generatedTokens) tok" + String(format: " %.1f tok/s, stopped ", stats.decodeTokPerSec) + "\(stopped)")
                // A stopped answer says so: a turn that ends after a word or two must not look like a hang.
                if stopped, stats.rc == 0 {
                    // stopped before a word of it: no empty reply left above the note
                    if index < self.messages.count, self.messages[index].role == .assistant,
                       self.messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.messages.remove(at: index)
                    }
                    self.messages.append(ChatMessage(role: .note, text: "Stopped."))
                }
                if stats.rc != 0 {
                    if index < self.messages.count, self.messages[index].text.isEmpty {
                        self.messages.remove(at: index)
                    }
                    let why = stats.errorName == "ContextFull"
                        ? "context full (\(contextLimit) tokens): start a new chat" + (isGGUF ? ", or pick a bigger context in Settings" : "")
                        : "error: \(stats.errorName)"
                    self.messages.append(ChatMessage(role: .note, text: why))
                }
                if !isAutochat { self.persist() }
                AnswerBackground.shared.ended()
                if !isAutochat, !stopped, stats.rc == 0, UIApplication.shared.applicationState != .active, index < self.messages.count {
                    // a Nobody chat's words don't go into a notification (the lock screen, the list of notifications)
                    Notifier.answerReady(self.nobody ? "" : Self.visibleText(self.messages[index].text), chat: self.nobody ? nil : self.chatID)
                }
                self.status = String(
                    format: "prefill %d tok %.1f tok/s · decode %d tok %.1f tok/s · ctx %d · peak %@",
                    stats.promptTokens, stats.prefillTokPerSec,
                    stats.generatedTokens, stats.decodeTokPerSec,
                    stats.contextTokens, EngineMemory.formatGiB(stats.peakFootprintBytes)
                ) + (stopped ? " · stopped" : "") + (self.engineNote.hasPrefix("4-bit") ? " · 4-bit experts (no 2-bit file)" : "")
                if isAutochat {
                    print("TF reply: " + (index < self.messages.count ? self.messages[index].text : ""))
                    print("TF rc \(stats.rc) " + self.status + " · thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
                    print("TF after turn: footprint \(EngineMemory.formatGiB(stats.currentFootprintBytes)), available \(EngineMemory.formatGiB(EngineMemory.availableBytes()))")
                    self.engine = nil
                    let finish = {
                        self.queue.async {
                            eng.close()
                            fflush(stdout)
                            exit(0)
                        }
                    }
                    guard Self.voiceTest else { finish(); return }
                    // Voice test: let the answer be spoken to the end (at most 90 s) before the app exits.
                    Task { @MainActor in
                        for _ in 0..<180 {
                            try? await Task.sleep(for: .milliseconds(500))
                            if self.voiceBusy?() != true { break }
                        }
                        print("TF voice test end")
                        finish()
                    }
                }
            }
        }
    }

    /// The model asked for a tool: a step in the chat while it runs, then the result goes back to the model.
    private func runTool(_ call: AgentTools.Call, step: Int, flag: StopFlag) {
        // Told to stop calling tools, it called one anyway: the answer ends here rather than going round.
        if toolsOver {
            EventLog.add("tool \(call.name) step \(step + 1): not run, the tools were over")
            AnswerBackground.shared.ended()
            stopFlag = nil
            phase = .ready
            typingLabel = Self.readingLabel
            status = "stopped"
            messages.append(ChatMessage(role: .note, text: overWhy ?? "Stopped: the model kept calling tools instead of answering. Try asking again in other words."))
            if overWhy == nil { droppedTask = true }
            onAssistantDone?()
            persist()
            return
        }
        let label = AgentTools.label(call)
        var row = ChatMessage(role: .tool, text: label.subject.isEmpty ? label.title : label.title + ": " + label.subject)
        row.icon = label.icon
        row.running = true
        row.tool = call.name.isEmpty ? "tool" : call.name
        if let d = try? JSONSerialization.data(withJSONObject: call.arguments, options: [.sortedKeys]) { row.args = String(data: d, encoding: .utf8) ?? "" }
        messages.append(row)
        let rowIndex = messages.count - 1
        typingLabel = "Working"
        status = "tool: " + row.text
        // What's left of the context, less room for the answer, at about 3 characters a token.
        // (Short of room, a result still gets a fair share: the next turn starts over in short to make room for it.)
        let room = Int(Double(contextLimit) * Self.capCharsPerToken * 0.25)
        // (a GGUF model makes room too: older results are cut short, the question stays; see TurnRoom)
        let budget = max((contextLimit - contextUsed - 1200) * 3, room)
        Task {
            var outcome: AgentTools.Outcome
            if step >= AgentTools.maxSteps {
                toolsOver = true
                outcome = AgentTools.Outcome(summary: "Limit reached", detail: "",
                                             response: "That's \(AgentTools.maxSteps) tool calls: don't call more, write your final answer now.", source: nil)
            } else if let done = doneCalls[call.name + " " + row.args], !call.name.isEmpty {
                // the very same call again (a small model writing the same PDF three times): not run, and once is enough
                toolsOver = true
                overWhy = "Stopped: the model kept repeating a step that had already worked (it's done, above)."
                outcome = AgentTools.Outcome(summary: "Already done", detail: done.detail,
                                             response: "That exact call already ran: " + done.response + "\nDon't call it again. Answer the user now.", source: nil)
            } else {
                outcome = call.name == "classify" ? await classifyHere(call, row: rowIndex, flag: flag) : await AgentTools.run(call, budget: budget)
                if outcome.summary == "Context full" {
                    // said once already: the tools are over
                    if lastFailedCall == "context full" { toolsOver = true }
                    lastFailedCall = "context full"
                } else if outcome.summary != "Error" {
                    doneCalls[call.name + " " + row.args] = outcome
                    if call.name == "write" || call.name == "edit" {
                        let path = AgentFiles.pathArg(call.arguments).lowercased()
                        writtenPaths[path, default: 0] += 1
                        if writtenPaths[path, default: 0] > 1 {
                            outcome.response += "\n\(AgentFiles.pathArg(call.arguments)) is written: it's done. Don't write it again; answer the user now."
                        }
                        if writtenPaths[path, default: 0] > 2 {
                            toolsOver = true
                            overWhy = "Stopped: the model kept rewriting \(AgentFiles.pathArg(call.arguments)) (the latest is above)."
                        }
                    }
                }
                // The same call failing the same way again: it won't work a third time.
                // (an unreadable call is the same failure whatever its text: two in a row are enough)
                let key = call.name.isEmpty ? "unreadable " + (call.arguments["tool"] as? String ?? "") : call.name + " " + (row.args)
                if outcome.summary == "Context full" || outcome.summary == "Already done" {
                } else if outcome.summary == "Error" {
                    if key == lastFailedCall {
                        toolsOver = true
                        outcome = AgentTools.Outcome(summary: outcome.summary, detail: outcome.detail,
                                                     response: outcome.response + "\nThat's the same call failing again. Don't call any more tools: answer the user now, or ask them what they meant.", source: nil)
                    }
                    lastFailedCall = key
                } else {
                    lastFailedCall = ""
                }
            }
            guard rowIndex < messages.count else { return }
            messages[rowIndex].running = false
            messages[rowIndex].detail = outcome.detail
            messages[rowIndex].summary = outcome.summary
            messages[rowIndex].detail = outcome.detail
            if let s = outcome.source, !agentSources.contains(s) { agentSources.append(s) }
            EventLog.add("tool \(call.name) step \(step + 1): \(outcome.summary)")
            if flag.isStopped, pausedForBackground {
                // the tool ran; the model reads its result when the app is back
                pausedForBackground = false
                stopFlag = nil
                phase = .ready
                AnswerBackground.shared.ended()
                messages.append(ChatMessage(role: .assistant, text: ""))
                let next = messages.count - 1
                let response = outcome.response
                resume = { [weak self] in
                    self?.runTurn(prompt: "<tool_response>\n" + response + "\n</tool_response>", reuse: next, step: step + 1)
                }
                persist()
                return
            }
            if flag.isStopped {
                AnswerBackground.shared.ended()
                stopFlag = nil
                phase = .ready
                typingLabel = Self.readingLabel
                status = "stopped"
                messages.append(ChatMessage(role: .note, text: "Stopped."))
                onAssistantDone?()
                persist()
                return
            }
            // what you sent into the reply meanwhile: the model reads it with the tool's result
            var said = ""
            if !steering.isEmpty {
                for text in steering { messages.append(ChatMessage(role: .user, text: text)) }
                said = "\n\n(The user, while you work: " + steering.joined(separator: " / ") + ")"
                steering = []
            }
            messages.append(ChatMessage(role: .assistant, text: ""))
            typingLabel = "Thinking"
            runTurn(prompt: "<tool_response>\n" + outcome.response + "\n</tool_response>" + said, reuse: messages.count - 1,
                    flag: flag, step: step + 1)
        }
    }

    /// Stops the running answer. Returns false when the tap was ignored: the Stop button takes the place of the
    /// send arrow the moment a turn starts, so the second tap of a double tap would otherwise cut the answer off
    /// at its first word.
    @discardableResult
    func stop() -> Bool {
        if remote != nil { return remoteStop() }
        // a question the model waits on goes with the reply
        LocalQuestions.shared.dropAll()
        guard let flag = stopFlag else { return false }
        let age = Date().timeIntervalSince(turnStartedAt)
        guard age > 1.0 else {
            EventLog.add(String(format: "stop tap ignored %.2f s after turn start", age))
            return false
        }
        flag.isStopped = true
        EventLog.add(String(format: "stop tapped %.1f s after turn start", age))
        return true
    }

    /// The app is leaving the screen: an answer being written pauses (unless iOS lets it go on in the background).
    func appLeaving() {
        guard phase == .generating, stopFlag != nil, !AnswerBackground.shared.continuing else { return }
        pauseForBackground()
    }

    private func pauseForBackground() {
        guard let flag = stopFlag, !flag.isStopped else { return }
        pausedForBackground = true
        flag.isStopped = true
    }

    /// Back on screen: a paused answer goes on.
    func appBack() {
        guard let r = resume, phase == .ready, peek == nil else { return }
        resume = nil
        EventLog.add("back on screen: the answer goes on")
        r()
    }

    /// Starts a Nobody chat: from the welcome screen, on an empty chat.
    func startNobody() {
        guard !nobody, messages.isEmpty, peek == nil, phase != .generating else { return }
        nobody = true
        AgentContext.freeze()
    }

    /// Ends the Nobody chat: it's gone for good (an answer still being written is stopped first). Then `next`.
    func endNobody(then next: @escaping () -> Void = {}) {
        guard nobody else { next(); return }
        if phase == .generating {
            // stopped now, or (between two turns) as the next one starts; it ends when the answer has stopped
            afterNobody = next
            resume = nil
            stopFlag?.isStopped = true
            return
        }
        finishNobody()
        next()
    }

    private func finishNobody() {
        nobody = false
        resume = nil
        pausedForBackground = false
        newChat()
    }

    func newChat() {
        steering = []
        queued = []
        if remote != nil { remoteNew(); return }
        // not while a reply is written: it would be saved as another chat
        guard phase != .generating else { return }
        if nobody { nobody = false }
        resume = nil
        AgentContext.freeze()
        closePeek()
        chatID = nil
        toolsSent = false
        pendingRestore = nil
        pendingTranscript = nil
        guard phase == .ready, let eng = engine else {
            if phase != .generating { messages = [] }
            return
        }
        messages = []
        contextUsed = 0
        queue.async {
            do {
                try eng.reset()
                self.primeLater(eng)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    func greedyCheck() {
        guard gguf == nil, phase == .ready || phase.isFailure || phase == .idle else { return }
        let family = selectedModel
        guard let dir = ModelDiscovery.directory(for: family) else { return }
        checking = true
        checkMatched = false
        checkLines = ["running \(family.displayName) greedy check..."]

        let old = engine
        engine = nil
        phase = .loading
        let effectiveCache = EngineMemory.effectiveCacheMB(for: family, requestedMB: cacheMB)
        let config = EngineConfig(modelDir: dir, contextTokens: Self.contextTokens, cacheMB: effectiveCache)

        queue.async {
            old?.close()
            let checker = EngineFactory.make(family)
            let result = checker.greedyCheck(config: config)
            print(result.lines.joined(separator: "\n"))
            DispatchQueue.main.async {
                self.checkLines = result.lines
                self.checkMatched = result.matched
                self.checking = false
                // the check used the engine: a new, empty chat (the one before stays saved as it was)
                self.messages = []
                self.chatID = nil
                self.resume = nil
                self.pendingRestore = nil
                self.pendingTranscript = nil
                self.toolsSent = false
                if self.nobody { self.nobody = false }
                self.phase = .idle
                self.load()
            }
        }
    }
}

/// The reply so far, on the engine's queue (to see a tool call finish).
final class ReplyBox: @unchecked Sendable {
    var text = ""
}

/// The pieces a model writes, held for the screen: the first goes at once, then whatever came in the last 50 ms.
/// Used from the engine's queue only.
final class UIBatch: @unchecked Sendable {
    private var text = ""
    private var last = Date.distantPast

    /// What should reach the screen now, if anything.
    func add(_ piece: String) -> String? {
        text += piece
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.05 else { return nil }
        last = now
        defer { text = "" }
        return text
    }

    /// What's still held, at the end of the reply.
    func rest() -> String? {
        defer { text = "" }
        return text.isEmpty ? nil : text
    }
}

extension ChatSession {
    /// classify on the phone's model: each batch on a fresh context, then the chat's start is processed again and
    /// the answer goes on from the question in short (carryOver), like after a full context.
    fileprivate func classifyHere(_ call: AgentTools.Call, row: Int, flag: StopFlag) async -> AgentTools.Outcome {
        let job: Classify.Job
        do { job = try Classify.job(call.arguments) } catch {
            let why = (error as? Classify.Failure)?.message ?? (error as? AgentFiles.Failure)?.message ?? error.localizedDescription
            return AgentTools.Outcome(summary: "Error", detail: why, response: "Error: " + why, source: nil)
        }
        guard let eng = engine else {
            return AgentTools.Outcome(summary: "Error", detail: "no model", response: "Error: the model isn't loaded", source: nil)
        }
        carryNext = true
        contextUsed = 0
        toolsSent = false
        let starts = Array(stride(from: 0, to: job.items.count, by: Classify.batch))
        let (picked, failed): ([[String]], Int) = await withCheckedContinuation { done in
            queue.async {
                #if canImport(llama)
                let thinking = (eng as? LlamaEngine)?.thinking ?? false
                (eng as? LlamaEngine)?.thinking = false
                #endif
                var picked: [[String]] = [], failed = 0
                for (n, start) in starts.enumerated() {
                    let count = min(Classify.batch, job.items.count - start)
                    if flag.isStopped { picked += Array(repeating: ["?"], count: count); continue }
                    DispatchQueue.main.async {
                        guard row < self.messages.count else { return }
                        self.messages[row].summary = "batch \(n + 1) of \(starts.count)"
                    }
                    var got: [[String]]?
                    for _ in 0..<2 where got == nil {          // a list that came out wrong: once more
                        try? eng.reset()
                        var out = ""
                        _ = eng.generate(prompt: Classify.prompt(job, from: start), maxTokens: 40 + count * (job.multi ? 24 : 12), temperature: 0) { piece in
                            out += piece
                            return flag.isStopped
                        }
                        got = Classify.parse(ReplyText.visible(out), count: count, job)
                    }
                    if got == nil { failed += 1 }
                    picked += got ?? Array(repeating: ["?"], count: count)
                }
                #if canImport(llama)
                (eng as? LlamaEngine)?.thinking = thinking
                #endif
                try? eng.reset()
                _ = eng.prime()
                done.resume(returning: (picked, failed))
            }
        }
        let r = Classify.report(job, picked, failed: failed)
        return AgentTools.Outcome(summary: r.summary, detail: r.response, response: r.response, source: nil)
    }
}
