import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/// What a file is, in words: "PDF · 2 pages", "Markdown · 12 lines".
enum FileKind {
    static func describe(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            let pages = CGPDFDocument(url as CFURL)?.numberOfPages ?? 0
            return "PDF · \(pages) page\(pages == 1 ? "" : "s")"
        }
        let names = ["md": "Markdown", "markdown": "Markdown", "txt": "Text", "csv": "CSV", "tsv": "TSV", "json": "JSON", "html": "HTML",
                     "htm": "HTML", "xml": "XML", "yaml": "YAML", "yml": "YAML", "swift": "Swift", "py": "Python", "js": "JavaScript",
                     "ts": "TypeScript", "css": "CSS", "sh": "Shell", "ics": "Calendar", "vcf": "Contact", "svg": "SVG"]
        let kind = names[ext] ?? (UTType(filenameExtension: ext)?.localizedDescription ?? (ext.isEmpty ? "File" : ext.uppercased()))
        if size(url) < 5_000_000, let d = try? Data(contentsOf: url), !d.prefix(4096).contains(0) {
            let breaks = d.filter { $0 == UInt8(ascii: "\n") }.count
            let lines = d.isEmpty ? 0 : breaks + (d.last == UInt8(ascii: "\n") ? 0 : 1)
            return "\(kind) · \(lines) line\(lines == 1 ? "" : "s")"
        }
        return kind
    }

    static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}

/// A file the model made, under its tool step: open it (Quick Look), share it (Save to Files, AirDrop, Messages,
/// Mail…).
struct FileCard: View {
    @Environment(ThemeStore.self) private var theme
    let url: URL
    let maxWidth: CGFloat
    @State private var preview: URL?
    @State private var info = ""
    @State private var exists = true

    var body: some View {
        let p = theme.palette
        HStack(spacing: 10) {
            Button { if exists { preview = url } } label: {
                HStack(spacing: 10) {
                    Icon("file", size: 18, color: p.red.color)
                        .frame(width: 38, height: 38)
                        .background(p.red.alpha(0.1).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AgentFiles.relative(url)).font(theme.ui(13, .semibold)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.middle)
                        Text(exists ? info : "No longer there (deleted)").font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(url.lastPathComponent)")
            if exists {
                Button { preview = url } label: { Text("Open") }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 34, height: 30)
                        .background(p.red.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .accessibilityLabel("Share")
            }
        }
        .padding(8)
        .frame(maxWidth: min(maxWidth, 480), alignment: .leading)
        .box(p.bg.color, border: p.border.color, radius: 10)
        .padding(.leading, 16).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .quickLookPreview($preview)
        .onAppear(perform: look)
        .onChange(of: preview) { _, _ in look() }
    }

    private func look() {
        exists = FileManager.default.fileExists(atPath: url.path)
        if exists { info = FileKind.describe(url) + " · " + AgentFiles.size(FileKind.size(url)) }
    }
}

/// Under a tool thread: a card for each file the model wrote or edited (once each, as it is now).
struct FileStepExtras: View {
    let steps: [ChatMessage]
    let maxWidth: CGFloat

    var body: some View {
        ForEach(Self.files(steps), id: \.self) { FileCard(url: $0, maxWidth: maxWidth) }
    }

    static func files(_ steps: [ChatMessage]) -> [URL] {
        var seen = Set<String>(), out: [URL] = []
        for s in steps where (s.tool == "write" || s.tool == "edit") && !s.running && s.summary != "Error" {
            guard let a = s.args.data(using: .utf8).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  let path = (a["path"] ?? a["file"] ?? a["filename"] ?? a["name"]) as? String, let url = try? AgentFiles.resolve(path), url != AgentFiles.root else { continue }
            if seen.insert(url.path).inserted { out.append(url) }
        }
        return out
    }
}

/// Files (from the sidebar): everything the model made, newest first; open, share, delete.
struct FilesList: View {
    @Environment(ThemeStore.self) private var theme
    @State private var items: [AgentFiles.Item] = []
    @State private var preview: URL?
    @State private var deleting: AgentFiles.Item?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            Text("Files the model makes for you (ask it for a document, a PDF, a table, code…). Open one, or share it to save it in Files, AirDrop it or send it.")
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
            if items.isEmpty {
                Text("No files yet.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.6).color).padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
            } else {
                // as tall as the list, scrolling past eight files
                if items.count <= 8 {
                    VStack(spacing: 6) { ForEach(items) { item in row(item) } }
                } else {
                    ScrollView { VStack(spacing: 6) { ForEach(items) { item in row(item) } } }.frame(height: 520)
                }
            }
        }
        .onAppear { items = AgentFiles.all() }
        .quickLookPreview($preview, in: items.map(\.url))
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let d = deleting {
                    try? FileManager.default.removeItem(at: d.url)
                    withAnimation(.easeOut(duration: 0.15)) { items = AgentFiles.all() }
                }
            }
        }
    }

    private func row(_ item: AgentFiles.Item) -> some View {
        let p = theme.palette
        return HStack(spacing: 10) {
            Button { preview = item.url } label: {
                HStack(spacing: 10) {
                    Icon("file", size: 15, color: p.red.color).frame(width: 30, height: 30)
                        .background(p.red.alpha(0.1).color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(theme.ui(13, .medium)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.middle)
                        Text(AgentFiles.size(item.size) + " · " + item.modified.formatted(date: .abbreviated, time: .shortened))
                            .font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.5).color)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up").font(.system(size: 13)).foregroundStyle(p.fg.alpha(0.75).color).frame(width: 30, height: 30) }
                .accessibilityLabel("Share")
            Button { deleting = item } label: { Icon("trash", size: 13, color: p.fg.alpha(0.6).color).frame(width: 30, height: 30) }
                .buttonStyle(.plain).accessibilityLabel("Delete")
        }
        .padding(8)
        .box(p.panel.color, border: p.border.color, radius: 8)
    }
}
