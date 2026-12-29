import Foundation
import UIKit
import PDFKit

/// The model's files (nanocode's read, write and edit tools), in a folder of the app's own: what it makes shows in
/// the chat as a card to open and share (Save to Files, AirDrop, Messages, Mail…), and can go with an email.
/// A .pdf is made from Markdown or HTML.
enum AgentFiles {
    static let names: Set<String> = ["read", "write", "edit"]

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Agent Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    struct Failure: Error { let message: String }

    static let schemas = [
        ToolSchema.make("read", "Read a file you made, with line numbers (a PDF's text too). A folder, or \".\", lists files.",
                        [("path", "string", ""), ("offset", "integer", "first line"), ("limit", "integer", "")], required: ["path"]),
        ToolSchema.make("write", "Create or overwrite a file; the user gets it in the chat to open or share. Any text file; a .pdf path makes a PDF from Markdown or HTML content.",
                        [("path", "string", "e.g. report.pdf"), ("content", "string", "")], required: ["path", "content"]),
        ToolSchema.make("edit", "Replace exact text in a file (read it first). old must be unique unless all is true.",
                        [("path", "string", ""), ("old", "string", ""), ("new", "string", ""), ("all", "boolean", "")], required: ["path", "old"]),
    ].joined(separator: "\n")

    static let rules = "- Your own scratch work (drafts, notes to yourself, things to try) goes under scratch/: each chat has its own.\n- Asked for a file (document, PDF, table, code), make it with write: it reaches the user in the chat. For a PDF, write a path ending in .pdf with the content in Markdown: the app makes the PDF itself, no code or other program is needed (you can't run code, and don't have to). Don't paste it into your answer too. To email it, put its path in email_send's attachments.\n"

    // MARK: Paths

    /// A path under the folder ("report.pdf", "notes/plan.md"); nothing outside it.
    static func resolve(_ raw: String) throws -> URL {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootPath = root.path
        if p.hasPrefix(rootPath) { p = String(p.dropFirst(rootPath.count)) }
        while p.hasPrefix("/") || p.hasPrefix("./") || p.hasPrefix("~/") { p = String(p.dropFirst(p.hasPrefix("/") ? 1 : 2)) }
        if p.isEmpty || p == "." { return root }
        var parts = p.split(separator: "/").map(String.init)
        // scratch/: the chat's own scratch folder (nanocode's .nanocode/scratch/<chat id>/)
        if parts.first == "scratch" { parts.insert(AgentContext.scratchID, at: 1) }
        guard !parts.contains(".."), !parts.contains(where: { $0.hasPrefix(".") && $0 != "." }) else {
            throw Failure(message: "\(raw): only files in your own folder (no .. or hidden names)")
        }
        return parts.filter { $0 != "." }.reduce(root) { $0.appendingPathComponent($1) }
    }

    /// The chat's scratch folder, and what's in it (for Session Info).
    static func scratch(_ id: String) -> URL { root.appendingPathComponent("scratch", isDirectory: true).appendingPathComponent(id, isDirectory: true) }

    static func scratchFiles(_ id: String) -> [String] {
        let base = scratch(id)
        let all = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
        return all.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { String($0.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1)) }.sorted()
    }

    /// A new chat's scratch (made before it was saved) becomes its own once it has an id; a chat left unsaved
    /// leaves nothing behind.
    static func adoptScratch(_ id: UUID) {
        let from = scratch("unsaved"), to = scratch(id.uuidString.lowercased())
        guard FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) else { return }
        try? FileManager.default.moveItem(at: from, to: to)
    }

    static func dropUnsavedScratch() { try? FileManager.default.removeItem(at: scratch("unsaved")) }

    static func relative(_ url: URL) -> String {
        let r = root.standardizedFileURL.path, u = url.standardizedFileURL.path
        return u.hasPrefix(r + "/") ? String(u.dropFirst(r.count + 1)) : url.lastPathComponent
    }

    struct Item: Identifiable, Hashable {
        let url: URL
        let size: Int
        let modified: Date
        var id: URL { url }
        var name: String { AgentFiles.relative(url) }
    }

    /// Every file, newest first.
    static func all() -> [Item] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        var out: [Item] = []
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard v?.isRegularFile == true else { continue }
            out.append(Item(url: u, size: v?.fileSize ?? 0, modified: v?.contentModificationDate ?? .distantPast))
        }
        return out.sorted { $0.modified > $1.modified }
    }

    static func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

    /// A file's text: a PDF's, or the file as text (nil when it's not text).
    static func text(of url: URL) -> String? {
        if url.pathExtension.lowercased() == "pdf" {
            guard let doc = PDFDocument(url: url) else { return nil }
            return (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n\n")
        }
        guard let d = try? Data(contentsOf: url) else { return nil }
        if d.prefix(4096).contains(0) { return nil }
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
    }

    // MARK: The tools

    /// Runs one call: (summary for the chat, text for the model).
    static func run(_ name: String, _ a: [String: Any], budget: Int) async throws -> (String, String) {
        // (a small model may say file, filename or name for path, and text or body for content)
        let raw = pathArg(a)
        let fm = FileManager.default
        switch name {
        case "read":
            let url = try resolve(raw.isEmpty ? "." : raw)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw Failure(message: "\(raw) doesn't exist. read \".\" lists your files.")
            }
            if isDir.boolValue {
                let items = all().filter { url == root || $0.url.path.hasPrefix(url.path + "/") }
                guard !items.isEmpty else { return ("Empty", "no files yet") }
                let list = items.prefix(300).map { "\($0.name)  (\(size($0.size)))" }.joined(separator: "\n")
                return ("\(items.count) file\(items.count == 1 ? "" : "s")", list)
            }
            guard let text = text(of: url) else {
                let n = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return ("Binary", "\(relative(url)) isn't text (\(size(n)))")
            }
            let lines = text.components(separatedBy: "\n")
            let start = max((intArg(a["offset"]) ?? 1) - 1, 0)
            let limit = min(max(intArg(a["limit"]) ?? 400, 1), 2000)
            guard start < max(lines.count, 1) else { throw Failure(message: "\(raw) has \(lines.count) lines") }
            var out = ""
            var last = start
            for i in start..<min(lines.count, start + limit) {
                let line = String(format: "%5d  ", i + 1) + lines[i]
                if out.count + line.count > min(budget, 12000) { break }
                out += line + "\n"
                last = i + 1
            }
            if last < lines.count { out += "[… \(lines.count - last) more lines: read with offset \(last + 1)]\n" }
            return ("\(lines.count) lines", out)

        case "write":
            guard !raw.isEmpty else { throw Failure(message: "write needs a path, e.g. report.md") }
            let url = try resolve(raw)
            guard url != root else { throw Failure(message: "give a file name, not the folder") }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { throw Failure(message: "\(raw) is a folder") }
            let content = fileText(a["content"] ?? a["text"] ?? a["body"], pdf: url.pathExtension.lowercased() == "pdf")
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(message: "write needs content: the whole text of the file (Markdown for a PDF)")
            }
            let existed = fm.fileExists(atPath: url.path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if url.pathExtension.lowercased() == "pdf" {
                let data = await MainActor.run { PDFMaker.make(content, title: url.deletingPathExtension().lastPathComponent) }
                guard !data.isEmpty else { throw Failure(message: "couldn't make the PDF") }
                try data.write(to: url, options: .atomic)
                let pages = PDFDocument(data: data)?.pageCount ?? 0
                return (existed ? "Updated" : "Created",
                        "wrote \(relative(url)) (PDF, \(pages) page\(pages == 1 ? "" : "s"), \(size(data.count))). The user has it in the chat to open, save or share.")
            }
            try Data(content.utf8).write(to: url, options: .atomic)
            let n = content.isEmpty ? 0 : content.components(separatedBy: "\n").count - (content.hasSuffix("\n") ? 1 : 0)
            return (existed ? "Updated" : "Created",
                    "wrote \(relative(url)) (\(n) lines, \(size(content.utf8.count))). The user has it in the chat to open, save or share.")

        case "edit":
            let url = try resolve(raw)
            guard fm.fileExists(atPath: url.path), url != root else { throw Failure(message: "\(raw) doesn't exist. read \".\" lists your files.") }
            guard url.pathExtension.lowercased() != "pdf" else { throw Failure(message: "a PDF can't be edited: write it again with the whole content") }
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw Failure(message: "\(raw) isn't a text file") }
            let old = a["old"] as? String ?? "", new = a["new"] as? String ?? ""
            guard !old.isEmpty else { throw Failure(message: "edit needs `old`: the exact text to replace") }
            let count = text.components(separatedBy: old).count - 1
            guard count > 0 else { throw Failure(message: "`old` isn't in \(raw): read it and copy the text exactly (indentation too)") }
            let every = a["all"] as? Bool ?? false
            guard count == 1 || every else { throw Failure(message: "`old` is in \(raw) \(count) times: give more of the text around it, or all=true") }
            let out = every ? text.replacingOccurrences(of: old, with: new) : text.replacingCharacters(in: text.range(of: old)!, with: new)
            try Data(out.utf8).write(to: url, options: .atomic)
            return ("Edited", "edited \(relative(url)): \(every ? count : 1) replacement\((every ? count : 1) == 1 ? "" : "s")")

        default:
            throw Failure(message: "no tool called \(name)")
        }
    }

    private static func intArg(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Markdown (or HTML) made into an A4 PDF, laid out by the system's printing.
@MainActor
enum PDFMaker {
    static func make(_ content: String, title: String) -> Data {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHTML = trimmed.hasPrefix("<") && trimmed.range(of: #"</(p|div|h[1-6]|table|ul|ol|body|html|span|br)>"#, options: [.regularExpression, .caseInsensitive]) != nil
        let body = isHTML ? trimmed : MarkdownHTML.convert(trimmed)
        let style = """
        <style>body{font:11pt -apple-system,Helvetica,sans-serif;color:#1d1d1f;line-height:1.45}
        h1{font-size:20pt;margin:0 0 10pt}h2{font-size:15pt;margin:16pt 0 6pt}h3{font-size:12.5pt;margin:12pt 0 4pt}
        p{margin:0 0 8pt}ul,ol{margin:0 0 8pt;padding-left:18pt}li{margin:2pt 0}
        code{font:9.5pt Menlo,monospace;background:#f2f2f4;padding:1pt 3pt;border-radius:3pt}
        pre{font:9pt Menlo,monospace;background:#f5f5f7;padding:8pt;border-radius:4pt;white-space:pre-wrap}
        pre code{background:none;padding:0}blockquote{margin:0 0 8pt;padding-left:10pt;border-left:3pt solid #ddd;color:#555}
        table{border-collapse:collapse;margin:0 0 10pt;width:100%}th,td{border:1px solid #c8c8cc;padding:4pt 6pt;text-align:left;vertical-align:top}
        th{background:#f2f2f4}hr{border:none;border-top:1px solid #ccc;margin:12pt 0}
        li.task{list-style:none;margin-left:-14pt}.cb{display:inline-block;width:9pt;height:9pt;border:1px solid #888;border-radius:2pt;margin-right:5pt;vertical-align:-1pt;font-size:8pt;line-height:9pt;text-align:center}a{color:#c0392b}</style>
        """
        let html = isHTML && trimmed.lowercased().contains("<html")
            ? trimmed.replacingOccurrences(of: "<head>", with: "<head>" + style, options: .caseInsensitive)
            : "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(MarkdownHTML.escape(title))</title>\(style)</head><body>\(body)</body></html>"

        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)      // A4
        let margin: CGFloat = 48
        renderer.setValue(page, forKey: "paperRect")
        renderer.setValue(page.insetBy(dx: margin, dy: margin), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "nanolocal"])
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: max(renderer.numberOfPages, 1)))
        for i in 0..<max(renderer.numberOfPages, 1) {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }
}

/// The Markdown a model writes, as HTML: headings, paragraphs, lists (and checklists), quotes, code, tables, rules,
/// bold, italic, code spans and links.
extension AgentFiles {
    /// The file a call names (path, file, filename or name).
    static func pathArg(_ a: [String: Any]) -> String {
        ((a["path"] ?? a["file"] ?? a["filename"] ?? a["name"]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A file's text as a small model sends it, set right: a list of lines is joined; escaped twice (a literal \n
    /// and no real line break) it's unescaped; a PDF's Markdown wrapped whole in a ``` fence comes out of it.
    static func fileText(_ value: Any?, pdf: Bool) -> String {
        var t = (value as? [Any])?.map { "\($0)" }.joined(separator: "\n") ?? (value as? String) ?? ""
        if !t.contains("\n"), t.components(separatedBy: "\\n").count > 2 {
            t = t.replacingOccurrences(of: "\\r\\n", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\\"", with: "\"")
        }
        if pdf {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), let nl = trimmed.firstIndex(of: "\n") {
                let inner = trimmed[trimmed.index(after: nl)...].dropLast(3)
                if !inner.contains("```") { t = String(inner) }
            }
        }
        return t
    }
}

enum MarkdownHTML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Markdown's escapes: \* \_ \# \[ … are the character itself (as an entity, so no rule after takes it as
    /// emphasis or a link). The text is HTML-escaped already: \&lt; is "<".
    static func backslashes(_ t: String) -> String {
        guard t.contains("\\") else { return t }
        var out = ""
        var it = t.makeIterator()
        while let ch = it.next() {
            guard ch == "\\" else { out.append(ch); continue }
            guard let n = it.next() else { out.append(ch); break }
            if n == "&" {                                     // \&lt; \&gt; \&amp; \&quot;: the entity alone
                out.append(n)
            } else if let a = n.asciiValue, (33...47).contains(a) || (58...64).contains(a) || (91...96).contains(a) || (123...126).contains(a) {
                out += "&#\(a);"
            } else {
                out.append(ch); out.append(n)
            }
        }
        return out
    }

    static func inline(_ s: String) -> String {
        var out = ""
        // code spans first, so nothing inside them is touched
        let parts = s.components(separatedBy: "`")
        for (i, part) in parts.enumerated() {
            if i % 2 == 1 && i < parts.count - 1 { out += "<code>" + escape(part) + "</code>"; continue }
            var t = backslashes(escape(i % 2 == 1 ? "`" + part : part))
            t = t.replacingOccurrences(of: #"!?\[([^\]]+)\]\((https?://[^)\s]+)\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
            t = t.replacingOccurrences(of: #"\*\*(.+?)\*\*|__(.+?)__"#, with: "<b>$1$2</b>", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])|(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)"#, with: "<i>$1$2</i>", options: .regularExpression)
            t = t.replacingOccurrences(of: #"~~(.+?)~~"#, with: "<s>$1</s>", options: .regularExpression)
            out += t
        }
        return out
    }

    static func convert(_ md: String) -> String {
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var html = ""
        var para: [String] = []
        var i = 0
        func flush() { if !para.isEmpty { html += "<p>" + para.map(inline).joined(separator: "<br>") + "</p>\n"; para = [] } }
        func cells(_ l: String) -> [String] {
            var t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func isList(_ l: String) -> (ordered: Bool, text: String, indent: Int, number: Int)? {
            let indent = l.prefix { $0 == " " }.count + l.prefix { $0 == "\t" }.count * 4
            let t = l.trimmingCharacters(in: .whitespaces)
            if let r = t.range(of: #"^[-*+]\s+"#, options: .regularExpression) { return (false, String(t[r.upperBound...]), indent, 1) }
            if let r = t.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                return (true, String(t[r.upperBound...]), indent, Int(t.prefix { $0.isNumber }) ?? 1)
            }
            return nil
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                html += "<pre><code>" + escape(code.joined(separator: "\n")) + "</code></pre>\n"
                i += 1
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if let r = t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = t[r].filter { $0 == "#" }.count
                html += "<h\(level)>" + inline(String(t[r.upperBound...]).replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)) + "</h\(level)>\n"
                i += 1
                continue
            }
            if t.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil { flush(); html += "<hr>\n"; i += 1; continue }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                html += "<blockquote>" + convert(q.joined(separator: "\n")) + "</blockquote>\n"
                continue
            }
            // a table: a header row, then | --- | --- |
            if t.contains("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?$"#, options: .regularExpression) != nil {
                flush()
                html += "<table><tr>" + cells(t).map { "<th>" + inline($0) + "</th>" }.joined() + "</tr>\n"
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    html += "<tr>" + cells(lines[i]).map { "<td>" + inline($0) + "</td>" }.joined() + "</tr>\n"
                    i += 1
                }
                html += "</table>\n"
                continue
            }
            if let first = isList(line) {
                flush()
                // nested lists by indent
                var stack: [(Bool, Int)] = []
                while i < lines.count {
                    // blank lines between items (models write "1. a", a blank line, "2. b"): still the one list
                    if lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        var j = i
                        while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                        if j < lines.count, isList(lines[j]) != nil { i = j; continue }
                        break
                    }
                    guard let item = isList(lines[i]) else { break }
                    if stack.isEmpty || item.indent > stack.last!.1 + 1 {
                        html += item.ordered ? (item.number != 1 ? "<ol start=\"\(item.number)\">" : "<ol>") : "<ul>"
                        stack.append((item.ordered, item.indent))
                    } else {
                        while let top = stack.last, item.indent < top.1 - 1, stack.count > 1 {
                            html += top.0 ? "</ol>" : "</ul>"
                            stack.removeLast()
                        }
                        // the same level, the other kind (bullets after numbers): a list of its own
                        if let top = stack.last, top.0 != item.ordered {
                            html += top.0 ? "</ol>" : "</ul>"
                            stack.removeLast()
                            html += item.ordered ? (item.number != 1 ? "<ol start=\"\(item.number)\">" : "<ol>") : "<ul>"
                            stack.append((item.ordered, item.indent))
                        }
                    }
                    // lines under an item, indented and not items themselves, go on with it
                    var text = item.text
                    while i + 1 < lines.count, isList(lines[i + 1]) == nil,
                          !lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty,
                          lines[i + 1].prefix(while: { $0 == " " || $0 == "\t" }).count >= 2 {
                        text += " " + lines[i + 1].trimmingCharacters(in: .whitespaces)
                        i += 1
                    }
                    if text.hasPrefix("[ ] ") {
                        html += "<li class=\"task\"><span class=\"cb\"></span>" + inline(String(text.dropFirst(4))) + "</li>"
                    } else if text.lowercased().hasPrefix("[x] ") {
                        html += "<li class=\"task\"><span class=\"cb\">✓</span>" + inline(String(text.dropFirst(4))) + "</li>"
                    } else {
                        html += "<li>" + inline(text) + "</li>"
                    }
                    i += 1
                }
                while let top = stack.popLast() { html += top.0 ? "</ol>" : "</ul>" }
                html += "\n"
                _ = first
                continue
            }
            para.append(t)
            i += 1
        }
        flush()
        return html
    }
}
