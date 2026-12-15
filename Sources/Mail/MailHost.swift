import SwiftUI

/// The Email window's state (the web page's `mail` object): the folders, the list, the open message, selecting,
/// writing one, and the Inbox's unread count for the sidebar.
@MainActor @Observable
final class MailHost {
    static let shared = MailHost()

    var open = false
    /// Opened from Settings: ‹ in the header goes back there.
    var fromSettings = false
    var setUp = Mail.config != nil
    var showSetup = false
    var folders: [Mail.Folder] = []
    var folder = "INBOX"
    var kind = "inbox"
    var filter = "all"                // all, unread, starred
    var query = ""                    // the search in use
    var rows: [Mail.Row] = []
    var loaded = false
    var loading = false
    var listError: String?
    var selecting = false
    var picked: Set<Int> = []
    var reading: Reading?
    var compose: Compose?
    var unread: Int?
    private var seq = 0

    /// The chat: a message for the model (sent now when `send`, else put in the box to finish).
    var ask: (String, Bool) -> Void = { _, _ in }
    var toast: (String, Toast.Kind) -> Void = { _, _ in }

    struct Reading: Equatable {
        let uid: Int
        let folder: String
        var row: Mail.Row?
        var message: Mail.Message?
        var error: String?
        static func == (a: Reading, b: Reading) -> Bool {
            a.uid == b.uid && a.folder == b.folder && a.row == b.row && (a.message == nil) == (b.message == nil) && a.error == b.error
        }
    }

    struct Compose: Identifiable {
        let id = UUID()
        var title = "New email"
        var to = ""
        var cc = ""
        var subject = ""
        var body = ""
        var note = ""
        var replyTo: (uid: Int, folder: String)?
        var draft: (uid: Int, folder: String)?
        var cardKey: String?
        /// The model's files that go with it.
        var attachments: [URL] = []
    }

    var currentFolder: Mail.Folder { folders.first { $0.name == folder } ?? Mail.Folder(name: folder, kind: kind) }
    var shown: [Mail.Row] { filter == "starred" ? rows.filter(\.starred) : rows }
    var mine: Bool { kind == "sent" || kind == "drafts" }

    // MARK: Opening

    func openPane(folder: String? = nil, uid: Int? = nil) {
        setUp = Mail.config != nil
        withAnimation(.easeOut(duration: 0.2)) { open = true }
        guard setUp else { showSetup = true; return }
        showSetup = false
        if let folder { self.folder = folder; kind = folders.first { $0.name == folder }?.kind ?? (folder == "INBOX" ? "inbox" : "") }
        Task {
            if folders.isEmpty { await loadFolders() }
            if !loaded || folder != nil || uid != nil { await load() }
            if let uid { read(rows.first { $0.uid == uid }, uid: uid) }
        }
    }

    func close() {
        withAnimation(.easeOut(duration: 0.2)) { open = false }
        selecting = false
        picked = []
    }

    /// The folder a tool named ("inbox", "sent"…) as the server calls it.
    func folderNamed(_ name: String?) -> String {
        let n = (name ?? "inbox").lowercased()
        if let f = folders.first(where: { $0.kind == n || $0.name.lowercased() == n }) { return f.name }
        return n == "inbox" ? "INBOX" : (name ?? "INBOX")
    }

    // MARK: Loading

    func loadFolders() async {
        guard let f = try? await Mail.folders() else { return }
        folders = f
        if let cur = f.first(where: { $0.name == folder }) { kind = cur.kind }
        if let inbox = f.first(where: { $0.kind == "inbox" }) { unread = inbox.unread }
    }

    func load(keep: Bool = false) async {
        seq += 1
        let mySeq = seq
        reading = nil
        if !keep { loading = true }
        listError = nil
        do {
            let (_, list) = try await Mail.list(folder: folder, query: query, unread: filter == "unread", limit: query.isEmpty ? 60 : 100)
            guard mySeq == seq else { return }
            rows = list
            loaded = true
        } catch {
            guard mySeq == seq else { return }
            listError = "Can't get your email: " + error.localizedDescription
            if !keep { rows = [] }
        }
        loading = false
    }

    func refresh() { Task { await loadFolders(); await load(keep: true) } }

    func pick(folder f: Mail.Folder) {
        folder = f.name
        kind = f.kind
        picked = []
        Task { await load() }
    }

    func setFilter(_ f: String) {
        filter = f
        Task { await load() }
    }

    func search(_ q: String) {
        query = q.trimmingCharacters(in: .whitespaces)
        Task { await load() }
    }

    /// After the model changed messages (email_tag): the list again, if it's open.
    func changed() {
        guard setUp else { return }
        if open && reading == nil { Task { await loadFolders(); await load(keep: true) } } else { Task { await loadFolders() } }
    }

    // MARK: Reading

    func read(_ row: Mail.Row?, uid: Int? = nil) {
        guard let u = row?.uid ?? uid else { return }
        seq += 1
        let mySeq = seq
        let f = folder
        reading = Reading(uid: u, folder: f, row: row)
        Task {
            do {
                let m = try await Mail.read(folder: f, uid: u)
                guard mySeq == seq else { return }
                reading?.message = m
                if m.unread {
                    if rows.contains(where: { $0.uid == u }) { _ = await tag([u], add: ["read"], quiet: true) }
                    else { try? await Mail.tag([u], folder: f, add: ["read"]) }
                }
            } catch {
                guard mySeq == seq else { return }
                reading?.error = error.localizedDescription
            }
        }
    }

    func back() {
        seq += 1
        withAnimation(.easeOut(duration: 0.15)) { reading = nil }
    }

    // MARK: Changing: shown at once, then told to the mail server (put back if it says no)

    @discardableResult
    func tag(_ uids: [Int], add: [String] = [], remove: [String] = [], moveTo: String? = nil, quiet: Bool = false) async -> Bool {
        let before = rows
        let beforeFolders = folders
        for i in rows.indices where uids.contains(rows[i].uid) {
            if add.contains("read") { rows[i].unread = false }
            if add.contains("starred") { rows[i].starred = true }
            if remove.contains("read") { rows[i].unread = true }
            if remove.contains("starred") { rows[i].starred = false }
        }
        if let fi = folders.firstIndex(where: { $0.name == folder }), let u = folders[fi].unread {
            let was = before.filter { uids.contains($0.uid) && $0.unread }.count
            let now = rows.filter { uids.contains($0.uid) && $0.unread }.count
            folders[fi].unread = max(0, u - (was - now) - (moveTo != nil ? now : 0))
            if moveTo != nil, let t = folders[fi].total { folders[fi].total = max(0, t - uids.count) }
            if folders[fi].kind == "inbox" { unread = folders[fi].unread }
        }
        if moveTo != nil { rows.removeAll { uids.contains($0.uid) } }
        do {
            try await Mail.tag(uids, folder: folder, add: add, remove: remove, moveTo: moveTo)
            return true
        } catch {
            rows = before
            folders = beforeFolders
            if !quiet { toast("Couldn't change that: " + error.localizedDescription, .error) }
            return false
        }
    }

    func bulk(add: [String] = [], remove: [String] = [], moveTo: String? = nil, done: String) {
        let ids = Array(picked)
        guard !ids.isEmpty else { return }
        Task {
            if await tag(ids, add: add, remove: remove, moveTo: moveTo) {
                toast(done, .success)
                picked = []
                if moveTo != nil { selecting = false }
            }
        }
    }

    // MARK: The unread count (the sidebar's Email), now and then

    private var timer: Timer?

    func startChecking() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { _ in Task { @MainActor in await MailHost.shared.unreadCheck() } }
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            await unreadCheck()
        }
    }

    func unreadCheck() async {
        setUp = Mail.config != nil
        guard setUp, UIApplication.shared.applicationState == .active else { return }
        let was = unread
        await loadFolders()
        if let was, let now = unread, now > was, open, kind == "inbox", reading == nil, query.isEmpty { await load(keep: true) }
    }

    // MARK: Writing

    func write(_ c: Compose = Compose()) {
        if let cur = compose, !cur.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            toast("The email you were writing was replaced", .warning)
        }
        withAnimation(.easeOut(duration: 0.18)) { compose = c }
    }

    /// Reply, Reply all or Forward: the fields filled in, the email quoted.
    func replyOf(_ m: Mail.Message, _ how: String) -> Compose {
        let me = (Mail.config?.address ?? "").lowercased()
        let from = m.from.first ?? MIME.Address(name: "", address: "")
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let people = { (l: [MIME.Address]) in l.map(\.display).joined(separator: ", ") }
        if how == "forward" {
            let subj = m.subject.lowercased().hasPrefix("fw") ? m.subject : "Fwd: " + m.subject
            return Compose(title: "Forward", subject: subj,
                           body: "\n\n---------- Forwarded message ----------\nFrom: \(people(m.from))\nDate: \(m.dateText)\nSubject: \(m.subject)\nTo: \(people(m.to))"
                               + (m.cc.isEmpty ? "" : "\nCc: \(people(m.cc))") + "\n\n" + m.text,
                           note: m.attachments.isEmpty ? "" : "Its attachments aren't forwarded (open them from the email to send them on).")
        }
        let fromMe = from.address.lowercased() == me
        let to = fromMe ? m.to : [from]
        let cc = how == "all" ? (m.to + m.cc).filter { $0.address.lowercased() != me && !to.contains($0) } : []
        let subj = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: " + m.subject
        let head = "On \(m.date.map(df.string) ?? m.dateText), \(from.display) wrote:"
        let quoted = m.text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
        return Compose(title: how == "all" ? "Reply all" : "Reply", to: people(to), cc: people(cc), subject: subj,
                       body: "\n\n" + head + "\n" + quoted, replyTo: (m.uid, m.folder))
    }

    /// Sends the email being written, or saves it as a draft. True when it went.
    func finish(_ c: Compose, send: Bool) async -> Bool {
        let d = Mail.Draft(to: c.to, cc: c.cc, subject: c.subject, body: c.body, replyTo: c.replyTo, attachments: c.attachments)
        do {
            if send { try await Mail.send(d) } else { try await Mail.saveDraft(d) }
            toast(send ? "Email sent" : "Draft saved in Drafts", .success)
            if let old = c.draft { try? await Mail.tag([old.uid], folder: old.folder, moveTo: "trash") }   // the old copy
            if let key = c.cardKey, send { MailCardState.set(key, "sent") }
            if let r = c.replyTo, send, let i = rows.firstIndex(where: { $0.uid == r.uid }) { rows[i].answered = true }
            withAnimation(.easeOut(duration: 0.18)) { compose = nil }
            if open && reading == nil && (c.draft != nil || mine) { await load(keep: true) }
            return true
        } catch {
            toast((send ? "Not sent: " : "Not saved: ") + error.localizedDescription, .error)
            return false
        }
    }
}

extension Mail.Message: Equatable {
    static func == (a: Mail.Message, b: Mail.Message) -> Bool { a.uid == b.uid && a.folder == b.folder && a.unread == b.unread && a.starred == b.starred }
}

/// The model's emails in the chat remember what you did with them (sent, discarded), as the page's localStorage.
enum MailCardState {
    static func key(_ args: [String: Any]) -> String {
        var parts = ["to", "cc", "subject", "body", "reply_to_uid"].map { "\(args[$0] ?? "")" }.joined(separator: "\u{1F}")
        if let a = args["attachments"] { parts += "\u{1F}\(a)" }       // only then, so older cards keep their keys
        var h: UInt64 = 5381
        for b in parts.utf8 { h = (h &* 33) &+ UInt64(b) }
        return String(h, radix: 36)
    }
    static func get(_ key: String) -> String { UserDefaults.standard.string(forKey: "nc.mailcard." + key) ?? "" }
    static func set(_ key: String, _ state: String) {
        if state.isEmpty { UserDefaults.standard.removeObject(forKey: "nc.mailcard." + key) }
        else { UserDefaults.standard.set(state, forKey: "nc.mailcard." + key) }
        NotificationCenter.default.post(name: .mailCardChanged, object: key)
    }
}

extension Notification.Name { static let mailCardChanged = Notification.Name("nanolocal.mailCardChanged") }
