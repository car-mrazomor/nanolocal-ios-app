import Foundation

/// Long links in a reply, shortened for the screen: an address has no spaces to break at, so a long one ran out of the
/// bubble. A link whose shown text is past `limit` characters shows as its start and "…" (without https:// and
/// www.); the link itself still opens the whole address. Every way a model writes one: [text](url), <url>, a bare
/// url (after a space, a colon, a |, inside **bold**…), and a url alone in `backticks`. Other code is left as it is.
enum LinkText {
    static let limit = 28
    /// In a table's cell, where a column has less room.
    static let cellLimit = 20

    static func shorten(_ md: String) -> String {
        guard md.contains("http") else { return md }
        var out: [String] = []
        var inFence = false
        for line in md.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inFence.toggle(); out.append(line); continue }
            out.append(inFence || !line.contains("http") ? line : shortenLine(line, limit: t.hasPrefix("|") ? cellLimit : limit))
        }
        return out.joined(separator: "\n")
    }

    /// One line: links outside `code`; a `url` alone in backticks is a link too.
    private static func shortenLine(_ line: String, limit: Int) -> String {
        let parts = line.components(separatedBy: "`")
        var out = ""
        for (i, part) in parts.enumerated() {
            let code = i % 2 == 1 && i < parts.count - 1
            if code {
                // `https://…` alone: shown as a link (code can't break either); other code as it is
                if part.count > limit, part.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil {
                    out += "[\(short(part, limit: limit))](\(part))"
                } else {
                    out += "`" + part + "`"
                }
            } else {
                if i % 2 == 1 { out += "`" }          // a ` never closed is text
                out += shortenText(part, limit: limit)
            }
        }
        return out
    }

    // [text](url) | <url> | a url (not inside a [text](…) target)
    private static let rx = try! NSRegularExpression(pattern:
        #"\[([^\]\n]+)\]\((https?://[^\s)]+)\)|<(https?://[^\s>]+)>|(?<!\]\()(https?://[^\s<>\]\)|`*"]+)"#)

    private static func shortenText(_ s: String, limit: Int) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let whole = ns.substring(with: m.range)
            last = m.range.location + m.range.length
            if m.range(at: 1).location != NSNotFound {
                let text = ns.substring(with: m.range(at: 1)), url = ns.substring(with: m.range(at: 2))
                out += text.count > limit ? "[\(short(text, limit: limit))](\(url))" : whole
            } else if m.range(at: 3).location != NSNotFound {
                let url = ns.substring(with: m.range(at: 3))
                out += "[\(short(url, limit: limit))](\(url))"           // <url>: a link either way
            } else {
                var url = ns.substring(with: m.range(at: 4))
                // the sentence's own . , ; : ! ? after it isn't the address's
                var tail = ""
                while let c = url.last, ".,;:!?'".contains(c) { tail = String(c) + tail; url.removeLast() }
                out += (url.count > limit ? "[\(short(url, limit: limit))](\(url))" : url) + tail
            }
        }
        out += ns.substring(from: last)
        return out
    }

    /// A link's shown text: without https:// and www., cut to `limit` with "…". ([ ] and ` would end the link's
    /// text or start code: they show as ·.)
    static func short(_ text: String, limit: Int = limit) -> String {
        var t = text.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        t = String(t.map { "[]`".contains($0) ? "·" : $0 })
        return t.count > limit ? String(t.prefix(limit - 1)) + "…" : t
    }
}
