import SwiftUI
import UserNotifications

/// Timers and scheduled tasks, as notifications on the phone (no server): a timer just rings; a scheduled task's
/// notification runs the task when it's opened.
enum Timers {
    struct Failure: Error { let message: String }

    static let timerSchema = ToolSchema.make("timer", "A timer or quick reminder notification (in minutes, or at a time); list or cancel.",
        [("action", "set|list|cancel", ""), ("minutes", "number", ""), ("at", "string", "local time"), ("text", "string", ""), ("id", "string", "")], required: ["action"])

    static let scheduleSchema = ToolSchema.make("schedule", "A task for you to do later, once or repeating: the user gets a notification then, and opening it runs the task. Also list, cancel.",
        [("action", "add|list|cancel", ""), ("task", "string", "the request, e.g. Summarize my email"), ("at", "string", "local time"),
         ("repeat", "none|daily|weekdays|weekly", ""), ("id", "string", "")], required: ["action"])

    static let center = UNUserNotificationCenter.current()

    /// A timer's action as a small model may word it: set (the default), list or cancel.
    static func timerAction(_ a: [String: Any]) -> String {
        switch (a["action"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "list", "show", "get", "view": return "list"
        case "cancel", "delete", "remove", "stop", "clear": return "cancel"
        default: return "set"
        }
    }

    /// A scheduled task's action: add, list or cancel (none, with a task, is add).
    static func scheduleAction(_ a: [String: Any]) -> String {
        switch (a["action"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "": return a["task"] != nil ? "add" : "list"
        case "add", "create", "new", "set", "schedule", "make": return "add"
        case "cancel", "delete", "remove", "stop", "clear": return "cancel"
        default: return "list"
        }
    }

    /// "every day", "weekday", "each week"… as daily, weekdays, weekly or none.
    static func repeatRule(_ v: Any?) -> String {
        let s = "\(v ?? "none")".lowercased().replacingOccurrences(of: "-", with: " ")
        if s.contains("weekday") || s.contains("work") { return "weekdays" }
        if s.contains("week") { return "weekly" }
        if s.contains("day") || s.contains("daily") { return "daily" }
        return "none"
    }

    /// Asks once for notifications; false when they're off.
    static func allowed() async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NANOCODE_DEV_NO_NOTIFY"] != nil { return true }
        #endif
        let s = await center.notificationSettings()
        if s.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        return s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
    }

    private static func when(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "today " + d.formatted(date: .omitted, time: .shortened)
            : Calendar.current.isDateInTomorrow(d) ? "tomorrow " + d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    // MARK: Timers

    static func timer(_ a: [String: Any]) async throws -> (String, String) {
        switch timerAction(a) {
        case "list":
            let mine = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("timer.") }
            guard !mine.isEmpty else { return ("None", "no timers set") }
            let lines = mine.compactMap { r -> (Date, String)? in
                guard let d = (r.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() ?? (r.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() else { return nil }
                return (d, "- \(when(d)) · \(r.content.body) · id: \(r.identifier.dropFirst(6))")
            }.sorted { $0.0 < $1.0 }.map(\.1)
            return ("\(lines.count) set", lines.joined(separator: "\n"))
        case "cancel":
            let id = (a["id"] as? String ?? "").replacingOccurrences(of: "timer.", with: "")
            let mine = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("timer.") }
            let gone = id == "all" ? mine : mine.filter { $0 == "timer." + id }
            guard !gone.isEmpty else { throw Failure(message: "no timer with that id: list first") }
            center.removePendingNotificationRequests(withIdentifiers: gone)
            return ("Cancelled", "cancelled \(gone.count) timer\(gone.count == 1 ? "" : "s")")
        default:
            let text = (a["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let fire: Date
            if let m = (a["minutes"] as? NSNumber)?.doubleValue ?? Double("\(a["minutes"] ?? "")"), m > 0 {
                fire = Date().addingTimeInterval(m * 60)
            } else if let s = a["at"] as? String, let d = parseISO(s) {
                fire = d
            } else {
                throw Failure(message: "say when: minutes from now, or at (a time)")
            }
            guard fire.timeIntervalSinceNow > 1 else { throw Failure(message: "that time has passed") }
            guard await allowed() else { throw Failure(message: "notifications are off for nanolocal (Settings → Notifications → nanolocal)") }
            let id = String(UUID().uuidString.prefix(8)).lowercased()
            let c = UNMutableNotificationContent()
            c.title = text.isEmpty ? "Time's up" : "Reminder"
            c.body = text.isEmpty ? "Your timer is done." : text
            c.sound = .default
            c.interruptionLevel = .timeSensitive
            try await center.add(UNNotificationRequest(identifier: "timer." + id, content: c,
                                                       trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)))
            return ("Set for \(fire.formatted(date: .omitted, time: .shortened))", "set: \(when(fire))\(text.isEmpty ? "" : " · " + text). id: \(id)")
        }
    }

    // MARK: Scheduled tasks

    struct Job: Codable, Identifiable, Equatable {
        var id: String
        var task: String
        var at: Date
        var repeatRule: String     // none, daily, weekdays, weekly
    }

    /// Saved at once (a file, not UserDefaults, which writes later): a task must not be lost while its
    /// notification is set.
    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("scheduled.json")
    }

    static var tasks: [Job] {
        get { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? [] }
        set { try? JSONEncoder().encode(newValue).write(to: file, options: .atomic) }
    }

    /// When a task runs next (now or later).
    static func next(_ t: Job, after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        let hm = cal.dateComponents([.hour, .minute], from: t.at)
        switch t.repeatRule {
        case "daily": return cal.nextDate(after: max(now, t.at.addingTimeInterval(-1)), matching: hm, matchingPolicy: .nextTime)
        case "weekdays":
            var d = max(now, t.at.addingTimeInterval(-1))
            for _ in 0..<8 {
                guard let n = cal.nextDate(after: d, matching: hm, matchingPolicy: .nextTime) else { return nil }
                if !cal.isDateInWeekend(n) { return n }
                d = n
            }
            return nil
        case "weekly":
            var c = hm
            c.weekday = cal.component(.weekday, from: t.at)
            return cal.nextDate(after: max(now, t.at.addingTimeInterval(-1)), matching: c, matchingPolicy: .nextTime)
        default: return t.at > now ? t.at : nil
        }
    }

    static func describe(_ t: Job) -> String {
        let rule = ["daily": "every day", "weekdays": "on weekdays", "weekly": "every week"][t.repeatRule]
        let time = t.at.formatted(date: .omitted, time: .shortened)
        let n = next(t).map { when($0) } ?? "done"
        return rule.map { "\($0) at \(time) (next \(n))" } ?? n
    }

    /// The task's notifications: one, or one for each weekday.
    static func arm(_ t: Job) async {
        disarm(t.id)
        let c = UNMutableNotificationContent()
        c.title = "nanolocal · scheduled task"
        c.body = t.task + "\nOpen to run it."
        c.sound = .default
        c.userInfo = ["task": t.task, "taskID": t.id]
        let cal = Calendar.current
        var hm = cal.dateComponents([.hour, .minute], from: t.at)
        switch t.repeatRule {
        case "daily":
            try? await center.add(UNNotificationRequest(identifier: "task.\(t.id)", content: c, trigger: UNCalendarNotificationTrigger(dateMatching: hm, repeats: true)))
        case "weekdays":
            for wd in 2...6 {
                hm.weekday = wd
                try? await center.add(UNNotificationRequest(identifier: "task.\(t.id).\(wd)", content: c, trigger: UNCalendarNotificationTrigger(dateMatching: hm, repeats: true)))
            }
        case "weekly":
            hm.weekday = cal.component(.weekday, from: t.at)
            try? await center.add(UNNotificationRequest(identifier: "task.\(t.id)", content: c, trigger: UNCalendarNotificationTrigger(dateMatching: hm, repeats: true)))
        default:
            let all = cal.dateComponents([.year, .month, .day, .hour, .minute], from: t.at)
            try? await center.add(UNNotificationRequest(identifier: "task.\(t.id)", content: c, trigger: UNCalendarNotificationTrigger(dateMatching: all, repeats: false)))
        }
    }

    static func disarm(_ id: String) {
        center.removePendingNotificationRequests(withIdentifiers: ["task.\(id)"] + (2...6).map { "task.\(id).\($0)" })
    }

    static func cancel(_ id: String) {
        disarm(id)
        tasks.removeAll { $0.id == id }
    }

    /// A one-time task that has run (or whose time passed) goes from the list.
    static func ran(_ id: String) {
        if let t = tasks.first(where: { $0.id == id }), t.repeatRule == "none" { tasks.removeAll { $0.id == id } }
    }

    static func schedule(_ a: [String: Any]) async throws -> (String, String) {
        switch scheduleAction(a) {
        case "add":
            let task = (a["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { throw Failure(message: "say what to do (task)") }
            guard let s = a["at"] as? String, let at = parseISO(s) else { throw Failure(message: "say when (at), e.g. 2026-12-16T08:00") }
            let rule = repeatRule(a["repeat"])
            let t = Job(id: String(UUID().uuidString.prefix(8)).lowercased(), task: task, at: at, repeatRule: rule)
            guard next(t) != nil else { throw Failure(message: "that time has passed") }
            guard await allowed() else { throw Failure(message: "notifications are off for nanolocal (Settings → Notifications → nanolocal)") }
            guard next(t) != nil else { throw Failure(message: "that time passed while asking for notifications: pick a later one") }
            tasks.append(t)
            await arm(t)
            return ("Scheduled", "scheduled \"\(task)\": \(describe(t)). id: \(t.id)")
        case "cancel":
            let id = a["id"] as? String ?? ""
            guard tasks.contains(where: { $0.id == id }) else { throw Failure(message: "no scheduled task with that id: list first") }
            cancel(id)
            return ("Cancelled", "cancelled it")
        default:
            let list = tasks.filter { next($0) != nil }
            guard !list.isEmpty else { return ("None", "nothing scheduled") }
            return ("\(list.count) scheduled", list.map { "- \($0.task) · \(describe($0)) · id: \($0.id)" }.joined(separator: "\n"))
        }
    }
}

/// What reaches the chat from outside it: a question from Siri or Shortcuts, a scheduled task opened, a chat to
/// open from an "answer ready" notification.
@MainActor @Observable
final class AgentInbox {
    static let shared = AgentInbox()
    enum Item: Equatable { case ask(String), task(String, id: String), openChat(UUID) }
    var pending: [Item] = []

    func post(_ item: Item) { pending.append(item) }
}

/// The notifications' delegate: shown while the app is open too; tapped, they open what they're about.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()

    func start() { UNUserNotificationCenter.current().delegate = self }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        EventLog.add("notification shown in the app: \(notification.request.identifier)")
        // an "answer ready" while you're looking at the app isn't needed
        completionHandler(notification.request.identifier.hasPrefix("answer.") ? [] : [.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        EventLog.add("notification opened: \(response.notification.request.identifier), action \(response.actionIdentifier)")
        let task = info["task"] as? String, taskID = info["taskID"] as? String, chat = (info["chat"] as? String).flatMap(UUID.init)
        DispatchQueue.main.async {
            if let task, let taskID {
                AgentInbox.shared.post(.task(task, id: taskID))
            } else if let chat {
                AgentInbox.shared.post(.openChat(chat))
            }
            completionHandler()
        }
    }

    /// An answer finished while the app was in the background.
    static func answerReady(_ text: String, chat: UUID?) {
        let c = UNMutableNotificationContent()
        c.title = "Answer ready"
        let line = text.replacingOccurrences(of: #"[#*_`>]+"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        // no chat to open: a Nobody chat, whose words stay out of notifications
        c.body = chat == nil ? "Your Nobody chat has its answer." : line.isEmpty ? "Your answer is ready." : String(line.prefix(160))
        c.sound = .default
        if let chat { c.userInfo = ["chat": chat.uuidString] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "answer." + UUID().uuidString, content: c, trigger: nil))
    }
}

/// Settings → Scheduled: the scheduled tasks and the timers set, to cancel.
struct ScheduledWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State private var tasks: [Timers.Job] = []
    @State private var timers: [(id: String, at: Date, text: String)] = []

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            Text("Tasks the model scheduled for you: at the time you get a notification, and opening it runs the task. Ask the model to schedule one (\"every morning at 8, summarize my email\").")
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
            if tasks.isEmpty && timers.isEmpty {
                Text("Nothing scheduled.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.6).color).padding(.vertical, 14)
            }
            ForEach(tasks) { t in
                row(icon: "clock", title: t.task, sub: Timers.describe(t)) {
                    Timers.cancel(t.id)
                    reload()
                }
            }
            ForEach(timers, id: \.id) { t in
                row(icon: "bell", title: t.text, sub: t.at.formatted(date: .abbreviated, time: .shortened)) {
                    Timers.center.removePendingNotificationRequests(withIdentifiers: ["timer." + t.id])
                    reload()
                }
            }
        }
        .task { reload() }
    }

    private func reload() {
        // one-time tasks whose time has passed go from the file too
        let all = Timers.tasks
        let live = all.filter { Timers.next($0) != nil }
        if live.count != all.count { Timers.tasks = live }
        tasks = live
        Task {
            let pending = await Timers.center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("timer.") }
            timers = pending.compactMap { r in
                guard let d = (r.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() else { return nil }
                return (String(r.identifier.dropFirst(6)), d, r.content.body)
            }.sorted { $0.at < $1.at }
        }
    }

    private func row(icon: String, title: String, sub: String, cancel: @escaping () -> Void) -> some View {
        let p = theme.palette
        return HStack(spacing: 10) {
            Icon(icon, size: 14, color: p.red.color).frame(width: 28, height: 28)
                .background(p.red.alpha(0.1).color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(theme.ui(13)).foregroundStyle(p.fg.color).lineLimit(2)
                Text(sub).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.5).color)
            }
            Spacer(minLength: 0)
            Button("Cancel", action: cancel).buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
        }
        .padding(8).box(p.panel.color, border: p.border.color, radius: 8)
    }
}
