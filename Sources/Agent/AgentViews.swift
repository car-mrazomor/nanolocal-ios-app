import SwiftUI
import EventKit

/// Settings → Agent → Tools: a switch for each of the model's tools, and how much of its context their descriptions take.
struct ToolsWindow: View {
    @Environment(ThemeStore.self) private var theme
    let web: Bool
    let context: Int
    @State private var on: [ToolGroup: Bool] = Dictionary(uniqueKeysWithValues: ToolGroup.allCases.map { ($0, $0.on) })

    var body: some View {
        let p = theme.palette
        let tokens = AgentContext.toolTokens(web: web, compact: AgentContext.compact(context))
        VStack(alignment: .leading, spacing: 8) {
            Text("What the model can use. Each tool's description goes into every prompt: about \(tokens.formatted()) tokens of the model's \(context.formatted()) now. Turn off what you don't use to leave it more room, especially on small models.")
                .font(theme.font(11)).foregroundStyle(tokens > context / 2 ? p.colorWarning.color : p.fg.alpha(0.5).color)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(ToolGroup.allCases) { g in
                        Button {
                            g.on.toggle()
                            on[g] = g.on
                            AgentContext.freeze()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(g.title).font(theme.font(13.6)).foregroundStyle(p.fg.color)
                                    Text(g.hint).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                MiniSwitch(on: on[g] ?? true)
                            }
                            .padding(.vertical, 5).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 520)
        }
    }
}

/// Under a tool thread: what the model added to the phone (an event, a reminder, a timer, a scheduled task), with
/// Undo or Cancel.
struct ActionStepExtras: View {
    let steps: [ChatMessage]
    let maxWidth: CGFloat

    var body: some View {
        ForEach(steps.filter(ActionCard.wanted)) { ActionCard(step: $0, maxWidth: maxWidth) }
    }
}

struct ActionCard: View {
    @Environment(ThemeStore.self) private var theme
    let step: ChatMessage
    let maxWidth: CGFloat
    @State private var undone = false
    @State private var working = false

    static func wanted(_ s: ChatMessage) -> Bool {
        guard !s.running, s.summary != "Error", id(s) != nil else { return false }
        let a = args(s)
        switch s.tool {
        case "calendar", "reminders": return a["action"] as? String == "add"
        case "timer": return (a["action"] as? String ?? "set") == "set"
        case "schedule": return a["action"] as? String == "add"
        default: return false
        }
    }

    static func args(_ s: ChatMessage) -> [String: Any] {
        (s.args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    }

    /// The id the tool gave back ("… id: X").
    static func id(_ s: ChatMessage) -> String? {
        guard let r = s.detail.range(of: #"id: (\S+)\s*$"#, options: .regularExpression) else { return nil }
        return String(s.detail[r].dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var key: String { "nc.undone." + (Self.id(step) ?? "") }

    var body: some View {
        let p = theme.palette
        let a = Self.args(step)
        let (icon, title, open): (String, String, URL?) = {
            switch step.tool {
            case "calendar": return ("clock", "Added to Calendar", parseISO(a["from"] as? String ?? "").map { URL(string: "calshow:\(Int($0.timeIntervalSinceReferenceDate))")! })
            case "reminders": return ("checklist", "Added to Reminders", URL(string: "x-apple-reminderkit://"))
            case "timer": return ("bell", "Timer set", nil)
            default: return ("clock", "Scheduled", nil)
            }
        }()
        let what = step.detail.replacingOccurrences(of: #"\.?\s*id: \S+\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(added|set:|scheduled)\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        HStack(spacing: 10) {
            Icon(icon, size: 15, color: undone ? p.fg.alpha(0.4).color : p.red.color)
                .frame(width: 32, height: 32)
                .background(p.red.alpha(undone ? 0.04 : 0.1).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(undone ? (step.tool == "timer" || step.tool == "schedule" ? "Cancelled" : "Undone") : title)
                    .font(theme.ui(12.5, .semibold)).foregroundStyle(p.fg.color)
                Text(what).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(2).strikethrough(undone)
            }
            Spacer(minLength: 0)
            if !undone {
                if let open {
                    Button("Open") { UIApplication.shared.open(open) }.buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                }
                Button(step.tool == "timer" || step.tool == "schedule" ? "Cancel" : "Undo") { undo() }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12)).disabled(working)
            }
        }
        .padding(8)
        .frame(maxWidth: min(maxWidth, 480), alignment: .leading)
        .box(p.bg.color, border: p.border.color, radius: 10)
        .padding(.leading, 16).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { undone = UserDefaults.standard.bool(forKey: key) }
    }

    private func undo() {
        guard let id = Self.id(step) else { return }
        working = true
        Task {
            let store = PersonalTools.store
            switch step.tool {
            case "calendar":
                if let e = store.event(withIdentifier: id) { try? store.remove(e, span: .thisEvent) }
            case "reminders":
                if let r = store.calendarItem(withIdentifier: id) as? EKReminder { try? store.remove(r, commit: true) }
            case "timer":
                Timers.center.removePendingNotificationRequests(withIdentifiers: ["timer." + id])
            default:
                Timers.cancel(id)
            }
            UserDefaults.standard.set(true, forKey: key)
            withAnimation(.easeOut(duration: 0.15)) { undone = true }
            working = false
        }
    }
}
