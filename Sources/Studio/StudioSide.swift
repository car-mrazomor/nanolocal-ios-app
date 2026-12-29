import Foundation

/// Where documents, boards and apps are: this iPhone, or a server (its own, in its project).
enum StudioSide: Hashable {
    case phone
    case server(UUID)

    @MainActor var name: String {
        switch self {
        case .phone: return "This iPhone"
        case .server(let id): return Connections.shared.server(id)?.name ?? "Server"
        }
    }

    @MainActor static func of(_ chat: ChatSession) -> StudioSide { chat.remote.map { .server($0.server) } ?? .phone }

    @MainActor private var client: Client? {
        if case .server(let id) = self { return Connections.shared.client(id) }
        return nil
    }

    struct Conflict: LocalizedError { var errorDescription: String? { "It changed meanwhile (the model, or someone else). Reload to see it, or save yours over it." } }

    private static func date(_ j: JSON, _ k: String) -> Date { Date(timeIntervalSince1970: j.num(k) ?? 0) }

    // MARK: Documents

    private static func doc(_ j: JSON) -> Studio.Doc {
        Studio.Doc(id: j.str("id") ?? "", title: j.str("title") ?? "Untitled", content: j.str("content") ?? j.str("snippet") ?? "",
                   rev: Int(j.num("rev") ?? 0), updated: date(j, "updated"), by: j.str("by") ?? "")
    }

    @MainActor func docs() async throws -> [Studio.Doc] {
        guard let c = client else { LocalStudio.shared.reload(); return LocalStudio.shared.docs }
        return (try await c.get("/v1/documents").arr("data") ?? []).map(Self.doc)
    }

    @MainActor func doc(_ id: String) async throws -> Studio.Doc? {
        guard let c = client else { return LocalStudio.shared.doc(id) }
        return Self.doc(try await c.get("/v1/documents/" + id))
    }

    @MainActor func newDoc(title: String) async throws -> Studio.Doc {
        guard let c = client else { return LocalStudio.shared.newDoc(title: title, content: "", by: "you") }
        return Self.doc(try await c.post("/v1/documents", ["title": title, "content": ""]))
    }

    /// Saved over `rev`: a Conflict if it's no longer the saved one (unless `force`).
    @MainActor func save(_ d: Studio.Doc, force: Bool = false) async throws -> Studio.Doc {
        guard let c = client else {
            if !force, let now = LocalStudio.shared.doc(d.id), now.rev != d.rev { throw Conflict() }
            var d = d
            if let now = LocalStudio.shared.doc(d.id) { d.rev = now.rev }
            return LocalStudio.shared.saveDoc(d, by: "you")
        }
        var rev = d.rev
        if force, let now = try? await doc(d.id) { rev = now.rev }
        do { return Self.doc(try await c.call("PUT", "/v1/documents/" + d.id, ["content": d.content, "title": d.title, "rev": rev])) }
        catch let e as Client.APIError where e.status == 409 { throw Conflict() }
    }

    @MainActor func deleteDoc(_ id: String) async throws {
        guard let c = client else { LocalStudio.shared.deleteDoc(id); return }
        _ = try await c.call("DELETE", "/v1/documents/" + id)
    }

    // MARK: Boards

    private static func board(_ j: JSON) -> Studio.Board {
        Studio.Board(id: j.str("id") ?? "", title: j.str("title") ?? "Board",
                     shapes: (j["shapes"] as? [[String: Any]] ?? []).map { Studio.shape($0) },
                     rev: Int(j.num("rev") ?? 0), updated: date(j, "updated"))
    }

    @MainActor func boards() async throws -> [Studio.Board] {
        guard let c = client else { LocalStudio.shared.reload(); return LocalStudio.shared.boards }
        // the list gives how many shapes, not the shapes
        return (try await c.get("/v1/canvas").arr("data") ?? []).map { j in
            var b = Self.board(j)
            if let n = j.num("shapes") { b.shapes = Array(repeating: Studio.Shape(id: "", type: "rect", x: 0, y: 0, w: 0, h: 0), count: Int(n)) }
            return b
        }
    }

    @MainActor func board(_ id: String) async throws -> Studio.Board? {
        guard let c = client else { return LocalStudio.shared.board(id) }
        return Self.board(try await c.get("/v1/canvas/" + id))
    }

    @MainActor func newBoard(title: String) async throws -> Studio.Board {
        guard let c = client else {
            return LocalStudio.shared.saveBoard(Studio.Board(id: Studio.newID("c"), title: title, shapes: [], rev: 0, updated: Date()))
        }
        return Self.board(try await c.post("/v1/canvas", ["title": title, "shapes": [Any]()]))
    }

    @MainActor func save(_ b: Studio.Board, force: Bool = false) async throws -> Studio.Board {
        guard let c = client else {
            if !force, let now = LocalStudio.shared.board(b.id), now.rev != b.rev { throw Conflict() }
            var b = b
            if let now = LocalStudio.shared.board(b.id) { b.rev = now.rev }
            return LocalStudio.shared.saveBoard(b)
        }
        var rev = b.rev
        if force, let now = try? await board(b.id) { rev = now.rev }
        do {
            return Self.board(try await c.call("PUT", "/v1/canvas/" + b.id,
                                               ["shapes": b.shapes.map(Studio.shapeJSON), "title": b.title, "rev": rev]))
        } catch let e as Client.APIError where e.status == 409 { throw Conflict() }
    }

    @MainActor func deleteBoard(_ id: String) async throws {
        guard let c = client else { LocalStudio.shared.deleteBoard(id); return }
        _ = try await c.call("DELETE", "/v1/canvas/" + id)
    }

    // MARK: Apps and widgets

    private static func page(_ j: JSON) -> Studio.Page {
        Studio.Page(id: j.str("id") ?? "", name: j.str("name") ?? j.str("title") ?? "", icon: j.str("icon") ?? "✨",
                    color: j.str("color") ?? "red", description: j.str("description") ?? "",
                    versions: (j.arr("versions") ?? []).map { .init(n: Int($0.num("n") ?? 1), time: date($0, "time"), note: $0.str("note") ?? "") },
                    updated: date(j, "updated"), url: j.str("url"))
    }

    @MainActor func apps() async throws -> [Studio.Page] {
        guard let c = client else { LocalStudio.shared.reload(); return LocalStudio.shared.apps }
        return (try await c.get("/v1/apps").arr("data") ?? []).map(Self.page)
    }

    @MainActor func app(_ id: String) async throws -> Studio.Page? {
        guard let c = client else { return LocalStudio.shared.page("apps", id) }
        return Self.page(try await c.get("/v1/apps/" + id))
    }

    /// What a page view loads: the server's signed link, or the phone's HTML.
    @MainActor func source(app p: Studio.Page) -> WebPane.Source? {
        if let c = client { return p.url.map { .url(c.url($0)) } }
        return LocalStudio.shared.html("apps", p.id, p.current).map { .html($0) }
    }

    @MainActor func widget(_ id: String, _ n: Int) async -> (title: String, source: WebPane.Source, versions: Int)? {
        guard let c = client else {
            guard let p = LocalStudio.shared.page("widgets", id), let h = LocalStudio.shared.html("widgets", id, n) else { return nil }
            return (p.name, .html(h), p.current)
        }
        guard let j = try? await c.get("/v1/widgets/" + id) else { return nil }
        let vs = j.arr("versions") ?? []
        guard let v = vs.first(where: { Int($0.num("n") ?? 0) == n }) ?? vs.last, let u = v.str("url") else { return nil }
        return (j.str("title") ?? "Widget", .url(c.url(u)), vs.count)
    }

    /// A widget's version kept as an app.
    @MainActor func addToHome(widget id: String, version n: Int) async throws -> Studio.Page {
        guard let c = client else {
            guard let w = LocalStudio.shared.page("widgets", id), let h = LocalStudio.shared.html("widgets", id, n) else { throw Conflict() }
            return try LocalStudio.shared.savePage("apps", id: nil, name: w.name, html: h, note: "from a widget")
        }
        return Self.page(try await c.post("/v1/apps", ["widget": id, "version": n]))
    }

    @MainActor func storage(_ id: String) -> (String, String?, Any?) async throws -> Any? {
        guard let c = client else { return { op, key, value in try LocalStudio.shared.storage(id, op: op, key: key, value: value) } }
        return { op, key, value in
            var body: [String: Any] = ["op": op]
            if let key { body["key"] = key }
            if let value { body["value"] = value }
            return try await c.post("/v1/apps/" + id + "/data", body)["value"]
        }
    }

    @MainActor func rename(app id: String, name: String, icon: String) async throws {
        guard let c = client else { _ = try LocalStudio.shared.savePage("apps", id: id, name: name, html: nil, icon: icon); return }
        _ = try await c.call("PUT", "/v1/apps/" + id, ["name": name, "icon": icon])
    }

    @MainActor func back(app id: String, to n: Int) async throws {
        guard let c = client else { LocalStudio.shared.back(id, to: n); return }
        _ = try await c.post("/v1/apps/" + id + "/back", ["version": n])
    }

    @MainActor func deleteApp(_ id: String) async throws {
        guard let c = client else { LocalStudio.shared.deletePage("apps", id); return }
        _ = try await c.call("DELETE", "/v1/apps/" + id)
    }
}
