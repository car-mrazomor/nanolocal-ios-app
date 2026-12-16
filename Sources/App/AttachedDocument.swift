import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A PDF (or plain text file) picked in Files, read on the iPhone: PDFKit gives each page's text, nothing leaves the
/// phone. The whole text is kept by page so that what fits the context can be chosen when the message is sent.
struct AttachedDocument: Equatable {
    let name: String
    let isPDF: Bool
    /// The text of each page; a plain text file is one page.
    let pages: [String]

    static let pageSeparator = "\n\n"
    static let defaultQuestion = "Summarize this document in 5 bullet points."

    /// The shown estimate of a text's length in tokens ("about").
    static func approxTokens(_ chars: Int) -> Int { (chars + 3) / 4 }

    var pageCount: Int { pages.count }

    struct Fit: Equatable {
        let text: String
        /// Whole pages included (a cut first page counts as 0).
        let pages: Int
        let truncated: Bool
        var approxTokens: Int { AttachedDocument.approxTokens(text.count) }
    }

    /// The document cut to at most `maxChars` characters: whole pages from the start while they fit, or the start of
    /// the first page (ended at a space) when not even that one does. A text file is cut the same way.
    func fitted(maxChars: Int) -> Fit {
        guard maxChars > 0 else { return Fit(text: "", pages: 0, truncated: true) }
        var parts: [String] = []
        var used = 0
        for page in pages {
            let add = page.count + (parts.isEmpty ? 0 : Self.pageSeparator.count)
            if used + add > maxChars { break }
            parts.append(page)
            used += add
        }
        if parts.count == pages.count {
            return Fit(text: parts.joined(separator: Self.pageSeparator), pages: parts.count, truncated: false)
        }
        if !parts.isEmpty, isPDF {
            return Fit(text: parts.joined(separator: Self.pageSeparator), pages: parts.count, truncated: true)
        }
        // Not even one page fits (or a text file is too long): its start, ended at a word.
        let whole = pages.joined(separator: Self.pageSeparator)
        var cut = String(whole.prefix(maxChars))
        if let space = cut.lastIndex(where: { $0 == " " || $0 == "\n" }), cut.distance(from: cut.startIndex, to: space) > maxChars / 2 {
            cut = String(cut[..<space])
        }
        return Fit(text: cut, pages: 0, truncated: true)
    }

    enum LoadError: LocalizedError {
        case unreadable(String)
        case noText(String)
        case notText(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "Could not open \(name)."
            case .noText(let name): return "No text found in \(name). Scanned pages are pictures; only PDFs with text can be read."
            case .notText(let name): return "\(name) can't be read here: PDFs, pictures and text files (code, Markdown, CSV…) can."
            }
        }
    }

    /// Reads the file picked in Files. Call it off the main thread: a long PDF takes a moment.
    static func load(from url: URL) throws -> AttachedDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        let isPDF = type?.conforms(to: .pdf) ?? (url.pathExtension.lowercased() == "pdf")

        var pages: [String] = []
        if isPDF {
            guard let pdf = PDFDocument(url: url) else { throw LoadError.unreadable(name) }
            for i in 0..<pdf.pageCount {
                pages.append(clean(pdf.page(at: i)?.string ?? ""))
            }
        } else {
            guard let data = try? Data(contentsOf: url) else { throw LoadError.unreadable(name) }
            // text only (code, Markdown, CSV…): a file that isn't text can't be read here. UTF-16 (a Windows
            // text file, with its byte-order mark) is text too.
            let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            guard let text = utf16 ? String(data: data, encoding: .utf16)
                    : (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)),
                  utf16 || !data.prefix(4096).contains(0) else { throw LoadError.notText(name) }
            pages = [clean(text, keepIndent: true)]
        }
        guard pages.contains(where: { !$0.isEmpty }) else { throw LoadError.noText(name) }
        return AttachedDocument(name: name, isPDF: isPDF, pages: pages)
    }

    /// Spaces and empty lines that only cost tokens: runs of spaces become one, three or more line breaks two. A
    /// text file keeps the spaces that start its lines (code's indentation means something).
    static func clean(_ raw: String, keepIndent: Bool = false) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        if keepIndent {
            s = s.replacingOccurrences(of: "[ \\t]+\n", with: "\n", options: .regularExpression)       // only the spaces that end a line
            s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            return s.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
