import SwiftUI

// The parts of nanocode's messages (its iOS app's Chat/MessageViews.swift, the page's .msg-footer, .thread and .node),
// for nanolocal's chat: the actions under each message, the box to edit one, and the tool calls as a thread.

/// What a message's buttons do (the chat session's actions, by message).
struct MessageActions {
    var resend: (UUID, String?) -> Void = { _, _ in }
    var regenerate: (UUID) -> Void = { _ in }
    var delete: (UUID) -> Void = { _ in }
    var editReply: (UUID, String) -> Void = { _, _ in }
    var ask: (String) -> Void = { _ in }
    var fork: (UUID) -> Void = { _ in }
    /// Not in a Nobody chat: a fork would be saved.
    var canFork = true
    var menu: (MenuRequest) -> Void = { _ in }
    /// Only while nothing is running.
    var enabled = true
}

/// The actions under a reply, in the page's order; the ones used most recently come first (RECENT_ACTIONS).
enum ReplyAction: String, CaseIterable {
    case copy, edit, regen, shorten, explain, fork, delete

    static let shortenPrompt = "Rewrite your last response to be shorter and more concise. Keep the key information but cut the fluff."
    static let explainPrompt = "Explain your last response in simpler terms. Use plain language and short sentences."
    private static let key = "nanolocal.recentActions"

    var title: String {
        switch self {
        case .copy: "Copy message"
        case .edit: "Edit"
        case .regen: "Regenerate from here"
        case .shorten: "Rewrite shorter"
        case .explain: "Explain simpler"
        case .fork: "Fork conversation"
        case .delete: "Delete message"
        }
    }
    var icon: String? {
        switch self {
        case .copy: "copy"
        case .edit: "pencil"
        case .regen: nil
        case .shorten: "scissors"
        case .explain: "help"
        case .fork: "fork"
        case .delete: "trash"
        }
    }

    static func order() -> [ReplyAction] {
        let recent = (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(ReplyAction.init(rawValue:))
        let order = recent.isEmpty ? [.copy, .regen, .shorten] : recent
        let all = ReplyAction.allCases
        return all.sorted { a, b in
            let ai = order.firstIndex(of: a), bi = order.firstIndex(of: b)
            switch (ai, bi) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return all.firstIndex(of: a)! < all.firstIndex(of: b)!
            }
        }
    }

    static func used(_ a: ReplyAction) {
        let now = order().filter { $0 != a }
        UserDefaults.standard.set(Array(([a] + now).prefix(7)).map(\.rawValue), forKey: key)
    }
}

/// .msg.user .msg-footer: Edit, Delete, Resend, Copy, at the right.
struct UserFooter: View {
    @Environment(ThemeStore.self) private var theme
    let id: UUID
    let text: String
    let actions: MessageActions
    let edit: () -> Void
    @State private var copied = false

    var body: some View {
        let p = theme.palette
        HStack(spacing: 4) {
            if actions.enabled {
                btn(edit) { Icon("pencil", size: 13, color: p.colorMutedAlt.color) }
                btn({ actions.delete(id) }) { Icon("trash", size: 13, color: p.colorMutedAlt.color) }
                btn({ actions.resend(id, nil) }) { Icon(def: IconData.resend, size: 13, color: p.colorMutedAlt.color).offset(y: 1) }
            }
            btn({
                UIPasteboard.general.string = text
                copied = true
                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
            }) {
                Icon(copied ? "check" : "copy", size: 13, color: (copied ? p.colorSuccess : p.colorMutedAlt).color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 6)
    }

    private func btn<L: View>(_ action: @escaping () -> Void, @ViewBuilder _ label: () -> L) -> some View {
        Button(action: action) { label().padding(.horizontal, 6).padding(.vertical, 2).opacity(0.7).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }
}

/// .msg-footer under a reply: the two most used actions and ··· for the rest (replyActions).
struct ReplyFooter: View {
    @Environment(ThemeStore.self) private var theme
    let id: UUID
    let answer: String
    let actions: MessageActions
    let edit: () -> Void
    @State private var copied = false

    var body: some View {
        let p = theme.palette
        let order = ReplyAction.order().filter { (actions.enabled || $0 == .copy) && ($0 != .fork || actions.canFork) }
        let shown = Array(order.prefix(2)), rest = Array(order.dropFirst(2))
        HStack(spacing: 4) {
            ForEach(shown, id: \.self) { a in button(a) }
            if !rest.isEmpty {
                Text("···").font(theme.rem(0.7)).tracking(0.5).foregroundStyle(p.colorMutedAlt.color).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay {
                        GeometryReader { g in
                            Color.clear.contentShape(Rectangle()).onTapGesture {
                                let r = g.frame(in: .global)
                                actions.menu(MenuRequest(items: rest.map { a in
                                    PopItem(label: a.title, danger: a == .delete, icon: a.icon, resendIcon: a == .regen) { run(a) }
                                }, point: CGPoint(x: r.minX, y: r.minY), above: true, overflow: true))
                            }
                        }
                    }
            }
        }
        .padding(.top, 6).padding(.leading, -6)
        .transition(.opacity.combined(with: .offset(y: 4)))
    }

    private func run(_ a: ReplyAction) {
        ReplyAction.used(a)
        switch a {
        case .copy:
            UIPasteboard.general.string = Markdown.plainText(answer)
            copied = true
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        case .edit: edit()
        case .regen: actions.regenerate(id)
        case .shorten: actions.ask(ReplyAction.shortenPrompt)
        case .explain: actions.ask(ReplyAction.explainPrompt)
        case .fork: actions.fork(id)
        case .delete: actions.delete(id)
        }
    }

    /// .footer-copy-btn (copy: a 13px icon at .7) and .msg-action-btn (1.1rem glyphs, the resend arrows, a 14px trash)
    @ViewBuilder private func button(_ a: ReplyAction) -> some View {
        let p = theme.palette
        Button { run(a) } label: {
            Group {
                if a == .copy { Icon(copied ? "check" : "copy", size: 13, color: (copied ? p.colorSuccess : p.colorMutedAlt).color).opacity(copied ? 1 : 0.7) }
                else if a == .regen { Icon(def: IconData.resend, size: 13, color: p.colorMutedAlt.color).offset(y: 1) }
                else if a == .delete { Icon("trash", size: 14, color: p.colorMutedAlt.color).offset(y: 1) }
                else if let i = a.icon { Icon(def: LocalIcons.named(i), size: 14, color: p.colorMutedAlt.color).offset(y: 1) }
            }
            .padding(.horizontal, 6).padding(.vertical, 2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// .edit-box: a textarea in the bubble with Cancel and Send/Save.
struct LocalEditBox: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var text: String
    let hint: String
    let action: String
    var tall = false
    let done: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $text, axis: .vertical)
                .font(theme.font(13)).foregroundStyle(p.fg.color).tint(p.red.color)
                .lineLimit(tall ? 6 : 2, reservesSpace: true)
                .padding(8)
                .box(p.bg.color, border: p.red.alpha(0.5).color, radius: 8)
                .focused($focused)
            HStack(spacing: 8) {
                Text(hint).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.45).color).lineLimit(2)
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).buttonStyle(PageButtonStyle(radius: 6, height: 26, fontSize: 12))
                Button(action, action: done).buttonStyle(PageButtonStyle(radius: 6, height: 26, fontSize: 12, primary: true))
            }
        }
        .frame(minWidth: 240)
        .onAppear { focused = true }
    }
}

// MARK: - Tool calls: the thread (nanocode's .thread and .node)

/// How tool calls look: nanocode's thread (the default), or the compact rows nanolocal had first (Settings).
enum ToolLook {
    static let key = "nanolocal.toolLook"
    static var compact: Bool { UserDefaults.standard.string(forKey: key) == "compact" }
    /// The detail levels: nanocode's thread, one line per step, or the answers only (what the steps made still shows).
    static let levels = [("nanocode", "Every step"), ("compact", "One line each"), ("answers", "Answers only")]
}

/// .thread: a line in red 18% down the left, a dot per tool call; a spark runs along it while a tool works.
struct ToolThread: View {
    @Environment(ThemeStore.self) private var theme
    let steps: [ChatMessage]
    let maxWidth: CGFloat
    var hasTop = false
    var hasBottom = false
    var body: some View {
        let p = theme.palette
        let streaming = steps.contains { $0.running }
        VStack(alignment: .leading, spacing: 2) {
            ForEach(steps) { ToolNodeRow(step: $0) }
        }
        // phone: .thread { margin-left: 16px; padding: 4px 0 4px 18px; max-width: min(92%, --b-max - 16px) }
        .padding(.vertical, 4).padding(.leading, 18)
        .frame(maxWidth: max(0, maxWidth - 16), alignment: .leading)
        .background(alignment: .topLeading) {
            GeometryReader { g in
                ThreadLine(height: g.size.height, hasTop: hasTop, hasBottom: hasBottom, streaming: streaming, color: p.red)
            }
        }
        .padding(.leading, 16).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// .thread::before (the 2px line at left 5px, 14px in from each end, or reaching the message above (-6.5px) and
/// below (-5px)) and .thread::after (the synapse: a 4px glowing dot running down it while a tool works).
struct ThreadLine: View {
    let height: CGFloat
    let hasTop: Bool
    let hasBottom: Bool
    let streaming: Bool
    let color: RGB

    var body: some View {
        let top: CGFloat = hasTop ? -6.5 : 14
        let bottom: CGFloat = hasBottom ? height + 5 : height - 14
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 1).fill(color.alpha(0.18).color)
                .frame(width: 2, height: max(0, bottom - top))
                .offset(x: 5, y: top)
            if streaming {
                TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8
                    let (y, o) = synapse(t)
                    Circle().fill(color.color).frame(width: 4, height: 4)
                        .shadow(color: color.alpha(0.5).color, radius: 2)
                        .offset(x: 4, y: y)
                        .opacity(o)
                }
            }
        }
        .frame(width: 10, height: height, alignment: .topLeading)
    }

    private func synapse(_ t: Double) -> (CGFloat, Double) {
        func ease(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
        func seg(_ t: Double, _ a: Double, _ b: Double, _ va: Double, _ vb: Double) -> Double { va + (vb - va) * ease((t - a) / (b - a)) }
        let start: Double = hasTop ? 0 : 14
        let h = Double(height)
        if hasBottom {
            let y = seg(t, 0, 1, start, h)
            let o = t < 0.05 ? seg(t, 0, 0.05, 0, 0.5) : t < 0.85 ? seg(t, 0.05, 0.85, 0.5, 0.35) : seg(t, 0.85, 1, 0.35, 0)
            return (CGFloat(y), o)
        }
        let end = h - 20
        let y = t < 0.7 ? seg(t, 0, 0.7, start, end) : end
        let o = t < 0.05 ? seg(t, 0, 0.05, 0, 0.5) : t < 0.7 ? seg(t, 0.05, 0.7, 0.5, 0.35) : seg(t, 0.7, 1, 0.35, 0)
        return (CGFloat(y), o)
    }
}

/// .node-dot: 8px, the theme's red inside a 2px ring of the page's background; while the tool runs a halo breathes.
struct NodeDot: View {
    let running: Bool
    let failed: Bool
    let p: Palette
    var body: some View {
        ZStack {
            if running {
                TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.5) / 1.5
                    let k = 0.5 - 0.5 * cos(2 * .pi * t)
                    Circle().fill(p.red.alpha(0.2 - 0.1 * k).color).frame(width: 8 + 2 * (2 + 3 * k), height: 8 + 2 * (2 + 3 * k))
                }
            }
            Circle().fill(p.bg.color).frame(width: 8, height: 8)
            Circle().fill((failed ? p.colorError : p.red).color).frame(width: 4, height: 4)
        }
        .frame(width: 8, height: 8)
    }
}

private let localToolIcons = ["document": "note", "canvas": "palette", "widget": "grid", "app": "box", "ask_user": "help", "web_search": "globe", "read_page": "globe", "notes": "note", "read": "file", "write": "file", "edit": "pencil", "remember": "brain", "map": "globe", "calculate": "term", "calendar": "clock", "reminders": "checklist", "contacts": "notebook", "clipboard": "copy", "timer": "bell", "schedule": "clock", "skill": "puzzle", "save_skill": "puzzle", "email_list": "mail", "email_search": "mail", "email_read": "mail", "email_folders": "mail", "email_draft": "mail", "email_send": "send", "email_tag": "mail"]

/// .node: ✓ (or the spinning ring), the tool's icon, its NAME, what it was given, running/done/failed, the time while
/// it runs, ▸; tapped: the arguments, and the Output (closed until tapped).
struct ToolNodeRow: View {
    @Environment(ThemeStore.self) private var theme
    let step: ChatMessage
    @State private var open = false

    private var failed: Bool { step.summary == "Error" }
    private var args: [String: Any] {
        (step.args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    }

    var body: some View {
        let p = theme.palette
        let accent = failed ? p.colorError : p.red
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: { head(p, accent) }
                .buttonStyle(.plain)
                .overlay(alignment: .topLeading) { NodeDot(running: step.running, failed: failed, p: p).offset(x: -16, y: 5) }
            if open {
                content(p).padding(.top, 4).padding(.bottom, 2).transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .padding(.vertical, 5)
    }

    private var preview: String {
        let a = args
        let v = a["query"] ?? a["url"] ?? a["note"] ?? a["title"] ?? a["action"] ?? ""
        let s = String(describing: v)
        if step.tool == "notes", let action = a["action"] as? String { return action + (s == action ? "" : " · " + s) }
        return String(s.split(separator: "\n", omittingEmptySubsequences: false).first ?? "").prefix(140).description
    }

    private func head(_ p: Palette, _ accent: RGB) -> some View {
        let fs: CGFloat = 16 * 0.85
        return HStack(spacing: 8) {
            ZStack {
                if step.running { Ring(color: p.red.color).frame(width: 10, height: 10) }
                else { Icon("check", size: 10, color: accent.color, strokeWidth: 2.5) }
            }
            .frame(width: 12)
            Icon(localToolIcons[step.tool] ?? "tools", size: 12, color: p.fg.alpha(0.64).color).opacity(0.85).frame(width: 14)
            Text((step.tool.isEmpty ? "tool" : step.tool).uppercased()).font(theme.font(fs * 0.9, .semibold)).tracking(0.3)
                .foregroundStyle(accent.color).lineLimit(1).fixedSize()
            Text(preview).font(theme.font(fs)).foregroundStyle(p.fg.alpha(0.5).color).lineLimit(1).truncationMode(.tail)
                .layoutPriority(-1)
            Text(step.running ? "running" : failed ? "failed" : "done")
                .font(theme.font(fs * 0.85)).foregroundStyle(p.fg.alpha(0.35).color).fixedSize()
            if step.running {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let s = max(0, Int(ctx.date.timeIntervalSince(step.started)))
                    Text(s < 60 ? String(format: "0:%02d", s) : "\(s / 60):" + String(format: "%02d", s % 60))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(p.red.color)
                        .padding(.leading, 4).padding(.trailing, 6)
                }
            }
            Triangle().fill(p.fg.alpha(0.7).color).frame(width: 6, height: 8).rotationEffect(.degrees(open ? 90 : 0)).opacity(0.4)
                .frame(width: 12, height: 12)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func content(_ p: Palette) -> some View {
        let fs: CGFloat = 16 * 0.78
        let a = args
        let rows: [(String, String)] = a.keys.sorted().map { k in
            let v = a[k]!
            if let b = v as? Bool, CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID() { return (k, b ? "yes" : "no") }
            return (k, "\(v)")
        }
        VStack(alignment: .leading, spacing: 6) {
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.0) { k, v in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(k.replacingOccurrences(of: "_", with: " ")).foregroundStyle(p.fg.alpha(0.55).color)
                                .frame(minWidth: fs * 4.2, alignment: .leading).fixedSize()
                            Text(v).foregroundStyle(p.fg.color).textSelection(.enabled)
                        }
                        .font(theme.font(fs)).padding(.vertical, 3)
                    }
                }
                .padding(.vertical, 4).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                .box(p.fg.alpha(0.05).color, border: p.border.color, radius: 6)
            }
            if !step.running {
                OutputBox(output: step.detail.isEmpty ? step.summary : step.detail, error: failed)
            }
        }
    }
}

/// .node-output: "Output" summary in red on red 10%, then the text on --hl-bg (closed until tapped).
struct OutputBox: View {
    @Environment(ThemeStore.self) private var theme
    let output: String
    let error: Bool
    @State private var open = false
    var body: some View {
        let p = theme.palette, c = error ? p.colorError : p.red, fs: CGFloat = 16 * 0.78
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack {
                    Text("Output").font(theme.font(fs, .medium)).foregroundStyle(c.color)
                    Spacer()
                    Triangle().fill(c.color).frame(width: 5, height: 7).rotationEffect(.degrees(open ? 90 : 0)).opacity(0.6)
                }
                .padding(.vertical, 6).padding(.horizontal, 10).background(c.alpha(0.1).color).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ScrollView {
                    Text(output.isEmpty ? " " : output).font(theme.font(fs, mono: true)).foregroundStyle(p.hlFg.color).lineSpacing(fs * 0.5)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).padding(.horizontal, 14).textSelection(.enabled)
                }
                .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
                .background(p.hlBg.color).opacity(0.85)
            }
        }
        .background(c.alpha(0.05).color)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(c.alpha(error ? 0.35 : 0.2).color))
        .padding(.top, 8).padding(.bottom, 12)
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath() } }
}

/// .ring: 10px, a 2px border at 30% with its top quarter in full color, spinning once a second.
struct Ring: View {
    let color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let turn = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            ZStack {
                Circle().inset(by: 1).stroke(color.opacity(0.3), lineWidth: 2)
                Circle().inset(by: 1).trim(from: 0.625, to: 0.875).stroke(color, lineWidth: 2)
            }
            .rotationEffect(.degrees(turn * 360))
        }
    }
}

// MARK: - The model menu

/// The models on this iPhone, under the model's name at the top: each with its mark, name and what it is, the one in
/// use checked; then getting more. A .pop panel, as nanocode's model menu.
struct ModelMenu: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    let close: () -> Void
    let models: () -> Void
    let search: () -> Void
    let cookbook: () -> Void
    let servers: () -> Void
    @ObservedObject private var connections = Connections.shared
    @State private var shown = false

    var body: some View {
        let p = theme.palette
        ZStack(alignment: .top) {
            Color.black.opacity(0.001).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 0) {
                Text("ON THIS IPHONE").font(theme.font(10, .semibold)).tracking(0.6).foregroundStyle(p.fg.alpha(0.45).color)
                    .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(chat.ggufModels, id: \.path) { m in
                            row(name: m.displayName, detail: m.subtitle, on: !chat.onServer && m == chat.gguf) { chat.switchModel(to: m) }
                        }
                        ForEach(ModelFamily.offered.filter { chat.availableModels.contains($0) }, id: \.self) { f in
                            row(name: f.displayName, detail: f.specSubtitle + " · TensorFold",
                                on: !chat.onServer && chat.gguf == nil && f == chat.selectedModel) {
                                chat.switchModel(to: f)
                            }
                        }
                        if chat.ggufModels.isEmpty && chat.availableModels.isEmpty {
                            Text("No model yet").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(maxHeight: 330)
                .fixedSize(horizontal: false, vertical: true)
                // nanocode servers: a chat on one uses its model, tools and chats
                if !connections.servers.isEmpty {
                    Text("NANOCODE SERVERS").font(theme.font(10, .semibold)).tracking(0.6).foregroundStyle(p.fg.alpha(0.45).color)
                        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
                    VStack(spacing: 2) {
                        ForEach(connections.servers) { s in
                            let down = connections.down.contains(s.id)
                            row(name: s.name, detail: s.shortAddress + " · " + connections.role(s.id).role + (down ? " · can't reach it" : ""),
                                on: chat.remote?.server == s.id, icon: "plug") { chat.useServer(s.id) }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                Rectangle().fill(p.border.color).frame(height: 1).padding(.vertical, 4)
                action("book", "Cookbook: models that fit", cookbook)
                action("search", "Find a model on Hugging Face", search)
                action("download", "Models & downloads", models)
                action("plug", connections.servers.isEmpty ? "Use a nanocode server…" : "Servers…", servers)
                    .padding(.bottom, 4)
            }
            .frame(width: min(UIScreen.main.bounds.width - 32, 340))
            .background { PanelBackground(radius: 12) }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.border.color))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            .padding(.top, 44)
            .scaleEffect(shown ? 1 : 0.96, anchor: .top).opacity(shown ? 1 : 0)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.16)) { shown = true } }
    }

    private func row(name: String, detail: String, on: Bool, icon: String? = nil, _ pick: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button { if !on { pick() }; close() } label: {
            HStack(spacing: 10) {
                Icon(def: icon.map { Icons.named($0) } ?? Icons.provider(for: name) ?? Icons.provider(for: "qwen") ?? Icons.named("cpu"), size: 16,
                     color: (on ? p.red : p.fg.alpha(0.6)).color)
                    .frame(width: 30, height: 30)
                    .background((on ? p.red.alpha(0.12) : p.fg.alpha(0.05)).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(theme.font(13, .semibold)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if on { Icon("check", size: 13, color: p.red.color, strokeWidth: 2.5) }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background((on ? p.red.alpha(0.07) : .init(hex: "#000000").alpha(0)).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 8))
        .disabled(chat.phase == .generating || chat.phase == .loading)
    }

    private func action(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button { close(); run() } label: {
            HStack(spacing: 10) {
                Icon(icon, size: 14, color: p.red.color, strokeWidth: 2).frame(width: 30)
                Text(label).font(theme.font(12.5)).foregroundStyle(p.fg.alpha(0.85).color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 8))
        .padding(.horizontal, 4)
    }
}
