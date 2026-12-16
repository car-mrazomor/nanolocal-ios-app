import SwiftUI

/// What the model remembers about you (nanocode's `remember`): short facts kept on the phone and given to the model
/// at the start of every chat. On by default; Settings → Memory shows them all, to change or delete.
@MainActor @Observable
final class Memory {
    static let shared = Memory()

    struct Fact: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var text: String
        var date = Date()

        init(text: String) { self.text = text }
        /// A fact saved without its id or date still loads.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
            date = (try? c.decodeIfPresent(Date.self, forKey: .date)) ?? Date()
        }
    }

    private(set) var facts: [Fact] = [] { didSet { Self.copy.set(facts) } }
    /// The same facts, readable from the model's thread.
    nonisolated static let copy = Locked<[Fact]>([])

    /// forget: true, or as a small model may write it ("true", 1, "yes").
    nonisolated static func isForget(_ a: [String: Any]) -> Bool {
        a["forget"] as? Bool ?? ["true", "1", "yes"].contains("\(a["forget"] ?? "")".lowercased())
    }

    /// Most it gives the model: the newest facts, up to this many characters.
    nonisolated static let promptChars = 1800

    nonisolated static let schema = ToolSchema.make("remember", "Save a lasting fact about the user, known in every later chat; forget: true removes one.",
        [("fact", "string", "one short sentence"), ("forget", "boolean", "")], required: ["fact"])

    nonisolated static let rules = "- When the user tells you something lasting about themselves (name, family, work, likes, plans) or asks you to remember something, save it with remember (never passwords or card numbers).\n"

    private static var file: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("memory.json")
    }

    private init() {
        if let d = try? Data(contentsOf: Self.file), let list = try? JSONDecoder().decode([Fact].self, from: d) { facts = list }
        Self.copy.set(facts)
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(facts) { try? d.write(to: Self.file, options: .atomic) }
    }

    @discardableResult
    func add(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if facts.contains(where: { Self.same($0.text, t) }) { return false }
        facts.append(Fact(text: String(t.prefix(300))))
        persist()
        return true
    }

    func update(_ id: String, _ text: String) {
        guard let i = facts.firstIndex(where: { $0.id == id }) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { facts.remove(at: i) } else { facts[i].text = String(t.prefix(300)) }
        persist()
    }

    func remove(_ id: String) {
        facts.removeAll { $0.id == id }
        persist()
    }

    func clear() {
        facts = []
        persist()
    }

    /// The fact most like this text (to forget it): the same words, or most of them.
    func closest(_ text: String) -> Fact? {
        let words = Self.words(text)
        guard !words.isEmpty else { return nil }
        let scored = facts.map { f -> (Fact, Double) in
            let w = Self.words(f.text)
            let shared = Double(words.intersection(w).count)
            return (f, shared / Double(max(words.count, 1)))
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 0.5 else { return nil }
        return best.0
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 })
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) == b.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    // MARK: For the model

    static let enabledKey = "nc.memory"
    nonisolated static var enabled: Bool { ToolGroup.memory.on }

    /// The facts for the prompt (newest last), when memory is on.
    nonisolated static func promptText() -> String {
        guard enabled else { return "" }
        if Thread.isMainThread { _ = MainActor.assumeIsolated { shared } }     // loaded from disk the first time
        let facts = copy.get()
        guard !facts.isEmpty else { return "" }
        var lines: [String] = []
        var used = 0
        for f in facts.reversed() {
            let l = "- " + f.text
            if used + l.count > promptChars { break }
            lines.insert(l, at: 0)
            used += l.count + 1
        }
        return "\nWhat you remember about the user (from earlier chats; use it when it helps, don't recite it):\n" + lines.joined(separator: "\n") + "\n"
    }

    func run(_ a: [String: Any]) -> (String, String) {
        let fact = ((a["fact"] ?? a["text"] ?? a["content"] ?? a["memory"]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty else { return ("Error", "Error: give the fact to remember") }
        // forget: true, or as a small model may write it ("true", 1, "yes")
        let forget = Self.isForget(a)
        if forget {
            guard let f = closest(fact) else { return ("Not found", "nothing like that is remembered") }
            remove(f.id)
            return ("Forgot", "forgot: \(f.text)")
        }
        return add(fact) ? ("Remembered", "remembered: \(fact)") : ("Known", "already remembered")
    }
}

/// Settings → Memory: everything remembered, newest first; add, change (tap), delete; clear all.
struct MemoryWindow: View {
    @Environment(ThemeStore.self) private var theme
    var memory = Memory.shared
    @State private var new = ""
    @State private var editing: String?
    @State private var draft = ""
    @State private var confirmClear = false
    @FocusState private var focus: Field?
    private enum Field { case new, edit }
    @State private var on = ToolGroup.memory.on

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            Button { on.toggle(); ToolGroup.memory.on = on; AgentContext.freeze() } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remember things about me").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                        Text("The model saves short facts you tell it (your name, family, work, what you like) and knows them in every chat. They stay on this iPhone.")
                            .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MiniSwitch(on: on)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 6) {
                TextField("", text: $new, prompt: Text("Add something to remember").foregroundColor(p.faint.color)).focused($focus, equals: .new)
                    .font(theme.ui(13)).foregroundStyle(p.fg.color).submitLabel(.done).onSubmit(add)
                    .padding(.horizontal, 10).frame(height: 34).box(p.panel.color, border: p.border.color, radius: 8)
                Button("Add", action: add).buttonStyle(PageButtonStyle(radius: 6, height: 34, fontSize: 13, primary: true))
                    .disabled(new.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if memory.facts.isEmpty {
                Text("Nothing remembered yet. Tell the model about yourself, or say \"remember that…\".")
                    .font(theme.font(12)).foregroundStyle(p.fg.alpha(0.55).color).padding(.vertical, 14)
            } else {
                let list = memory.facts.reversed()
                Group {
                    if list.count <= 7 {
                        VStack(spacing: 6) { ForEach(Array(list)) { row($0) } }
                    } else {
                        ScrollView { VStack(spacing: 6) { ForEach(Array(list)) { row($0) } } }.frame(height: 420)
                    }
                }
                HStack {
                    Text("\(memory.facts.count) thing\(memory.facts.count == 1 ? "" : "s") remembered").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                    Spacer()
                    Button("Forget everything") { confirmClear = true }.buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12, danger: true))
                }
            }
        }
        .confirmationDialog("Forget everything the model remembers about you?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Forget everything", role: .destructive) { memory.clear(); AgentContext.freeze() }
        }
    }

    private func row(_ f: Memory.Fact) -> some View {
        let p = theme.palette
        return HStack(alignment: .top, spacing: 8) {
            if editing == f.id {
                TextField("", text: $draft, axis: .vertical).focused($focus, equals: .edit).font(theme.ui(13)).foregroundStyle(p.fg.color)
                    .submitLabel(.done).onSubmit { save(f) }
                Button("Save") { save(f) }.buttonStyle(PageButtonStyle(radius: 6, height: 26, fontSize: 12, primary: true))
            } else {
                Button { editing = f.id; draft = f.text; focus = .edit } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.text).font(theme.ui(13)).foregroundStyle(p.fg.color).fixedSize(horizontal: false, vertical: true)
                        Text(f.date.formatted(date: .abbreviated, time: .omitted)).font(theme.ui(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { withAnimation(.easeOut(duration: 0.15)) { memory.remove(f.id) }; AgentContext.freeze() } label: {
                    Icon("trash", size: 13, color: p.fg.alpha(0.55).color).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).accessibilityLabel("Forget this")
            }
        }
        .padding(8).box(p.panel.color, border: p.border.color, radius: 8)
    }

    private func add() {
        if memory.add(new) { AgentContext.freeze() }
        new = ""
    }

    private func save(_ f: Memory.Fact) {
        memory.update(f.id, draft)
        editing = nil
        AgentContext.freeze()
    }
}

/// A value shared between threads.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}
