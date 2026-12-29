import Foundation

/// What the model makes besides text, as nanocode has them: documents, whiteboards, widgets and apps. For the
/// phone's chats they're kept on this iPhone (Application Support/Studio); for a server's, on that server.
enum Studio {
    struct Doc: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var content: String
        var rev: Int
        var updated: Date
        var by: String
        var words: Int { content.split(whereSeparator: \.isWhitespace).count }
    }

    struct Shape: Codable, Identifiable, Equatable {
        var id: String
        var type: String
        var x: Double, y: Double, w: Double, h: Double
        var text: String?
        var color: String?
        var from: String?
        var to: String?
    }

    struct Board: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var shapes: [Shape]
        var rev: Int
        var updated: Date
    }

    struct Version: Codable, Equatable { var n: Int; var time: Date; var note: String }

    /// An app on the Home screen, or a widget in a chat: one HTML page per version.
    struct Page: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var icon: String
        var color: String
        var description: String
        var versions: [Version]
        var updated: Date
        /// A server's page: its signed link (no key needed). The phone's: nil (the HTML is in the store).
        var url: String?
        var current: Int { versions.last?.n ?? 1 }
    }

    static func newID(_ prefix: String) -> String {
        prefix + "_" + (0..<10).map { _ in String("0123456789abcdef".randomElement()!) }.joined()
    }

    // MARK: Shapes from the model (numbers may come as strings)

    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }

    static func shape(_ d: [String: Any], id: String? = nil) -> Shape {
        Shape(id: (d["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id ?? "s_" + String(newID("x").dropFirst(2).prefix(8)),
              type: (d["type"] as? String) ?? "rect",
              x: number(d["x"]) ?? 40, y: number(d["y"]) ?? 40, w: number(d["w"]) ?? 180, h: number(d["h"]) ?? 80,
              text: d["text"] as? String, color: d["color"] as? String, from: d["from"] as? String, to: d["to"] as? String)
    }

    static func shapeJSON(_ s: Shape) -> [String: Any] {
        var d: [String: Any] = ["id": s.id, "type": s.type, "x": s.x, "y": s.y, "w": s.w, "h": s.h]
        if let t = s.text { d["text"] = t }
        if let c = s.color { d["color"] = c }
        if let f = s.from { d["from"] = f }
        if let t = s.to { d["to"] = t }
        return d
    }

    /// The marks a tool's output leaves for the chat to show a card: [widget:w_…:n], [app:a_…], (d_…), (c_…).
    enum Mark: Equatable, Hashable {
        case widget(String, Int), app(String), doc(String), board(String)
    }

    static func marks(in text: String, tool: String) -> [Mark] {
        var out: [Mark] = []
        func all(_ pattern: String) -> [[String]] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = text as NSString
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
                (1..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) }
            }
        }
        for g in all(#"\[widget:(w_[0-9a-f]{10}):(\d+)\]"#) { out.append(.widget(g[0], Int(g[1]) ?? 1)) }
        for g in all(#"\[app:(a_[0-9a-f]{10})\]"#) { out.append(.app(g[0])) }
        if tool == "document" { for g in all(#"\((d_[0-9a-f]{10})[,)]"#) { out.append(.doc(g[0])) } }
        if tool == "canvas" { for g in all(#"\((c_[0-9a-f]{10})\)"#) { out.append(.board(g[0])) } }
        var seen = Set<Mark>()
        return out.filter { seen.insert($0).inserted }
    }
}

// MARK: - On this iPhone

/// The phone's documents, boards, widgets and apps, as JSON and HTML files in Application Support/Studio.
@MainActor
final class LocalStudio: ObservableObject {
    static let shared = LocalStudio()

    @Published private(set) var docs: [Studio.Doc] = []
    @Published private(set) var boards: [Studio.Board] = []
    @Published private(set) var apps: [Studio.Page] = []

    nonisolated static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Studio", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func dir(_ name: String) -> URL {
        let u = Self.root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private init() { reload() }

    private static let coder: (JSONEncoder, JSONDecoder) = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .secondsSince1970
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return (e, d)
    }()

    private func read<T: Decodable>(_ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? Self.coder.1.decode(T.self, from: $0) } }
    private func write<T: Encodable>(_ v: T, _ url: URL) { try? Self.coder.0.encode(v).write(to: url, options: [.atomic, .completeFileProtection]) }

    func reload() {
        let fm = FileManager.default
        func each<T: Decodable>(_ d: String) -> [T] {
            ((try? fm.contentsOfDirectory(at: dir(d), includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }.compactMap { read($0) }
        }
        docs = (each("documents") as [Studio.Doc]).sorted { $0.updated > $1.updated }
        boards = (each("boards") as [Studio.Board]).sorted { $0.updated > $1.updated }
        let order = UserDefaults.standard.stringArray(forKey: "nanolocal.apps.order") ?? []
        let found: [Studio.Page] = ((try? fm.contentsOfDirectory(at: dir("apps"), includingPropertiesForKeys: nil)) ?? [])
            .compactMap { read($0.appendingPathComponent("meta.json")) }
        apps = found.sorted { (order.firstIndex(of: $0.id) ?? Int.max, $1.updated) < (order.firstIndex(of: $1.id) ?? Int.max, $0.updated) }
    }

    // MARK: Documents

    func doc(_ ref: String) -> Studio.Doc? {
        docs.first { $0.id == ref } ?? docs.first { $0.title.caseInsensitiveCompare(ref) == .orderedSame }
    }

    @discardableResult func saveDoc(_ d: Studio.Doc, by: String) -> Studio.Doc {
        var d = d
        d.rev += 1
        d.updated = Date()
        d.by = by
        write(d, dir("documents").appendingPathComponent(d.id + ".json"))
        reload()
        return d
    }

    func newDoc(title: String, content: String, by: String) -> Studio.Doc {
        saveDoc(Studio.Doc(id: Studio.newID("d"), title: title.isEmpty ? "Untitled" : String(title.prefix(160)), content: content,
                           rev: 0, updated: Date(), by: by), by: by)
    }

    func deleteDoc(_ id: String) {
        try? FileManager.default.removeItem(at: dir("documents").appendingPathComponent(id + ".json"))
        reload()
    }

    // MARK: Boards

    func board(_ ref: String) -> Studio.Board? {
        boards.first { $0.id == ref } ?? boards.first { $0.title.caseInsensitiveCompare(ref) == .orderedSame }
    }

    @discardableResult func saveBoard(_ b: Studio.Board) -> Studio.Board {
        var b = b
        b.rev += 1
        b.updated = Date()
        write(b, dir("boards").appendingPathComponent(b.id + ".json"))
        reload()
        return b
    }

    func deleteBoard(_ id: String) {
        try? FileManager.default.removeItem(at: dir("boards").appendingPathComponent(id + ".json"))
        reload()
    }

    // MARK: Widgets and apps (one HTML file per version)

    private func pageDir(_ kind: String, _ id: String) -> URL {
        let u = dir(kind).appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func html(_ kind: String, _ id: String, _ n: Int) -> String? {
        try? String(contentsOf: pageDir(kind, id).appendingPathComponent("\(n).html"), encoding: .utf8)
    }

    func page(_ kind: String, _ id: String) -> Studio.Page? { read(pageDir(kind, id).appendingPathComponent("meta.json")) }

    /// A new page, or the next version of one.
    @discardableResult func savePage(_ kind: String, id: String?, name: String?, html: String?, icon: String? = nil,
                                     description: String? = nil, note: String = "") throws -> Studio.Page {
        let prefix = kind == "apps" ? "a" : "w"
        var p: Studio.Page
        if let id, !id.isEmpty {
            guard let found = page(kind, id) else { throw AgentFiles.Failure(message: "There's no \(kind == "apps" ? "app" : "widget") \(id) on this iPhone: leave id out to make a new one.") }
            p = found
        } else {
            guard html != nil else { throw AgentFiles.Failure(message: "Give the whole page as html.") }
            p = Studio.Page(id: Studio.newID(prefix), name: "", icon: "✨", color: "red", description: "", versions: [], updated: Date())
        }
        if let name, !name.isEmpty { p.name = String(name.prefix(80)) }
        if p.name.isEmpty { p.name = kind == "apps" ? "App" : "Widget" }
        if let icon, !icon.isEmpty { p.icon = String(icon.prefix(4)) }
        if let description { p.description = description }
        if let html {
            guard html.utf8.count < 2_000_000 else { throw AgentFiles.Failure(message: "That page is too big (2 MB at most).") }
            let n = (p.versions.last?.n ?? 0) + 1
            try html.write(to: pageDir(kind, p.id).appendingPathComponent("\(n).html"), atomically: true, encoding: .utf8)
            p.versions.append(.init(n: n, time: Date(), note: note))
            if p.versions.count > 30 {
                let old = p.versions.removeFirst()
                try? FileManager.default.removeItem(at: pageDir(kind, p.id).appendingPathComponent("\(old.n).html"))
            }
        }
        p.updated = Date()
        write(p, pageDir(kind, p.id).appendingPathComponent("meta.json"))
        reload()
        return p
    }

    /// An app goes back to an earlier version: that page becomes the newest.
    func back(_ id: String, to n: Int) {
        guard let h = html("apps", id, n) else { return }
        _ = try? savePage("apps", id: id, name: nil, html: h, note: "back to version \(n)")
    }

    func deletePage(_ kind: String, _ id: String) {
        try? FileManager.default.removeItem(at: dir(kind).appendingPathComponent(id, isDirectory: true))
        reload()
    }

    func order(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: "nanolocal.apps.order")
        reload()
    }

    // MARK: An app's own data (nanocode.storage)

    private func dataURL(_ id: String) -> URL { pageDir("apps", id).appendingPathComponent("data.json") }

    func appData(_ id: String) -> [String: Any] {
        (try? Data(contentsOf: dataURL(id))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func storage(_ id: String, op: String, key: String?, value: Any?) throws -> Any? {
        var all = appData(id)
        switch op {
        case "get": return key.flatMap { all[$0] }
        case "all": return all
        case "set":
            guard let key else { return nil }
            all[key] = value ?? NSNull()
        case "remove":
            guard let key else { return nil }
            all.removeValue(forKey: key)
        default: throw AgentFiles.Failure(message: "storage is get, set, remove or all")
        }
        let data = try JSONSerialization.data(withJSONObject: all)
        guard data.count < 5_000_000 else { throw AgentFiles.Failure(message: "the app's data is full (5 MB)") }
        try data.write(to: dataURL(id), options: [.atomic, .completeFileProtection])
        return op == "set" ? value : nil
    }
}
