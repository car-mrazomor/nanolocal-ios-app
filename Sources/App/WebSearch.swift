import Foundation

/// A page a web answer was based on.
struct WebSource: Codable, Hashable {
    let title: String
    let url: String
    var host: String { URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? url }
}

/// The web for the model's tools, as nanocode's web_search and web_fetch do it: DuckDuckGo's plain HTML results (Bing
/// when that gives nothing), and pages read as text. Only the model's own tool calls use it (Settings → Web tools).
enum WebSearch {
    struct Result { let title: String; let url: String; let snippet: String }

    private static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static func fetch(_ url: URL, timeout: TimeInterval = 10) async -> (String, String?)? {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let type = http.value(forHTTPHeaderField: "Content-Type")
        if let type, !(type.contains("html") || type.contains("text")) { return nil }
        let body = data.prefix(3_000_000)
        // the page's own character set when it names one (windows-1251, iso-8859-2…), else UTF-8
        var encoding = String.Encoding.utf8
        if let name = (type ?? "").components(separatedBy: "charset=").dropFirst().first?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ;")).components(separatedBy: ";").first, !name.isEmpty {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId { encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)) }
        }
        let text = String(data: body, encoding: encoding) ?? String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
        return (text, http.url?.absoluteString)
    }

    static func search(_ query: String) async -> [Result] {
        // every byte but plain ASCII letters and digits encoded (so "čevapi" works too)
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let q = query.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
        if let u = URL(string: "https://html.duckduckgo.com/html/?q=" + q), let (html, _) = await fetch(u) {
            let found = duckDuckGo(html)
            if !found.isEmpty { return found }
        }
        if let u = URL(string: "https://www.bing.com/search?setlang=en&q=" + q), let (html, _) = await fetch(u) {
            return bing(html)
        }
        return []
    }

    /// A page as readable text, with its title.
    static func read(_ url: URL) async -> (title: String, text: String)? {
        guard let (html, _) = await fetch(url, timeout: 12) else { return nil }
        let title = matches(#"<title[^>]*>([\s\S]*?)</title>"#, in: html).first.map { plain($0[1]) } ?? ""
        return (title, pageText(html))
    }

    // MARK: Results pages

    static func duckDuckGo(_ html: String) -> [Result] {
        var out: [Result] = []
        let links = matches(#"<a\b[^>]*class="[^"]*result__a[^"]*"[^>]*>([\s\S]*?)</a>"#, in: html)
        for m in links {
            guard let tag = m.first, let href = attribute("href", in: tag) else { continue }
            let url = cleanURL(href)
            guard url.hasPrefix("http"), !url.contains("duckduckgo.com/y.js"), !out.contains(where: { $0.url == url }) else { continue }
            var snippet = ""
            if let start = html.range(of: tag)?.upperBound,
               let s = matches(#"class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)</a>"#, in: String(html[start...].prefix(4000))).first {
                snippet = plain(s[1])
            }
            out.append(Result(title: plain(m[1]), url: url, snippet: snippet))
            if out.count >= 8 { break }
        }
        return out
    }

    static func bing(_ html: String) -> [Result] {
        var out: [Result] = []
        for block in matches(#"<li class="b_algo"[\s\S]*?</li>"#, in: html) {
            let b = block[0]
            guard let a = matches(#"<h2[^>]*>\s*<a\b([^>]*)>([\s\S]*?)</a>"#, in: b).first,
                  let href = attribute("href", in: a[1]) else { continue }
            let snippet = matches(#"<p\b[^>]*>([\s\S]*?)</p>"#, in: b).first.map { plain($0[1]) } ?? ""
            out.append(Result(title: plain(a[2]), url: cleanURL(href), snippet: snippet))
            if out.count >= 8 { break }
        }
        return out
    }

    /// DuckDuckGo's and Bing's redirects to the page itself.
    static func cleanURL(_ raw: String) -> String {
        let href = decodeEntities(raw.hasPrefix("//") ? "https:" + raw : raw)
        guard let c = URLComponents(string: href) else { return href }
        if let u = c.queryItems?.first(where: { $0.name == "uddg" })?.value { return u }
        if c.host?.hasSuffix("bing.com") == true, c.path.hasPrefix("/ck/"),
           let u = c.queryItems?.first(where: { $0.name == "u" })?.value, u.hasPrefix("a1") {
            var b = String(u.dropFirst(2)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            b += String(repeating: "=", count: (4 - b.count % 4) % 4)
            if let d = Data(base64Encoded: b), let s = String(data: d, encoding: .utf8) { return s }
        }
        return href
    }

    // MARK: Page text

    /// Readable text from a page: no scripts, styles or menus; line breaks at blocks; the article when there is one.
    static func pageText(_ html: String) -> String {
        var s = html
        for tag in ["script", "style", "noscript", "svg", "template", "iframe", "head", "nav", "footer", "form", "select", "button", "aside"] {
            s = s.replacingOccurrences(of: "<\(tag)\\b[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        if let main = matches(#"<(article|main)\b[^>]*>([\s\S]*?)</\1>"#, in: s).max(by: { $0[2].count < $1[2].count }),
           main[2].count > 2000 {
            s = main[2]
        }
        s = s.replacingOccurrences(of: #"</?(p|div|br|li|tr|h[1-6]|pre|table|ul|ol|blockquote|section|dd|dt|hr)\b[^>]*>"#,
                                   with: "\n", options: [.regularExpression, .caseInsensitive])
        s = plain(s, keepLines: true)
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count > 2 }
        return lines.joined(separator: "\n")
    }

    static func plain(_ html: String, keepLines: Bool = false) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = decodeEntities(s)
        if keepLines {
            return s.replacingOccurrences(of: "[ \\t\\r\\f]+", with: " ", options: .regularExpression)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        // &amp; last: "&amp;lt;" is the text "&lt;", not "<"
        for (k, v) in ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'",
                       "&apos;": "'", "&nbsp;": " ", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…",
                       "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        for m in matches(#"&#(x?)([0-9a-fA-F]+);"#, in: out).reversed() {
            if let n = UInt32(m[2], radix: m[1].isEmpty ? 10 : 16), let u = Unicode.Scalar(n) {
                out = out.replacingOccurrences(of: m[0], with: String(Character(u)))
            }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Helpers

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
            (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        matches(name + #"\s*=\s*"([^"]*)""#, in: tag).first?[1]
    }
}
