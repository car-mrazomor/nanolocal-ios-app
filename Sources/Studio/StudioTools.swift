import Foundation

/// The phone's document, canvas, widget and app tools: nanocode's, with the same arguments and answers.
enum StudioTools {
    static let names: Set<String> = ["document", "canvas", "widget", "app"]

    static let schemas = [
        ToolSchema.make("document", "Markdown documents the user and you write together, kept on this iPhone (Documents in the menu). action: list, read (doc: id or title), create (title, content), write (doc, content: the whole new text), edit (doc, old: exact text in it, new: its replacement), rename (doc, title). For plans, reports and notes the user wants to keep working on; read one again before changing it.",
                        [("action", "list|read|create|write|edit|rename", ""), ("doc", "string", "id or title"), ("title", "string", ""),
                         ("content", "string", ""), ("old", "string", ""), ("new", "string", "")], required: ["action"]),
        #"{"type":"function","function":{"name":"canvas","description":"Whiteboards the user and you draw on together (Canvas in the menu). action: list; read (board: id or title); create (title, shapes); add (board, shapes); update (board, shapes: each with its id and the fields to change); remove (board, ids). A shape: {id (optional), type: rect | ellipse | sticky | text | arrow | line, x, y, w, h (pixels; y grows down; an arrow or line goes from x,y to x+w,y+h, or joins shapes with from/to ids), text, color: default|red|orange|yellow|green|blue|purple|gray}. Lay shapes out on a grid with room between them (boxes 180x80, 60px apart).","parameters":{"type":"object","properties":{"action":{"type":"string","enum":["list","read","create","add","update","remove"]},"board":{"type":"string"},"title":{"type":"string"},"shapes":{"type":"array","items":{"type":"object"}},"ids":{"type":"array","items":{"type":"string"}}},"required":["action"]}}}"#,
        ToolSchema.make("widget", "Show the user a small live HTML page in the chat: a chart, a table to sort, a calculator, a form, a game. Give the whole page (inline <style> and <script>; libraries from https CDNs work). Put the data it needs into the page. To change one, call again with its id and the whole new page (a new version). In the page, nanocode.ask(text) puts text in the message box.",
                        [("html", "string", "the whole page"), ("title", "string", ""), ("id", "string", "an existing widget's id, for a new version"),
                         ("note", "string", "what changed")], required: ["html"]),
        ToolSchema.make("app", "Build the user a small web app on their Home screen (a habit tracker, a budget, a recipe box). One whole HTML page with inline <style> and <script>, made to look good full-screen on a phone. To keep data between visits use await nanocode.storage.get(key) / .set(key, value) / .remove(key) / .all() (JSON values; never localStorage). action: create (name, html, icon: an emoji, description), update (id, html: the whole new page, and/or name, icon, description), list, read (id), data (id).",
                        [("action", "create|update|list|read|data", ""), ("id", "string", ""), ("name", "string", ""), ("html", "string", ""),
                         ("icon", "string", "one emoji"), ("description", "string", ""), ("note", "string", "what changed")], required: ["action"]),
    ].joined(separator: "\n")

    static let rules = "- document for writing the user keeps working on, canvas for diagrams and plans, widget to show something live in the chat, app for a tool they'll come back to. Read a document or board again before changing it: the user may have.\n"

    @MainActor
    static func run(_ name: String, _ a: [String: Any]) throws -> (String, String) {
        let s = LocalStudio.shared
        func str(_ k: String) -> String { (a[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func fail(_ m: String) -> AgentFiles.Failure { AgentFiles.Failure(message: m) }
        switch name {
        case "document":
            switch str("action") {
            case "list":
                let t = s.docs.map { "- \($0.id) · \($0.title) · \($0.words) words" }.joined(separator: "\n")
                return ("\(s.docs.count) documents", t.isEmpty ? "No documents yet." : t)
            case "create":
                let d = s.newDoc(title: str("title"), content: a["content"] as? String ?? "", by: "model")
                return ("Created " + d.title, "created the document “\(d.title)” (\(d.id))")
            case "read":
                guard let d = s.doc(str("doc")) else { throw fail("No document \(str("doc")): list them first.") }
                return (d.title, "# \(d.title) (\(d.id), revision \(d.rev))\n\n\(d.content)")
            case "write", "edit", "rename":
                guard var d = s.doc(str("doc")) else { throw fail("No document \(str("doc")): list them first.") }
                switch str("action") {
                case "write": d.content = a["content"] as? String ?? ""
                case "rename":
                    guard !str("title").isEmpty else { throw fail("Give the new title.") }
                    d.title = str("title")
                default:
                    let old = a["old"] as? String ?? ""
                    let n = old.isEmpty ? 0 : d.content.components(separatedBy: old).count - 1
                    guard n == 1 else { throw fail(n == 0 ? "That text isn't in the document: read it again." : "That text is there \(n) times: give more of it.") }
                    d.content = d.content.replacingOccurrences(of: old, with: a["new"] as? String ?? "")
                }
                d = s.saveDoc(d, by: "model")
                return ("Saved " + d.title, "saved “\(d.title)” (\(d.id)), revision \(d.rev)")
            default: throw fail("action is list, read, create, write, edit or rename")
            }
        case "canvas":
            let given = (a["shapes"] as? [[String: Any]]) ?? []
            switch str("action") {
            case "list":
                let t = s.boards.map { "- \($0.id) · \($0.title) · \($0.shapes.count) shapes" }.joined(separator: "\n")
                return ("\(s.boards.count) boards", t.isEmpty ? "No boards yet." : t)
            case "create":
                let b = s.saveBoard(Studio.Board(id: Studio.newID("c"), title: str("title").isEmpty ? "Board" : str("title"),
                                                 shapes: given.map { Studio.shape($0) }, rev: 0, updated: Date()))
                return ("Drew " + b.title, "saved the board “\(b.title)” (\(b.id)), \(b.shapes.count) shapes, revision \(b.rev)")
            case "read":
                guard let b = s.board(str("board")) else { throw fail("No board \(str("board")): list them first.") }
                let json = (try? JSONSerialization.data(withJSONObject: b.shapes.map(Studio.shapeJSON))).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
                return (b.title, "“\(b.title)” (\(b.id)), revision \(b.rev):\n\(json)")
            case "add", "update", "remove":
                guard var b = s.board(str("board")) else { throw fail("No board \(str("board")): list them first.") }
                switch str("action") {
                case "add": b.shapes += given.map { Studio.shape($0) }
                case "update":
                    for g in given {
                        guard let id = g["id"] as? String, let i = b.shapes.firstIndex(where: { $0.id == id }) else { continue }
                        var merged = Studio.shapeJSON(b.shapes[i])
                        for (k, v) in g { merged[k] = v }
                        b.shapes[i] = Studio.shape(merged)
                    }
                default:
                    let ids = Set((a["ids"] as? [String]) ?? [])
                    b.shapes.removeAll { ids.contains($0.id) }
                }
                b = s.saveBoard(b)
                return ("Drew " + b.title, "saved the board “\(b.title)” (\(b.id)), \(b.shapes.count) shapes, revision \(b.rev)")
            default: throw fail("action is list, read, create, add, update or remove")
            }
        case "widget":
            let p = try s.savePage("widgets", id: str("id"), name: str("title"), html: a["html"] as? String, note: str("note"))
            return (p.name, "widget “\(p.name)” (\(p.id)), version \(p.current), shown in the chat [widget:\(p.id):\(p.current)]")
        case "app":
            switch str("action") {
            case "list":
                let t = s.apps.map { "- \($0.id) · \($0.icon) \($0.name) · version \($0.current)" }.joined(separator: "\n")
                return ("\(s.apps.count) apps", t.isEmpty ? "No apps yet." : t)
            case "read":
                guard let p = s.page("apps", str("id")), let h = s.html("apps", p.id, p.current) else { throw fail("No app \(str("id")).") }
                return (p.name, h)
            case "data":
                guard s.page("apps", str("id")) != nil else { throw fail("No app \(str("id")).") }
                let d = (try? JSONSerialization.data(withJSONObject: s.appData(str("id")))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                return ("Data", d)
            case "create", "update":
                let p = try s.savePage("apps", id: str("action") == "update" ? (str("id").isEmpty ? "?" : str("id")) : nil, name: str("name"),
                                       html: a["html"] as? String, icon: str("icon"),
                                       description: a["description"] as? String, note: str("note"))
                return (p.name, "the app “\(p.name)” (\(p.id)) is on the Home screen, version \(p.current) [app:\(p.id)]")
            default: throw fail("action is create, update, list, read or data")
            }
        default: throw fail("no tool \(name)")
        }
    }

    static func label(_ call: AgentTools.Call) -> (icon: String, title: String, subject: String)? {
        let a = call.arguments
        switch call.name {
        case "document": return ("note", "Document", [a["action"] as? String, (a["title"] ?? a["doc"]) as? String].compactMap { $0 }.joined(separator: " · "))
        case "canvas": return ("palette", "Canvas", [a["action"] as? String, (a["title"] ?? a["board"]) as? String].compactMap { $0 }.joined(separator: " · "))
        case "widget": return ("grid", "Widget", a["title"] as? String ?? "")
        case "app": return ("box", "App", [a["action"] as? String, a["name"] as? String].compactMap { $0 }.joined(separator: " · "))
        default: return nil
        }
    }
}
