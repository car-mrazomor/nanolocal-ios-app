import Foundation

/// Email messages: read (headers, encoded words, multipart, base64 and quoted-printable, charsets, attachments) and
/// written (UTF-8 text, quoted-printable). What Python's email package does for nanokit/email.py.
struct MIMEPart {
    var headers: [(name: String, value: String)] = []
    var body = Data()             // decoded (transfer encoding undone)
    var children: [MIMEPart] = []

    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map { MIME.decodeWords($0.value) }
    }
    func rawHeader(_ name: String) -> String? { headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }

    var contentType: String { MIME.mainValue(rawHeader("Content-Type") ?? "text/plain").lowercased() }
    func param(_ key: String, of header: String = "Content-Type") -> String? { MIME.param(key, in: rawHeader(header) ?? "") }
    var filename: String? { param("filename", of: "Content-Disposition") ?? param("name") }
    var isAttachment: Bool {
        let d = MIME.mainValue(rawHeader("Content-Disposition") ?? "").lowercased()
        if d == "attachment" { return true }
        if contentType.hasPrefix("multipart/") { return false }
        if contentType == "text/plain" || contentType == "text/html" { return filename != nil && d != "inline" ? true : false }
        return filename != nil || !contentType.hasPrefix("text/")
    }

    /// The text of a text part, in its charset.
    var text: String { MIME.decode(body, charset: param("charset")) }

    /// Every leaf part, in order.
    var leaves: [MIMEPart] { children.isEmpty ? [self] : children.flatMap(\.leaves) }

    /// The body to show, as get_body(preferencelist=("plain", "html")): the plain text if there is one, else the HTML.
    var textBody: MIMEPart? {
        let candidates = leaves.filter { !$0.isAttachment && ($0.contentType == "text/plain" || $0.contentType == "text/html") }
        return candidates.first { $0.contentType == "text/plain" } ?? candidates.first
    }
    var htmlBody: MIMEPart? { leaves.first { !$0.isAttachment && $0.contentType == "text/html" } }
    var attachments: [MIMEPart] { leaves.filter(\.isAttachment) }
}

enum MIME {
    // MARK: Reading

    static func parse(_ data: Data) -> MIMEPart {
        let (headText, bodyData) = split(data)
        var part = MIMEPart(headers: headers(headText))
        let type = part.contentType
        if type.hasPrefix("multipart/"), let boundary = part.param("boundary") {
            part.children = multipart(bodyData, boundary: boundary).map(parse)
        } else if type == "message/rfc822" {
            part.children = [parse(bodyData)]
            part.body = bodyData
        } else {
            part.body = transferDecode(bodyData, encoding: part.rawHeader("Content-Transfer-Encoding") ?? "")
        }
        return part
    }

    /// Headers and body: at the first empty line.
    static func split(_ data: Data) -> (String, Data) {
        for sep in [Data([13, 10, 13, 10]), Data([10, 10])] {
            if let r = data.firstRange(of: sep) {
                return (String(decoding: data[data.startIndex..<r.lowerBound], as: UTF8.self), Data(data[r.upperBound...]))
            }
        }
        return (String(decoding: data, as: UTF8.self), Data())
    }

    static func headers(_ text: String) -> [(name: String, value: String)] {
        var out: [(String, String)] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if let f = line.first, f == " " || f == "\t", !out.isEmpty {
                out[out.count - 1].1 += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                out.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                            String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    static func multipart(_ body: Data, boundary: String) -> [Data] {
        let marker = Data(("--" + boundary).utf8)
        var parts: [Data] = []
        var search = body.startIndex
        var start: Data.Index?
        while let r = body.range(of: marker, in: search..<body.endIndex) {
            // a boundary only at the start of a line
            let atLineStart = r.lowerBound == body.startIndex || body[body.index(before: r.lowerBound)] == 10
            if atLineStart {
                if let s = start {
                    var end = r.lowerBound
                    if end > s, body[body.index(before: end)] == 10 { end = body.index(before: end) }
                    if end > s, body[body.index(before: end)] == 13 { end = body.index(before: end) }
                    parts.append(Data(body[s..<end]))
                }
                let after = r.upperBound
                if body[after...].starts(with: Data("--".utf8)) { break }       // the closing boundary
                // past the rest of the boundary's line
                if let nl = body[after...].firstIndex(of: 10) { start = body.index(after: nl) } else { break }
            }
            search = r.upperBound
        }
        return parts
    }

    static func transferDecode(_ data: Data, encoding: String) -> Data {
        switch encoding.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64":
            let clean = String(decoding: data, as: UTF8.self).filter { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=" }
            var s = clean
            while s.count % 4 != 0 { s += "=" }
            return Data(base64Encoded: s, options: .ignoreUnknownCharacters) ?? Data(base64Encoded: String(s.prefix(s.count / 4 * 4))) ?? Data()
        case "quoted-printable": return quotedPrintable(data)
        default: return data
        }
    }

    static func quotedPrintable(_ data: Data, underscores: Bool = false) -> Data {
        var out = Data()
        let b = [UInt8](data)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: return c - 48; case 65...70: return c - 55; case 97...102: return c - 87; default: return nil }
        }
        while i < b.count {
            let c = b[i]
            if c == 61 {                                   // =
                if i + 2 < b.count || i + 2 == b.count {
                    if i + 1 < b.count, b[i + 1] == 13 || b[i + 1] == 10 {   // a soft line break
                        i += b[i + 1] == 13 && i + 2 < b.count && b[i + 2] == 10 ? 3 : 2
                        continue
                    }
                    if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) {
                        out.append(h << 4 | l)
                        i += 3
                        continue
                    }
                }
                out.append(c)
            } else if underscores && c == 95 {
                out.append(32)
            } else {
                out.append(c)
            }
            i += 1
        }
        return out
    }

    /// Text in a charset (UTF-8 when it's missing or unknown).
    static func decode(_ data: Data, charset: String?) -> String {
        if let cs = charset?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased(), !cs.isEmpty, cs != "utf-8", cs != "us-ascii" {
            let cf = CFStringConvertIANACharSetNameToEncoding(cs as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// =?utf-8?B?…?= and =?iso-8859-1?Q?…?= words in a header, decoded (the space between two of them goes).
    static func decodeWords(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        let pattern = #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return value }
        let ns = value as NSString
        var out = ""
        var last = 0
        var lastWasWord = false
        for m in re.matches(in: value, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            if !(lastWasWord && between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { out += between }
            let charset = ns.substring(with: m.range(at: 1)).components(separatedBy: "*").first ?? "utf-8"
            let kind = ns.substring(with: m.range(at: 2)).uppercased()
            let text = ns.substring(with: m.range(at: 3))
            let bytes = kind == "B" ? transferDecode(Data(text.utf8), encoding: "base64") : quotedPrintable(Data(text.utf8), underscores: true)
            out += decode(bytes, charset: charset)
            last = m.range.location + m.range.length
            lastWasWord = true
        }
        out += ns.substring(from: last)
        return out
    }

    /// "text/plain; charset=utf-8" → "text/plain".
    static func mainValue(_ header: String) -> String {
        header.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// A parameter of a header, also as RFC 2231 has it (name*=utf-8''…, name*0*=…).
    static func param(_ key: String, in header: String) -> String? {
        var plain: String?
        var pieces: [(Int, String, Bool)] = []
        for item in header.split(separator: ";").dropFirst() {
            let kv = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let k = kv[0].lowercased()
            var v = kv[1]
            if v.hasPrefix("\""), v.hasSuffix("\""), v.count >= 2 { v = String(v.dropFirst().dropLast()) }
            if k == key { plain = v; continue }
            guard k.hasPrefix(key + "*") else { continue }
            let rest = k.dropFirst(key.count + 1)
            let encoded = rest.hasSuffix("*") || rest.isEmpty
            let n = Int(rest.replacingOccurrences(of: "*", with: "")) ?? 0
            pieces.append((n, v, encoded))
        }
        if !pieces.isEmpty {
            pieces.sort { $0.0 < $1.0 }
            var charset = "utf-8"
            var bytes = Data()
            for (i, p) in pieces.enumerated() {
                var v = p.1
                if i == 0, p.2, let a = v.firstIndex(of: "'"), let b = v[v.index(after: a)...].firstIndex(of: "'") {
                    charset = String(v[..<a]).isEmpty ? "utf-8" : String(v[..<a])
                    v = String(v[v.index(after: b)...])
                }
                bytes += p.2 ? (v.removingPercentEncoding.map { Data($0.utf8) } ?? percentBytes(v)) : Data(v.utf8)
            }
            return decode(bytes, charset: charset)
        }
        return plain.map(decodeWords)
    }

    private static func percentBytes(_ s: String) -> Data {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "%", let end = s.index(i, offsetBy: 3, limitedBy: s.endIndex), let b = UInt8(s[s.index(after: i)..<end], radix: 16) {
                out.append(b); i = end
            } else { out.append(contentsOf: Array(String(s[i]).utf8)); i = s.index(after: i) }
        }
        return out
    }

    // MARK: Addresses and dates

    struct Address: Equatable, Hashable {
        var name: String
        var address: String
        /// "Ana <ana@x.com>", or the bare address when the name is only its first part.
        var display: String {
            name.isEmpty || name == address || name == address.split(separator: "@").first.map(String.init) ? address : "\(name) <\(address)>"
        }
        var short: String { name.isEmpty ? address : name }
    }

    /// "Ana <ana@x.com>, bo@y.org" → the addresses (commas inside quotes kept).
    static func addresses(_ value: String) -> [Address] {
        var items: [String] = []
        var cur = ""
        var quoted = false, angle = false
        for c in decodeWords(value) {
            if c == "\"" { quoted.toggle() }
            if c == "<" { angle = true }
            if c == ">" { angle = false }
            if c == "," && !quoted && !angle { items.append(cur); cur = "" } else { cur.append(c) }
        }
        items.append(cur)
        return items.compactMap { item in
            let t = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            if let lt = t.lastIndex(of: "<"), let gt = t.lastIndex(of: ">"), lt < gt {
                let addr = String(t[t.index(after: lt)..<gt]).trimmingCharacters(in: .whitespaces)
                var name = String(t[..<lt]).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
                name = name.replacingOccurrences(of: "\\\"", with: "\"")
                return Address(name: name.isEmpty ? (addr.split(separator: "@").first.map(String.init) ?? addr) : name, address: addr)
            }
            let addr = t.replacingOccurrences(of: #"\s*\(.*\)\s*"#, with: "", options: .regularExpression)
            return Address(name: addr.split(separator: "@").first.map(String.init) ?? addr, address: addr)
        }
    }

    private static let dateFormats: [DateFormatter] = ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z",
                                                        "d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss"].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }

    /// A Date header, as tolerant as email.utils is (no weekday, a (comment), zone names).
    static func date(_ value: String?) -> Date? {
        guard var s = value?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
        if let comma = s.firstIndex(of: ","), s.distance(from: s.startIndex, to: comma) <= 4 { s = String(s[s.index(after: comma)...]) }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        for (k, v) in [" UT": " +0000", " GMT": " +0000", " UTC": " +0000", " EST": " -0500", " EDT": " -0400",
                       " CST": " -0600", " CDT": " -0500", " MST": " -0700", " MDT": " -0600", " PST": " -0800", " PDT": " -0700"]
            where s.hasSuffix(k) { s = String(s.dropLast(k.count)) + v }
        for f in dateFormats { if let d = f.date(from: s) { return d } }
        return nil
    }

    // MARK: Writing

    struct Outgoing {
        var from: String
        var to: String
        var cc = ""
        var subject = ""
        var body = ""
        var inReplyTo: String?
        var references: String?
        /// Files that go with it (name, bytes, content type).
        var attachments: [(name: String, data: Data, type: String)] = []
        let messageID = "<\(UUID().uuidString.lowercased())@nanolocal>"

        var recipients: [String] { (MIME.addresses(to) + MIME.addresses(cc)).map(\.address) }

        func data() -> Data {
            var h: [String] = []
            h.append("From: " + MIME.encodeAddresses(from))
            h.append("To: " + MIME.encodeAddresses(to))
            if !cc.trimmingCharacters(in: .whitespaces).isEmpty { h.append("Cc: " + MIME.encodeAddresses(cc)) }
            h.append("Subject: " + MIME.encodeWord(subject))
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
            h.append("Date: " + df.string(from: Date()))
            h.append("Message-ID: " + messageID)
            if let r = inReplyTo, !r.isEmpty { h.append("In-Reply-To: " + r) }
            if let r = references, !r.isEmpty { h.append("References: " + r) }
            h.append("MIME-Version: 1.0")
            let text = "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                + MIME.encodeQuotedPrintable(body)
            guard !attachments.isEmpty else { return Data((h.joined(separator: "\r\n") + "\r\n" + text).utf8) }
            // with files: multipart/mixed, the text first
            let boundary = "=_nanolocal_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            h.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
            var out = h.joined(separator: "\r\n") + "\r\n\r\nThis is a multi-part message in MIME format.\r\n"
            out += "--\(boundary)\r\n" + text + "\r\n"
            for a in attachments {
                let name = MIME.fileNameParams(a.name)
                out += "--\(boundary)\r\n"
                out += "Content-Type: \(a.type); \(name.plain.replacingOccurrences(of: "filename", with: "name"))\r\n"
                out += "Content-Disposition: attachment; \(name.disposition)\r\n"
                out += "Content-Transfer-Encoding: base64\r\n\r\n"
                out += a.data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + "\r\n"
            }
            out += "--\(boundary)--\r\n"
            return Data(out.utf8)
        }
    }

    /// A file name for the headers: plain when it's ASCII, else RFC 2231 (filename*=utf-8''…) with an encoded-word
    /// copy for old mail programs.
    static func fileNameParams(_ name: String) -> (plain: String, disposition: String) {
        let clean = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        if clean.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            return ("filename=\"\(clean)\"", "filename=\"\(clean)\"")
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&+-.^_`|~")
        let pct = clean.addingPercentEncoding(withAllowedCharacters: allowed) ?? clean
        let word = "=?utf-8?B?" + Data(clean.utf8).base64EncodedString() + "?="
        return ("filename=\"\(word)\"", "filename*=utf-8''\(pct); filename=\"\(word)\"")
    }

    static func encodeWord(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value > 126 || $0.value < 32 }) else { return s }
        // in pieces short enough for a header line, never splitting a character
        var words: [String] = []
        var cur = ""
        for ch in s {
            if (cur + String(ch)).utf8.count > 45 { words.append(cur); cur = "" }
            cur.append(ch)
        }
        if !cur.isEmpty { words.append(cur) }
        return words.map { "=?utf-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }.joined(separator: "\r\n ")
    }

    static func encodeAddresses(_ list: String) -> String {
        addresses(list).map { a in
            let named = !a.name.isEmpty && a.name != a.address.split(separator: "@").first.map(String.init)
            guard named else { return a.address }
            let name = a.name.unicodeScalars.contains { $0.value > 126 } ? encodeWord(a.name)
                : "\"" + a.name.replacingOccurrences(of: "\"", with: "'") + "\""
            return "\(name) <\(a.address)>"
        }.joined(separator: ", ")
    }

    static func encodeQuotedPrintable(_ text: String) -> String {
        var lines: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            var out = ""
            var len = 0
            let bytes = Array(line.utf8)
            for (i, b) in bytes.enumerated() {
                let last = i == bytes.count - 1
                var piece: String
                if (b >= 33 && b <= 126 && b != 61) || (b == 32 && !last) || (b == 9 && !last) {
                    piece = String(UnicodeScalar(b))
                } else {
                    piece = String(format: "=%02X", b)
                }
                if len + piece.count > 75 { out += "=\r\n"; len = 0 }
                out += piece
                len += piece.count
            }
            lines.append(out)
        }
        return lines.joined(separator: "\r\n")
    }
}
