import SwiftUI
import Observation
@preconcurrency import UserNotifications

// nanocode's notes (nanokit/notes.py and the iOS app's Notes/NotesStore.swift), kept on this iPhone: the notes in
// Application Support/notes/notes.json, their pictures next to it in files/. The same cards, checklists, colors,
// pins, archive and reminders; the reminders are the phone's own notifications. No server: no history or sharing.

typealias JSON = [String: Any]

/// One note (nanokit/notes.py's fields).
struct Note: Identifiable, Equatable, Codable {
    var id: String
    var title = ""
    var content = ""
    var color = ""
    var pinned = false
    var archived = false
    var dueDate: String? = nil
    var repeatRule = "none"
    var images: [String] = []
    var sortOrder: Double = 0
    var createdAt: Double = Date().timeIntervalSince1970
    var updatedAt: Double = Date().timeIntervalSince1970

    init(id: String = Note.newID()) { self.id = id }

    /// Every field but the id may be missing (an older or newer file): the default then, never a lost note.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        content = (try? c.decodeIfPresent(String.self, forKey: .content)) ?? ""
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? ""
        pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) ?? false
        archived = (try? c.decodeIfPresent(Bool.self, forKey: .archived)) ?? false
        dueDate = try? c.decodeIfPresent(String.self, forKey: .dueDate)
        repeatRule = (try? c.decodeIfPresent(String.self, forKey: .repeatRule)) ?? "none"
        images = (try? c.decodeIfPresent([String].self, forKey: .images)) ?? []
        sortOrder = (try? c.decodeIfPresent(Double.self, forKey: .sortOrder)) ?? 0
        createdAt = (try? c.decodeIfPresent(Double.self, forKey: .createdAt)) ?? Date().timeIntervalSince1970
        updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? createdAt
    }

    static func newID() -> String { String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(8)) }

    var due: Date? { dueDate.flatMap(parseISO) }
    /// The checklist's ticked and all items (.nt-progress).
    var done: Int { Note.tasks(content).filter(\.done).count }
    var total: Int { Note.tasks(content).count }

    static func tasks(_ content: String) -> [(line: Int, done: Bool, text: String)] {
        content.components(separatedBy: "\n").enumerated().compactMap { i, l in
            let ns = l as NSString
            guard let m = taskLine.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return (i, ns.substring(with: m.range(at: 2)).lowercased() == "x", ns.substring(with: m.range(at: 3)))
        }
    }
}

/// NOTE_COLORS: the dots in the note window (the cards' tints come from the theme, as .note-color-*).
let noteColorDots: [(String, String?)] = [("", nil), ("red", "#f0b5ba"), ("orange", "#e8ccb2"), ("yellow", "#f2dfbd"),
                                           ("green", "#cce0bc"), ("blue", "#b0d7f7"), ("purple", "#e2bcee")]
let repeatLabel = ["daily": "every day", "weekdays": "weekdays", "weekly": "every week", "monthly": "every month", "yearly": "every year"]
let repeatChoices: [(String, String)] = [("none", "Once"), ("daily", "Every day"), ("weekdays", "Weekdays"), ("weekly", "Every week"),
                                         ("monthly", "Every month"), ("yearly", "Every year")]

/// The tint a card or the note window gets from its color (.note-color-* / .note-win.color-*).
func noteTint(_ color: String, _ p: Palette) -> RGB? {
    switch color {
    case "red": return p.red
    case "orange": return RGB(hex: "#d19a66")
    case "yellow": return p.string
    case "green": return RGB(hex: "#98c379")
    case "blue": return p.function
    case "purple": return p.keyword
    default: return nil
    }
}

func parseISO(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    if let d = f.date(from: s) { return d }
    // no offset ("2026-12-13T18:00:00"): this phone's time
    let l = DateFormatter()
    l.locale = Locale(identifier: "en_US_POSIX")
    // with an offset but no seconds ("2026-12-16T15:00+01:00", "…15:00Z"), then without an offset: this phone's time
    for fmt in ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd HH:mmXXXXX",
                "yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
        l.dateFormat = fmt
        if let d = l.date(from: s) { return d }
    }
    return nil
}

/// A date with this phone's offset ("2026-12-05T09:00:00+01:00").
func isoLocal(_ d: Date) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = .current
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: d)
}

/// dueLabel: Today 09:00, Tomorrow 09:00, Dec 5 09:00…
func dueLabel(_ d: Date) -> String {
    let cal = Calendar.current
    let time = d.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 0
    if days == 0 { return "Today " + time }
    if days == 1 { return "Tomorrow " + time }
    if days == -1 { return "Yesterday " + time }
    let sameYear = cal.component(.year, from: d) == cal.component(.year, from: Date())
    return (sameYear ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.month(.abbreviated).day().year())) + " " + time
}

/// The next time a repeating reminder goes off after `d` (notes.py next_due).
func nextDue(_ d: Date, _ rule: String) -> Date {
    let cal = Calendar.current
    var next = d
    repeat {
        switch rule {
        case "daily": next = cal.date(byAdding: .day, value: 1, to: next) ?? next
        case "weekdays":
            repeat { next = cal.date(byAdding: .day, value: 1, to: next) ?? next } while cal.isDateInWeekend(next)
        case "weekly": next = cal.date(byAdding: .weekOfYear, value: 1, to: next) ?? next
        case "monthly": next = cal.date(byAdding: .month, value: 1, to: next) ?? next
        case "yearly": next = cal.date(byAdding: .year, value: 1, to: next) ?? next
        default: return d
        }
    } while next <= Date()
    return next
}

let taskLine = try! NSRegularExpression(pattern: #"^(\s*)[-*+] \[( |x|X)\] ?(.*)$"#)

/// The notes and what changes them; the pane, the note window and the model's notes tool all go through here.
@MainActor @Observable
final class NotesStore {
    static let shared = NotesStore()

    var toast: (String, Toast.Kind) -> Void = { _, _ in }
    var list: [Note] = []
    var loaded = false
    var archive = false
    var view = UserDefaults.standard.string(forKey: "nanocode.notes.view") ?? "grid" { didSet { UserDefaults.standard.set(view, forKey: "nanocode.notes.view") } }
    var query = ""
    var select: Set<String>? = nil
    var fired = false                    // a reminder went off: the dot on Notes, until you look
    var pictures: [String: UIImage] = [:]

    static let folder: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d.appendingPathComponent("files"), withIntermediateDirectories: true)
        return d
    }()
    private static var file: URL { folder.appendingPathComponent("notes.json") }
    private static func picture(_ name: String) -> URL { folder.appendingPathComponent("files").appendingPathComponent(name) }

    init() { load() }

    func load() {
        if let data = try? Data(contentsOf: Self.file) {
            if let notes = try? JSONDecoder().decode([Note].self, from: data) { list = notes }
            else {
                // unreadable: kept aside, so saving a new note never writes over them
                let keep = Self.folder.appendingPathComponent("notes-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: Self.file, to: keep)
            }
        }
        sort()
        loaded = true
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: Self.file, options: .atomic) }
        scheduleReminders()
    }

    var shown: [Note] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return list.filter { n in n.archived == archive && words.allSatisfy { (n.title + "\n" + n.content).lowercased().contains($0) } }
    }

    private func sort() {
        list.sort { ($0.pinned ? 1 : 0, $0.sortOrder) > ($1.pinned ? 1 : 0, $1.sortOrder) }
    }

    /// A note saved: new ones go to the top of their group.
    @discardableResult
    func replace(_ n: Note) -> Note {
        var n = n
        n.updatedAt = Date().timeIntervalSince1970
        if let i = list.firstIndex(where: { $0.id == n.id }) { list[i] = n } else {
            n.sortOrder = (list.map(\.sortOrder).max() ?? 0) + 1
            list.insert(n, at: 0)
        }
        sort()
        persist()
        return n
    }

    /// The fields the cards change (pinned, archived, sort_order), as the page sends them.
    func saveFields(_ n: Note, _ fields: JSON) async {
        guard var now = list.first(where: { $0.id == n.id }) else { return }
        if let v = fields["pinned"] as? Bool { now.pinned = v }
        if let v = fields["archived"] as? Bool { now.archived = v }
        if let v = fields["sort_order"] as? Double { now.sortOrder = v }
        replace(now)
    }

    func toggle(_ n: Note, index: Int, done: Bool) async {
        guard var now = list.first(where: { $0.id == n.id }) else { return }
        now.content = Self.setTask(now.content, index, done)
        replace(now)
    }

    static func setTask(_ content: String, _ index: Int, _ done: Bool) -> String {
        var lines = content.components(separatedBy: "\n"), k = 0
        for (i, l) in lines.enumerated() {
            let ns = l as NSString
            guard let m = taskLine.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { continue }
            if k == index { lines[i] = ns.replacingCharacters(in: m.range(at: 2), with: done ? "x" : " ") }
            k += 1
        }
        return lines.joined(separator: "\n")
    }

    /// Drag a card onto another: a sort_order between its new neighbours (higher = nearer the top).
    func move(_ n: Note, before target: Note, after: Bool) async {
        let group = shown.filter { $0.pinned == n.pinned && $0.id != n.id }
        guard var at = group.firstIndex(where: { $0.id == target.id }) else { return }
        if after { at += 1 }
        let above = at > 0 ? group[at - 1] : nil, below = at < group.count ? group[at] : nil
        let order = above != nil && below != nil ? (above!.sortOrder + below!.sortOrder) / 2
            : above != nil ? above!.sortOrder - 1 : below != nil ? below!.sortOrder + 1 : n.sortOrder
        await saveFields(n, ["sort_order": order])
    }

    func delete(_ ids: Set<String>) async {
        list.removeAll { ids.contains($0.id) }
        persist()
        pruneFiles()
    }

    /// Pictures no note uses any more.
    private func pruneFiles() {
        let used = Set(list.flatMap(\.images))
        let dir = Self.folder.appendingPathComponent("files")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !used.contains(name) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            pictures[name] = nil
        }
    }

    func picture(_ name: String) async -> UIImage? {
        if let img = pictures[name] { return img }
        guard let data = try? Data(contentsOf: Self.picture(name)), let img = UIImage(data: data) else { return nil }
        pictures[name] = img
        return img
    }

    func upload(_ data: Data, type: String) async -> String? {
        let name = UUID().uuidString.lowercased() + (type == "image/png" ? ".png" : ".jpg")
        do { try data.write(to: Self.picture(name), options: .atomic); return name }
        catch { toast("Picture not saved: " + error.localizedDescription, .error); return nil }
    }

    /// A note as Markdown, for your next message (sendNotesToChat).
    static func markdown(_ n: Note) -> (name: String, text: String) {
        let text = (n.title.isEmpty ? "" : "# " + n.title + "\n\n") + n.content
        let slug = (n.title.isEmpty ? "untitled" : n.title).replacingOccurrences(of: #"[^\w\- ]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        return ("note-" + (slug.isEmpty ? n.id : String(slug.prefix(40))) + ".md", text)
    }

    // MARK: Reminders: the phone's notifications, set for every reminder; while the app is open, one going off also
    // shows a toast and lights its card, and a repeating one moves on to its next time.

    private var firedKeys: [String] {
        get { UserDefaults.standard.stringArray(forKey: "nanocode.notes.fired") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(300)), forKey: "nanocode.notes.fired") }
    }

    func checkReminders() {
        var keys = firedKeys
        let now = Date()
        var moved = false
        for (i, n) in list.enumerated() where !n.archived {
            guard let d = n.dueDate, let due = n.due, due <= now else { continue }
            let key = n.id + "@" + d
            if !keys.contains(key) {
                keys.append(key)
                if now.timeIntervalSince(due) < 6 * 3600 {
                    fired = true
                    let what = !n.title.isEmpty ? n.title : String((n.content.components(separatedBy: "\n").first ?? "").prefix(60))
                    toast("⏰ " + (what.isEmpty ? "Reminder" : what), .warning)
                }
            }
            if n.repeatRule != "none" {
                list[i].dueDate = isoLocal(nextDue(due, n.repeatRule))
                moved = true
            }
        }
        firedKeys = keys
        if moved { persist() }
    }

    func isFiredNow(_ n: Note) -> Bool {
        guard let d = n.dueDate, let due = n.due, due <= Date() else { return false }
        return fired && firedKeys.contains(n.id + "@" + d)
    }

    /// Every reminder still to come, as a notification (the ones already set are replaced).
    func scheduleReminders() {
        let center = UNUserNotificationCenter.current()
        let upcoming = list.filter { !$0.archived && ($0.due ?? .distantPast) > Date() }
        var skip = upcoming.isEmpty
        #if DEBUG
        if ProcessInfo.processInfo.environment["NANOCODE_DEV_NO_NOTIFY"] != nil { skip = true }
        #endif
        let add = skip ? [] : upcoming
        // the old ones go first, then the new ones are set (one after the other: callbacks come in any order)
        center.getPendingNotificationRequests { pending in
            let ours = pending.map(\.identifier).filter { $0.hasPrefix("note.") }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            guard !add.isEmpty else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { return }
            for n in add {
                guard let due = n.due else { continue }
                let c = UNMutableNotificationContent()
                c.title = n.title.isEmpty ? "Reminder" : n.title
                c.body = String(n.content.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?.prefix(120) ?? "")
                c.sound = .default
                let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
                center.add(UNNotificationRequest(identifier: "note." + n.id, content: c,
                                                 trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
            }
            }
        }
    }
}

/// One note being edited (notes.editing): saved a moment after you stop typing, and when the window closes.
@MainActor @Observable
final class NoteDraft {
    var id: String?
    var title: String
    var content: String
    var color: String
    var pinned: Bool
    var archived: Bool
    var due: Date?
    var repeatRule: String
    var images: [String]
    var state = ""                        // "…", "saved"
    var showRemind = false
    private var savedAs = ""
    private var timer: Task<Void, Never>? = nil
    /// Deleted: a save still waiting doesn't bring it back.
    private var gone = false
    let store: NotesStore

    init(_ n: Note?, store: NotesStore, title: String = "", checklist: Bool = false) {
        self.store = store
        id = n?.id
        self.title = n?.title ?? title
        content = n?.content ?? (checklist ? "- [ ] " : "")
        color = n?.color ?? ""
        pinned = n?.pinned ?? false
        archived = n?.archived ?? false
        due = n?.due
        repeatRule = n?.dueDate != nil ? (n?.repeatRule ?? "none") : "none"
        images = n?.images ?? []
        showRemind = n?.dueDate != nil
        if n != nil { savedAs = snapshot }
    }

    private var snapshot: String {
        [title, content, color, pinned ? "1" : "0", due.map(isoLocal) ?? "", due != nil ? repeatRule : "none", images.joined(separator: ",")].joined(separator: "\u{1}")
    }

    func queue(_ delay: Double = 0.6) {
        timer?.cancel()
        state = "…"
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.save()
        }
    }

    func save() async {
        timer?.cancel(); timer = nil
        guard !gone else { return }
        let empty = title.trimmingCharacters(in: .whitespaces).isEmpty
            && content.replacingOccurrences(of: #"- \[ \] ?"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && images.isEmpty
        if id == nil && empty { state = ""; return }
        let snap = snapshot
        if id != nil && snap == savedAs { if state == "…" { state = "saved" }; return }
        var n = id.flatMap { id in store.list.first { $0.id == id } } ?? Note()
        n.title = title; n.content = content; n.color = color; n.pinned = pinned
        n.dueDate = due.map(isoLocal); n.repeatRule = due != nil ? repeatRule : "none"; n.images = images
        let saved = store.replace(n)
        id = saved.id; savedAs = snap; state = "saved"
    }

    /// The note is being deleted: nothing more is saved.
    func discard() {
        gone = true
        timer?.cancel(); timer = nil
    }

    /// The Checklist button: every line an item, or (all already are) plain lines again.
    func toggleChecklist() {
        let lines = content.components(separatedBy: "\n")
        let isTask = { (l: String) in taskLine.firstMatch(in: l, range: NSRange(location: 0, length: (l as NSString).length)) != nil }
        let all = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.allSatisfy(isTask)
        let out = lines.map { l -> String in
            if l.trimmingCharacters(in: .whitespaces).isEmpty { return l }
            if all { return l.replacingOccurrences(of: #"^(\s*)[-*+] \[[ xX]\] ?"#, with: "$1", options: .regularExpression) }
            return isTask(l) ? l : l.replacingOccurrences(of: #"^(\s*)(?:[-*+] )?"#, with: "$1- [ ] ", options: .regularExpression)
        }.joined(separator: "\n")
        content = out.isEmpty ? "- [ ] " : out
        queue(0)
    }

    /// Enter in a checklist line starts the next item; an empty item ends the list. Called with the text after a change.
    func continueChecklist(old: String, new: String) -> String? {
        guard new.count == old.count + 1, new.hasSuffix("\n") || new.contains("\n") else { return nil }
        let o = Array(old), n = Array(new)
        var i = 0
        while i < o.count && o[i] == n[i] { i += 1 }
        guard n[i] == "\n" else { return nil }
        let before = String(n[..<i]), after = String(n[(i + 1)...])
        let line = String(before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        let ns = line as NSString
        guard let m = taskLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let indent = ns.substring(with: m.range(at: 1)), text = ns.substring(with: m.range(at: 3))
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(before.dropLast(line.count)) + after         // an empty item: the list ends
        }
        return before + "\n" + indent + "- [ ] " + after
    }
}

/// What the notes screens ask of the app (in nanocode, its ChatModel): the pane, the note being edited, toasts,
/// and sending a note to the chat.
@MainActor @Observable
final class NotesHost {
    let notes = NotesStore.shared
    var open = false
    var noteDraft: NoteDraft? = nil
    var toasts: [Toast] = []
    /// A note goes with your next message (name, Markdown).
    var attach: (String, String) -> Void = { _, _ in }

    init() { notes.toast = { [weak self] text, kind in self?.toast(text, kind) } }

    func toast(_ text: String, _ kind: Toast.Kind = .info) {
        let t = Toast(text: text, kind: kind)
        withAnimation(.easeOut(duration: 0.2)) { toasts.append(t) }
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            withAnimation(.easeOut(duration: 0.2)) { toasts.removeAll { $0.id == t.id } }
        }
    }

    func openPane() {
        notes.fired = false
        withAnimation(.easeOut(duration: 0.2)) { open = true }
    }

    func closePane() {
        Task { await closeNote() }
        notes.select = nil
        withAnimation(.easeOut(duration: 0.2)) { open = false }
    }

    func openNote(_ n: Note?, checklist: Bool = false) {
        withAnimation(.easeOut(duration: 0.15)) { noteDraft = NoteDraft(n, store: notes, checklist: checklist) }
    }

    func closeNote() async {
        guard let d = noteDraft else { return }
        await d.save()
        if noteDraft === d { withAnimation(.easeOut(duration: 0.15)) { noteDraft = nil } }
    }

    func deleteNote(_ d: NoteDraft) async {
        guard let id = d.id else { return }
        d.discard()
        await notes.delete([id])
        noteDraft = nil
        toast("Note deleted", .success)
    }

    func archiveNote(_ d: NoteDraft) async {
        await d.save()
        guard let n = notes.list.first(where: { $0.id == d.id }) else { return }
        await notes.saveFields(n, ["archived": !n.archived])
        toast(n.archived ? "Unarchived" : "Archived", .success)
        noteDraft = nil
    }

    /// To chat: the note goes with your next message.
    func noteToChat(_ d: NoteDraft) async {
        await d.save()
        guard let n = notes.list.first(where: { $0.id == d.id }) else { return }
        noteDraft = nil
        sendToChat([n])
    }

    func sendToChat(_ list: [Note]) {
        guard !list.isEmpty else { return }
        let parts = list.map(NotesStore.markdown)
        attach(parts.count == 1 ? parts[0].name : "\(parts.count) notes", parts.map(\.text).joined(separator: "\n\n---\n\n"))
        toast(list.count == 1 ? "The note goes with your next message" : "\(list.count) notes go with your next message", .success)
        notes.select = nil
        closePane()
    }
}
