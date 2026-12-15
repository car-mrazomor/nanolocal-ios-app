import Foundation
import UniformTypeIdentifiers
import Security

/// The mailbox (nanokit/email.py's, on the phone): the account (the password in the Keychain), the folders, a list,
/// one message, flags and moves, drafts and sending. Every call is one IMAP connection, on a background task.
enum Mail {
    // MARK: The account

    struct Config: Codable, Equatable {
        var address: String
        var imapHost: String
        var imapPort: Int
        var smtpHost: String
        var smtpPort: Int
        var user: String
        var isGmail: Bool { imapHost.contains("gmail.com") }
    }

    static let presets: [([String], (String, Int, String, Int))] = [
        (["gmail.com", "googlemail.com"], ("imap.gmail.com", 993, "smtp.gmail.com", 465)),
        (["icloud.com", "me.com", "mac.com"], ("imap.mail.me.com", 993, "smtp.mail.me.com", 587)),
        (["outlook.com", "hotmail.com", "live.com", "msn.com"], ("outlook.office365.com", 993, "smtp-mail.outlook.com", 587)),
        (["yahoo.com", "ymail.com"], ("imap.mail.yahoo.com", 993, "smtp.mail.yahoo.com", 465)),
        (["fastmail.com", "fastmail.fm"], ("imap.fastmail.com", 993, "smtp.fastmail.com", 465)),
    ]

    static func preset(_ address: String) -> (String, Int, String, Int)? {
        let domain = address.split(separator: "@").last.map { $0.lowercased() } ?? ""
        return presets.first { $0.0.contains(domain) }?.1
    }

    private static let configKey = "nc.email.config"

    #if DEBUG
    /// The Mac test of the mail code: an account without the Keychain or the app's settings.
    nonisolated(unsafe) static var testAccount: (Config, String)?
    #endif

    static var config: Config? {
        #if DEBUG
        if let t = testAccount { return t.0 }
        #endif
        guard let d = UserDefaults.standard.data(forKey: configKey), let c = try? JSONDecoder().decode(Config.self, from: d),
              password != nil else { return nil }
        return c
    }
    /// What the settings show even before a password is saved.
    static var savedConfig: Config? {
        UserDefaults.standard.data(forKey: configKey).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Connects from the settings form: fills in the servers for a known address, tries to log in, then keeps it.
    static func setUp(address: String, password: String, imapHost: String, imapPort: String, smtpHost: String,
                      smtpPort: String, user: String) async throws -> Config {
        let address = address.trimmingCharacters(in: .whitespaces)
        guard address.contains("@"), !address.contains(" ") else { throw Failure(message: "Give your email address") }
        let pass = password.isEmpty ? (self.password ?? "") : password
        guard !pass.isEmpty else { throw Failure(message: "Give the password (an app password for Gmail and iCloud)") }
        let p = preset(address) ?? ("", 993, "", 465)
        let cfg = Config(address: address,
                         imapHost: imapHost.trimmingCharacters(in: .whitespaces).isEmpty ? p.0 : imapHost.trimmingCharacters(in: .whitespaces),
                         imapPort: Int(imapPort) ?? p.1,
                         smtpHost: smtpHost.trimmingCharacters(in: .whitespaces).isEmpty ? p.2 : smtpHost.trimmingCharacters(in: .whitespaces),
                         smtpPort: Int(smtpPort) ?? p.3,
                         user: user.trimmingCharacters(in: .whitespaces).isEmpty ? address : user.trimmingCharacters(in: .whitespaces))
        guard !cfg.imapHost.isEmpty, !cfg.smtpHost.isEmpty else {
            throw Failure(message: "Give the IMAP and SMTP servers (unknown for this address)")
        }
        try await Task.detached {
            let box = try IMAPClient(host: cfg.imapHost, port: cfg.imapPort, user: cfg.user, password: pass)
            box.logout()
        }.value
        if let d = try? JSONEncoder().encode(cfg) { UserDefaults.standard.set(d, forKey: configKey) }
        savePassword(pass)
        return cfg
    }

    static func disconnect() {
        UserDefaults.standard.removeObject(forKey: configKey)
        savePassword(nil)
    }

    // the password: in the Keychain, this device only
    private static let keychain: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                  kSecAttrService as String: "nanolocal.email", kSecAttrAccount as String: "password"]
    static var password: String? {
        #if DEBUG
        if let t = testAccount { return t.1 }
        #endif
        var q = keychain
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    private static func savePassword(_ value: String?) {
        SecItemDelete(keychain as CFDictionary)
        guard let value else { return }
        var q = keychain
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    // MARK: A connection for one job

    /// Runs `work` with a logged-in mailbox, on a background task.
    static func with<T: Sendable>(_ work: @escaping @Sendable (IMAPClient, Config) throws -> T) async throws -> T {
        guard let cfg = config, let pass = password else { throw Failure(message: "Email isn't set up yet (Settings → Email)") }
        return try await Task.detached(priority: .userInitiated) {
            let box = try IMAPClient(host: cfg.imapHost, port: cfg.imapPort, user: cfg.user, password: pass)
            defer { box.logout() }
            return try work(box, cfg)
        }.value
    }

    // MARK: Folders

    struct Folder: Identifiable, Equatable, Sendable {
        let name: String
        let kind: String          // inbox, sent, drafts, junk, trash, archive, all, or ""
        var total: Int?
        var unread: Int?
        var id: String { name }
        var label: String { Mail.kinds[kind]?.0 ?? (IMAPClient.decodeFolder(name).split(separator: "/").last.map(String.init) ?? name) }
        var icon: String { Mail.kinds[kind]?.1 ?? "folder" }
    }

    static let kinds: [String: (String, String)] = ["inbox": ("Inbox", "inbox"), "sent": ("Sent", "send"), "drafts": ("Drafts", "pencil"),
                                                    "archive": ("Archive", "archive"), "all": ("All Mail", "archive"),
                                                    "junk": ("Junk", "ban"), "trash": ("Trash", "trash")]
    static let order = ["inbox", "sent", "drafts", "archive", "all", "junk", "trash"]

    static func kind(of f: IMAPClient.Folder) -> String {
        if f.name.uppercased() == "INBOX" { return "inbox" }
        let flags = f.flags.lowercased()
        for (flag, kind) in [("\\sent", "sent"), ("\\drafts", "drafts"), ("\\junk", "junk"), ("\\trash", "trash"),
                             ("\\archive", "archive"), ("\\all", "all")] where flags.contains(flag) { return kind }
        return ""
    }

    /// The folder for "inbox", "sent", "drafts", "junk", "trash" or "archive" (else the name as given).
    static func special(_ box: IMAPClient, _ kind: String, gmail: Bool) throws -> String {
        let k = kind.lowercased()
        if k == "inbox" { return "INBOX" }
        let flag = ["sent": "\\sent", "drafts": "\\drafts", "junk": "\\junk", "spam": "\\junk", "trash": "\\trash",
                    "archive": gmail ? "\\all" : "\\archive"][k]
        guard let flag else { return kind }
        let all = try box.folders()
        if let f = all.first(where: { $0.flags.lowercased().contains(flag) }) { return f.name }
        let names: [String: [String]] = ["sent": ["sent", "sent items", "sent messages", "sent mail"], "drafts": ["drafts"],
                                         "junk": ["junk", "spam", "junk email"], "spam": ["junk", "spam"],
                                         "trash": ["trash", "deleted items"], "archive": ["archive", "all mail"]]
        if let f = all.first(where: { names[k]!.contains(IMAPClient.decodeFolder($0.name).lowercased().split(separator: "/").last.map(String.init) ?? "") }) {
            return f.name
        }
        throw Failure(message: "no \(k) folder found (folders: \(all.map(\.display).joined(separator: ", ")))")
    }

    static func folders() async throws -> [Folder] {
        try await with { box, _ in
            var out = try box.folders().prefix(80).map { Folder(name: $0.name, kind: kind(of: $0)) }
                .filter { !$0.name.uppercased().hasSuffix("[GMAIL]") }
            for i in out.indices {
                if let s = try? box.status(out[i].name) { out[i].total = s.total; out[i].unread = s.unread }
            }
            return out.sorted { (order.firstIndex(of: $0.kind) ?? 99) < (order.firstIndex(of: $1.kind) ?? 99) }
        }
    }

    // MARK: The list

    struct Row: Identifiable, Equatable, Sendable {
        let uid: Int
        var from: MIME.Address
        var to: String
        var subject: String
        var date: Date?
        var snippet: String
        var unread: Bool
        var starred: Bool
        var answered: Bool
        var draft: Bool
        var hasAttachment: Bool
        var id: Int { uid }
    }

    /// Search keys for words: Gmail's own search, else IMAP TEXT (as a UTF-8 literal when it isn't ASCII).
    private static func words(_ q: String, gmail: Bool) -> [IMAPClient.Arg] {
        let q = q.replacingOccurrences(of: "\"", with: "")
        if gmail { return [.text("X-GM-RAW "), .string(q)] }
        return [.text("CHARSET UTF-8 TEXT "), .string(q)]
    }

    static func list(folder: String, query: String = "", unread: Bool = false, limit: Int = 60) async throws -> (folder: String, rows: [Row]) {
        try await with { box, cfg in
            let name = try special(box, folder, gmail: cfg.isGmail)
            try box.select(name)
            var uids = query.trimmingCharacters(in: .whitespaces).isEmpty
                ? try box.search([.text(unread ? "UNSEEN" : "ALL")])
                : try box.search(words(query.trimmingCharacters(in: .whitespaces), gmail: cfg.isGmail))
            uids = Array(uids.suffix(max(1, min(limit, 200))))
            var rows: [Row] = []
            for start in stride(from: 0, to: uids.count, by: 40) {       // in batches: a long list isn't one huge answer
                let part = Array(uids[start..<min(start + 40, uids.count)])
                for f in try box.fetch(part, "(UID FLAGS BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE CONTENT-TYPE)] BODY.PEEK[TEXT]<0.1500>)") {
                    rows.append(row(f))
                }
            }
            return (name, rows.sorted { $0.uid > $1.uid })
        }
    }

    private static func row(_ f: IMAPClient.Fetched) -> Row {
        let h = MIMEPart(headers: MIME.headers(String(decoding: f.part("HEADER") ?? Data(), as: UTF8.self)))
        let from = MIME.addresses(h.header("From") ?? "").first ?? MIME.Address(name: "", address: "")
        let type = (h.rawHeader("Content-Type") ?? "").lowercased()
        return Row(uid: f.uid, from: from, to: h.header("To") ?? "", subject: h.header("Subject") ?? "",
                   date: MIME.date(h.rawHeader("Date")), snippet: snippet(f.part("TEXT") ?? Data(), type: type),
                   unread: !f.flags.contains("\\Seen"), starred: f.flags.contains("\\Flagged"),
                   answered: f.flags.contains("\\Answered"), draft: f.flags.contains("\\Draft"),
                   hasAttachment: type.contains("multipart/mixed"))
    }

    /// The first words of a message's text, from the start of its body: the first MIME part's text if it's
    /// multipart, decoded, HTML turned into text.
    static func snippet(_ raw: Data, type: String) -> String {
        var head = type
        var body = raw
        for _ in 0..<3 {
            let s = String(decoding: body.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.hasPrefix("--") else { break }
            guard let nl = body.firstIndex(of: 10) else { break }
            let (h, b) = MIME.split(Data(body[body.index(after: nl)...]))
            head = h.lowercased()
            body = b
            if head.contains("boundary=") { continue }
            if let end = body.range(of: Data("\n--".utf8)) { body = Data(body[..<end.lowerBound]) }
            break
        }
        if head.contains("base64") { body = MIME.transferDecode(body.prefix(4000), encoding: "base64") }
        else if head.contains("quoted-printable") { body = MIME.quotedPrintable(body.prefix(4000)) }
        var text = MIME.decode(Data(body.prefix(3000)), charset: MIME.param("charset", in: head.components(separatedBy: "\n").first { $0.contains("charset") } ?? ""))
        if head.contains("text/html") || text.trimmingCharacters(in: .whitespaces).hasPrefix("<") { text = WebSearch.pageText(text) }
        return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    // MARK: One message

    struct Message: Sendable {
        let folder: String
        let uid: Int
        var subject: String
        var from: [MIME.Address]
        var to: [MIME.Address]
        var cc: [MIME.Address]
        var date: Date?
        var dateText: String
        var messageID: String
        var references: String
        var text: String
        var html: String
        var attachments: [Attachment]
        var unread: Bool
        var starred: Bool
        var draft: Bool
    }

    struct Attachment: Identifiable, Sendable {
        let n: Int
        let name: String
        let mime: String
        let size: Int
        var id: Int { n }
    }

    private static func fetchRaw(_ box: IMAPClient, _ uid: Int) throws -> (Data, String) {
        guard let f = try box.fetch([uid], "(UID FLAGS BODY.PEEK[])").first, let raw = f.part("BODY[") ?? f.literals.first?.data else {
            throw Failure(message: "no message with uid \(uid) in this folder")
        }
        return (raw, f.flags)
    }

    static func read(folder: String, uid: Int) async throws -> Message {
        try await with { box, cfg in
            let name = try special(box, folder, gmail: cfg.isGmail)
            try box.select(name)
            let (raw, flags) = try fetchRaw(box, uid)
            return message(MIME.parse(raw), folder: name, uid: uid, flags: flags)
        }
    }

    static func message(_ m: MIMEPart, folder: String, uid: Int, flags: String) -> Message {
        var text = "", html = ""
        if let body = m.textBody {
            if body.contentType == "text/html" { html = body.text; text = WebSearch.pageText(html) } else { text = body.text }
        }
        let files = m.attachments.enumerated().map { i, p in
            Attachment(n: i, name: p.filename ?? "attachment-\(i + 1)", mime: p.contentType, size: p.body.count)
        }
        return Message(folder: folder, uid: uid, subject: m.header("Subject") ?? "", from: MIME.addresses(m.header("From") ?? ""),
                       to: MIME.addresses(m.header("To") ?? ""), cc: MIME.addresses(m.header("Cc") ?? ""),
                       date: MIME.date(m.rawHeader("Date")), dateText: m.rawHeader("Date") ?? "",
                       messageID: m.rawHeader("Message-ID") ?? "", references: m.rawHeader("References") ?? "",
                       text: String(text.prefix(200_000)), html: String(html.prefix(1_000_000)), attachments: files,
                       unread: !flags.contains("\\Seen"), starred: flags.contains("\\Flagged"), draft: flags.contains("\\Draft"))
    }

    /// An attachment, saved to a file to open or share.
    static func attachment(folder: String, uid: Int, n: Int) async throws -> URL {
        guard let url = try await attachments(folder: folder, uid: uid, only: n).first else { throw Failure(message: "no such attachment") }
        return url
    }

    /// Every attachment of a message (or only number `only`), saved to files: one fetch of the message.
    static func attachments(folder: String, uid: Int, only: Int? = nil) async throws -> [URL] {
        try await with { box, cfg in
            try box.select(try special(box, folder, gmail: cfg.isGmail))
            let parts = MIME.parse(try fetchRaw(box, uid).0).attachments
            if let only, only >= parts.count { throw Failure(message: "no such attachment") }
            return try parts.indices.filter { only == nil || $0 == only }.map { n in
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mail-\(uid)-\(n)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = (parts[n].filename ?? "attachment-\(n + 1)").replacingOccurrences(of: "/", with: "-")
                let url = dir.appendingPathComponent(name)
                try parts[n].body.write(to: url)
                return url
            }
        }
    }

    // MARK: Changing

    /// Marks, stars, tags (Gmail labels) or moves messages: add/remove "read", "starred" or tag names.
    static func tag(_ uids: [Int], folder: String, add: [String] = [], remove: [String] = [], moveTo: String? = nil) async throws {
        try await with { box, cfg in
            try box.select(try special(box, folder, gmail: cfg.isGmail), readOnly: false)
            func flag(_ name: String) -> String? {
                ["read": "\\Seen", "seen": "\\Seen", "starred": "\\Flagged", "flagged": "\\Flagged", "star": "\\Flagged",
                 "answered": "\\Answered"][name.lowercased()]
            }
            for (change, names) in [("+", add), ("-", remove)] {
                for name in names {
                    if let system = flag(name) { try box.store(uids, change + "FLAGS", system) }
                    else if cfg.isGmail { try box.store(uids, change + "X-GM-LABELS", IMAPClient.quote(name)) }
                    else { try box.store(uids, change + "FLAGS", name.replacingOccurrences(of: #"[^\w-]"#, with: "_", options: .regularExpression)) }
                }
            }
            if let to = moveTo, !to.isEmpty { try box.move(uids, to: try special(box, to, gmail: cfg.isGmail)) }
        }
    }

    struct Draft: Sendable {
        var to: String
        var cc = ""
        var subject = ""
        var body: String
        var replyTo: (uid: Int, folder: String)? = nil
        /// Files that go with it (the model's files).
        var attachments: [URL] = []
    }

    static func check(_ d: Draft) throws {
        var total = 0
        for u in d.attachments {
            guard let n = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                throw Failure(message: "The file \(u.lastPathComponent) isn't there any more")
            }
            total += n
        }
        // most mail servers take 20-25 MB, and base64 makes files a third bigger
        guard total <= 18_000_000 else { throw Failure(message: "The files are too big for an email (\(AgentFiles.size(total)); up to about 18 MB)") }
        let all = MIME.addresses(d.to) + MIME.addresses(d.cc)
        guard !all.isEmpty, all.allSatisfy({ $0.address.contains("@") && !$0.address.contains(" ") }) else {
            throw Failure(message: "Who to? Give at least one email address")
        }
        guard !d.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure(message: "The email is empty: write something first") }
    }

    /// The message to send or save, threaded under the one it replies to.
    private static func compose(_ d: Draft, _ box: IMAPClient, _ cfg: Config) throws -> MIME.Outgoing {
        var out = MIME.Outgoing(from: cfg.address, to: d.to, cc: d.cc, subject: d.subject, body: d.body)
        out.attachments = try d.attachments.map { u in
            let type = UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            return (u.lastPathComponent, try Data(contentsOf: u), type)
        }
        if let r = d.replyTo {
            try box.select(try special(box, r.folder, gmail: cfg.isGmail))
            let orig = MIME.parse(try fetchRaw(box, r.uid).0)
            if out.subject.isEmpty {
                let s = orig.header("Subject") ?? ""
                out.subject = s.lowercased().hasPrefix("re:") ? s : "Re: " + s
            }
            if let id = orig.rawHeader("Message-ID") {
                out.inReplyTo = id
                out.references = ((orig.rawHeader("References") ?? "") + " " + id).trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }

    /// Saved in Drafts (nothing is sent).
    @discardableResult
    static func saveDraft(_ d: Draft) async throws -> String {
        try check(d)
        return try await with { box, cfg in
            let msg = try compose(d, box, cfg)
            let drafts = try special(box, "drafts", gmail: cfg.isGmail)
            try box.append(drafts, flags: "\\Draft \\Seen", message: msg.data())
            return IMAPClient.decodeFolder(drafts)
        }
    }

    static func send(_ d: Draft) async throws {
        try check(d)
        guard let pass = password else { throw Failure(message: "Email isn't set up yet (Settings → Email)") }
        try await with { box, cfg in
            let msg = try compose(d, box, cfg)
            try SMTPClient.send(host: cfg.smtpHost, port: cfg.smtpPort, user: cfg.user, password: pass,
                                from: cfg.address, to: msg.recipients, message: msg.data())
            if let r = d.replyTo {           // the message answered: marked so (the list shows it)
                try? box.select(try special(box, r.folder, gmail: cfg.isGmail), readOnly: false)
                try? box.store([r.uid], "+FLAGS", "\\Answered")
            }
            if !cfg.isGmail {                 // Gmail files sent mail itself
                if let sent = try? special(box, "sent", gmail: false) { try? box.append(sent, flags: "\\Seen", message: msg.data()) }
            }
        }
    }
}
