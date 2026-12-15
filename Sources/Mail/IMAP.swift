import Foundation

/// IMAP, as much of it as nanocode's mailbox uses (Python's imaplib there): log in, folders and their counts, search,
/// fetch, flags and labels, move, append. One connection for one job.
final class IMAPClient {
    /// One server answer: its text and the literals ({n} bytes) inside it, in order.
    struct Response {
        enum Part { case text(String), literal(Data) }
        var parts: [Part] = []
        var text: String { parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: " ") }
        /// Each literal with the text just before it ("… BODY[TEXT]<0> {1500}").
        var literals: [(label: String, data: Data)] {
            var out: [(String, Data)] = []
            var last = ""
            for p in parts {
                switch p {
                case .text(let t): last = t
                case .literal(let d): out.append((last, d))
                }
            }
            return out
        }
    }

    struct Folder {
        let name: String      // as the server calls it (modified UTF-7)
        let flags: String
        var display: String { IMAPClient.decodeFolder(name) }
    }

    private let socket: MailSocket
    private var tagCount = 0
    private(set) var capabilities: Set<String> = []

    init(host: String, port: Int, user: String, password: String) throws {
        do {
            socket = try MailSocket(host: host, port: port, tls: true)
            _ = try socket.readLine()                                  // * OK greeting
            try run("LOGIN", .text(Self.quote(user) + " "), .string(password))
        } catch let e as MailSocket.Failure {
            throw MailSocket.Failure(message: "couldn't log in to \(host): \(e.message)")
        }
        // servers (Gmail, Dovecot) list MOVE and UIDPLUS only once you're logged in
        if let caps = try? run("CAPABILITY").untagged.first(where: { $0.text.uppercased().hasPrefix("* CAPABILITY") }) {
            capabilities = Set(caps.text.uppercased().split(separator: " ").map(String.init))
        }
    }

    func logout() {
        _ = try? run("LOGOUT")
        socket.close()
    }

    deinit { socket.close() }

    // MARK: Commands

    enum Arg { case text(String), string(String), literal(Data) }

    /// Sends a command (its arguments as text, quoted strings or literals) and reads up to its tagged answer.
    @discardableResult
    func run(_ command: String, _ args: Arg...) throws -> (untagged: [Response], status: String) {
        try run(command, args)
    }

    @discardableResult
    func run(_ command: String, _ args: [Arg]) throws -> (untagged: [Response], status: String) {
        tagCount += 1
        let tag = String(format: "N%03d", tagCount)
        var pending: [Data] = []        // what goes after each literal's "+"
        var line = Data((tag + " " + command).utf8)
        for (i, a) in args.enumerated() {
            if i == 0 { line.append(contentsOf: Array(" ".utf8)) }
            switch a {
            case .text(let t): line.append(Data(t.utf8))
            case .string(let s):
                if s.utf8.contains(where: { $0 > 126 || $0 < 32 }) {
                    let d = Data(s.utf8)
                    line.append(Data("{\(d.count)}".utf8))
                    pending.append(line)
                    line = d
                } else {
                    line.append(Data(Self.quote(s).utf8))
                }
            case .literal(let d):
                line.append(Data("{\(d.count)}".utf8))
                pending.append(line)
                line = d
            }
        }
        // the parts: each one but the last waits for the server's "+ go ahead"
        let chunks = pending + [line]
        try socket.write(chunks[0] + Data([13, 10]))
        var next = 1
        var untagged: [Response] = []
        while true {
            let r = try readResponse()
            let t = r.text
            if t.hasPrefix("+") {
                guard next < chunks.count else { continue }
                try socket.write(chunks[next] + Data([13, 10]))
                next += 1
                continue
            }
            if t.hasPrefix(tag + " ") {
                let status = String(t.dropFirst(tag.count + 1))
                if status.uppercased().hasPrefix("OK") { return (untagged, status) }
                throw MailSocket.Failure(message: "the mail server refused \(command.split(separator: " ").first ?? ""): "
                                         + status.replacingOccurrences(of: #"^(NO|BAD)\s*"#, with: "", options: .regularExpression))
            }
            untagged.append(r)
        }
    }

    /// One response, with its literals read in.
    private func readResponse() throws -> Response {
        var r = Response()
        while true {
            let line = try socket.readLine().mailText
            if let m = line.range(of: #"\{(\d+)\+?\}$"#, options: .regularExpression),
               let n = Int(line[m].filter(\.isNumber)) {
                r.parts.append(.text(String(line[..<m.lowerBound])))
                r.parts.append(.literal(try socket.read(count: n)))
                continue
            }
            r.parts.append(.text(line))
            return r
        }
    }

    // MARK: Mailbox

    func folders() throws -> [Folder] {
        let out = try run("LIST", .text("\"\" \"*\""))
        return out.untagged.compactMap { r -> Folder? in
            let t = r.text
            guard t.uppercased().hasPrefix("* LIST") else { return nil }
            guard let open = t.firstIndex(of: "("), let close = t[open...].firstIndex(of: ")") else { return nil }
            let flags = String(t[t.index(after: open)..<close])
            if let lit = r.literals.first { return Folder(name: lit.data.mailText, flags: flags) }
            var rest = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
            // the delimiter: "/" or NIL
            if rest.hasPrefix("\"") {
                if let end = rest.dropFirst().range(of: "\"") { rest = String(rest[end.upperBound...]).trimmingCharacters(in: .whitespaces) }
            } else if rest.uppercased().hasPrefix("NIL") {
                rest = String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
            return Folder(name: Self.unquote(rest), flags: flags)
        }
    }

    func status(_ folder: String) throws -> (total: Int?, unread: Int?) {
        let out = try run("STATUS", .text(Self.quote(folder) + " (MESSAGES UNSEEN)"))
        let t = out.untagged.map(\.text).joined(separator: " ")
        func num(_ key: String) -> Int? {
            guard let r = t.range(of: key + #" (\d+)"#, options: .regularExpression) else { return nil }
            return Int(t[r].split(separator: " ").last ?? "")
        }
        return (num("MESSAGES"), num("UNSEEN"))
    }

    func select(_ folder: String, readOnly: Bool = true) throws {
        try run(readOnly ? "EXAMINE" : "SELECT", .text(Self.quote(folder)))
    }

    /// UIDs, oldest first. `criteria`: the SEARCH keys as text (and a UTF-8 string as a literal when it isn't ASCII).
    func search(_ criteria: [Arg]) throws -> [Int] {
        let out = try run("UID SEARCH", criteria)
        return out.untagged.filter { $0.text.uppercased().hasPrefix("* SEARCH") }
            .flatMap { $0.text.dropFirst(8).split(separator: " ").compactMap { Int($0) } }
            .sorted()
    }

    struct Fetched {
        let uid: Int
        let flags: String
        let literals: [(label: String, data: Data)]
        func part(_ key: String) -> Data? { literals.first { $0.label.uppercased().contains(key) }?.data }
    }

    func fetch(_ uids: [Int], _ items: String) throws -> [Fetched] {
        guard !uids.isEmpty else { return [] }
        let out = try run("UID FETCH", .text(uids.map(String.init).joined(separator: ",") + " " + items))
        return out.untagged.compactMap { r in
            let t = r.text
            guard t.uppercased().contains(" FETCH "),
                  let u = t.range(of: #"UID (\d+)"#, options: .regularExpression),
                  let uid = Int(t[u].dropFirst(4)) else { return nil }
            var flags = ""
            if let f = t.range(of: #"FLAGS \(([^)]*)\)"#, options: .regularExpression) {
                flags = String(t[f].dropFirst(7).dropLast())
            }
            return Fetched(uid: uid, flags: flags, literals: r.literals)
        }
    }

    func store(_ uids: [Int], _ change: String, _ value: String) throws {
        try run("UID STORE", .text(uids.map(String.init).joined(separator: ",") + " \(change) (\(value))"))
    }

    func move(_ uids: [Int], to folder: String) throws {
        let ids = uids.map(String.init).joined(separator: ",")
        if capabilities.contains("MOVE") {
            try run("UID MOVE", .text(ids + " " + Self.quote(folder)))
        } else {
            try run("UID COPY", .text(ids + " " + Self.quote(folder)))
            try store(uids, "+FLAGS", "\\Deleted")
            // only these, not other mail flagged deleted elsewhere
            if capabilities.contains("UIDPLUS") { try run("UID EXPUNGE", .text(ids)) } else { try run("EXPUNGE") }
        }
    }

    func append(_ folder: String, flags: String, message: Data) throws {
        try run("APPEND", .text(Self.quote(folder) + " (\(flags)) "), .literal(message))
    }

    // MARK: Strings

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("\""), t.hasSuffix("\""), t.count >= 2 else { return t }
        return String(t.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// A folder name as people read it: IMAP's modified UTF-7 ("&AOQ-" for ä) decoded.
    static func decodeFolder(_ name: String) -> String {
        guard name.contains("&") else { return name }
        var out = ""
        var i = name.startIndex
        while i < name.endIndex {
            let c = name[i]
            if c == "&", let end = name[i...].firstIndex(of: "-") {
                let chunk = name[name.index(after: i)..<end]
                if chunk.isEmpty { out += "&" } else {
                    var b64 = chunk.replacingOccurrences(of: ",", with: "/")
                    while b64.count % 4 != 0 { b64 += "=" }
                    if let d = Data(base64Encoded: b64) {
                        let units = stride(from: 0, to: d.count - 1, by: 2).map { UInt16(d[$0]) << 8 | UInt16(d[$0 + 1]) }
                        out += String(decoding: units, as: UTF16.self)
                    }
                }
                i = name.index(after: end)
            } else {
                out.append(c)
                i = name.index(after: i)
            }
        }
        return out
    }
}
