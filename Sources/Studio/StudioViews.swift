import SwiftUI

/// What a card in the chat asks to open: the window it's in, and which one.
@MainActor
final class StudioNav: ObservableObject {
    static let shared = StudioNav()
    enum Target: Equatable { case doc(StudioSide, String), board(StudioSide, String), app(StudioSide, String), home(StudioSide) }
    @Published var target: Target?
    /// Text a page put in the message box (nanocode.ask).
    @Published var ask: String?
}

/// "This iPhone" or a server: where a window's documents, boards or apps are.
struct SidePicker: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var side: StudioSide
    @ObservedObject private var connections = Connections.shared

    var body: some View {
        let p = theme.palette
        if !connections.servers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chip(.phone, p)
                    ForEach(connections.servers) { s in chip(.server(s.id), p) }
                }
            }
        }
    }

    private func chip(_ s: StudioSide, _ p: Palette) -> some View {
        Button { side = s } label: {
            Text(s.name).font(theme.font(11.5, side == s ? .semibold : .regular)).foregroundStyle((side == s ? p.fg : p.fg.alpha(0.6)).color)
                .padding(.horizontal, 10).frame(height: 26)
                .background((side == s ? p.red.alpha(0.12) : p.fg.alpha(0.04)).color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private func studioEmpty(_ theme: ThemeStore, _ text: String) -> some View {
    Text(text).font(theme.font(12)).foregroundStyle(theme.palette.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true).padding(.vertical, 14)
}

// MARK: - Documents

struct DocumentsWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State var side: StudioSide
    @ObservedObject private var nav = StudioNav.shared
    @ObservedObject private var events = ServerEvents.shared
    @State private var list: [Studio.Doc] = []
    @State private var open: Studio.Doc?
    @State private var problem: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            if let d = open {
                DocEditor(side: side, doc: d, close: { open = nil; Task { await load() } })
            } else {
                SidePicker(side: $side)
                HStack {
                    Text("Writing you and the model share: plans, reports, notes. Ask it to write or change one.")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("New") { Task { do { open = try await side.newDoc(title: "Untitled") } catch { problem = error.localizedDescription } } }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12.5, primary: true))
                }
                if let problem { Text(problem).font(theme.font(11.5)).foregroundStyle(p.colorError.color) }
                docList
            }
        }
        .frame(maxHeight: 560)
        .task(id: side) { await load() }
        .onAppear(perform: take)
        .onChange(of: nav.target) { _, _ in take() }
        .onChange(of: events.tick) { _, _ in if open == nil, events.last?.event.str("event") == "document.changed" { Task { await load() } } }
    }

    private var docList: some View {
        let p = theme.palette
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if list.isEmpty { studioEmpty(theme, "No documents yet.") }
                ForEach(list) { d in docRow(d, p) }
            }
        }
    }

    private func docRow(_ d: Studio.Doc, _ p: Palette) -> some View {
        Button { Task { open = (try? await side.doc(d.id)) ?? d } } label: {
            HStack(spacing: 10) {
                Icon("note", size: 14, color: p.fg.alpha(0.6).color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.title).font(theme.font(13)).foregroundStyle(p.fg.color).lineLimit(1)
                    Text(d.updated.formatted(.relative(presentation: .named)) + (d.by.isEmpty ? "" : " · " + d.by))
                        .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                }
                Spacer()
            }
            .padding(.vertical, 6).padding(.horizontal, 4).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 6))
        .contextMenu { Button("Delete", role: .destructive) { Task { try? await side.deleteDoc(d.id); await load() } } }
    }

    private func take() {
        guard case .doc(let s, let id) = nav.target else { return }
        nav.target = nil
        side = s
        Task { open = try? await s.doc(id) }
    }

    private func load() async {
        do { list = try await side.docs(); problem = nil } catch { problem = error.localizedDescription }
    }
}

private struct DocEditor: View {
    @Environment(ThemeStore.self) private var theme
    let side: StudioSide
    @State var doc: Studio.Doc
    let close: () -> Void
    @ObservedObject private var events = ServerEvents.shared
    @State private var saved: Studio.Doc?
    @State private var preview = false
    @State private var conflict = false
    @State private var problem: String?

    private var dirty: Bool { saved.map { $0.content != doc.content || $0.title != doc.title } ?? false }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { close() } label: { Icon("back", size: 14, color: p.fg.color).frame(width: 28, height: 28) }.buttonStyle(.plain)
                TextField("Title", text: $doc.title).font(theme.font(14, .semibold)).foregroundStyle(p.fg.color)
                Button(preview ? "Edit" : "Preview") { preview.toggle() }.buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                Button(dirty ? "Save" : "Saved") { Task { await save(force: false) } }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12, primary: dirty)).disabled(!dirty)
            }
            if let problem { Text(problem).font(theme.font(11)).foregroundStyle(p.colorError.color) }
            Group {
                if preview {
                    ScrollView { MarkdownView(text: doc.content).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                } else {
                    TextEditor(text: $doc.content).font(theme.font(13)).foregroundStyle(p.fg.color).scrollContentBackground(.hidden).padding(4)
                }
            }
            .frame(minHeight: 320)
            .box(p.inputBg.color, border: p.inputBorder.color, radius: 8)
            Text("Revision \(doc.rev)" + (doc.by.isEmpty ? "" : " · last by \(doc.by)") + " · \(doc.words) words")
                .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
        }
        .onAppear { saved = doc }
        .onChange(of: events.tick) { _, _ in
            // the model changed it: shown at once, unless you're changing it too
            guard events.last?.event.str("event") == "document.changed", !dirty else { return }
            Task { if let d = try? await side.doc(doc.id) { doc = d; saved = d } }
        }
        .alert("Changed meanwhile", isPresented: $conflict) {
            Button("Reload theirs", role: .destructive) { Task { if let d = try? await side.doc(doc.id) { doc = d; saved = d } } }
            Button("Save mine over it") { Task { await save(force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This document was changed (by the model or someone else) since you opened it.") }
    }

    private func save(force: Bool) async {
        do {
            let d = try await side.save(doc, force: force)
            doc = d
            saved = d
            problem = nil
        } catch is StudioSide.Conflict { conflict = true }
        catch { problem = error.localizedDescription }
    }
}

// MARK: - Canvas

struct CanvasWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State var side: StudioSide
    @ObservedObject private var nav = StudioNav.shared
    @State private var list: [Studio.Board] = []
    @State private var open: Studio.Board?
    @State private var problem: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            SidePicker(side: $side)
            HStack {
                Text("Whiteboards you and the model draw on: flows, plans, mind maps. Ask it to draw one.")
                    .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("New") { Task { do { open = try await side.newBoard(title: "Board") } catch { problem = error.localizedDescription } } }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12.5, primary: true))
            }
            if let problem { Text(problem).font(theme.font(11.5)).foregroundStyle(p.colorError.color) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if list.isEmpty { studioEmpty(theme, "No boards yet.") }
                    ForEach(list) { b in
                        Button { Task { open = (try? await side.board(b.id)) ?? nil } } label: {
                            HStack(spacing: 10) {
                                Icon("palette", size: 14, color: p.fg.alpha(0.6).color)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(b.title).font(theme.font(13)).foregroundStyle(p.fg.color).lineLimit(1)
                                    Text("\(b.shapes.count) shapes · " + b.updated.formatted(.relative(presentation: .named)))
                                        .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6).padding(.horizontal, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(HoverTint(radius: 6))
                        .contextMenu { Button("Delete", role: .destructive) { Task { try? await side.deleteBoard(b.id); await load() } } }
                    }
                }
            }
        }
        .frame(maxHeight: 560)
        .task(id: side) { await load() }
        .onAppear(perform: take)
        .onChange(of: nav.target) { _, _ in take() }
        .fullScreenCover(item: $open, onDismiss: { Task { await load() } }) { b in BoardScreen(side: side, board: b) }
    }

    private func take() {
        guard case .board(let s, let id) = nav.target else { return }
        nav.target = nil
        side = s
        Task { open = try? await s.board(id) }
    }

    private func load() async {
        do { list = try await side.boards(); problem = nil } catch { problem = error.localizedDescription }
    }
}

/// A board, full screen: drag a shape to move it; tap one to choose it, then change its text, colour, join it to
/// another with an arrow, or delete it.
struct BoardScreen: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let side: StudioSide
    @State var board: Studio.Board
    @ObservedObject private var events = ServerEvents.shared
    @State private var chosen: String?
    @State private var joining = false
    @State private var editing: String?
    @State private var text = ""
    @State private var dirty = false
    @State private var conflict = false
    @State private var problem: String?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    static let colors = ["default", "red", "orange", "yellow", "green", "blue", "purple", "gray"]

    private func tint(_ name: String?, _ p: Palette) -> Color {
        switch name ?? "default" {
        case "red": return p.red.color
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "blue": return .blue
        case "purple": return .purple
        case "gray": return .gray
        default: return p.fg.color
        }
    }

    var body: some View {
        let p = theme.palette
        let scale = zoom * pinch
        let maxX = (board.shapes.map { $0.x + max($0.w, 0) }.max() ?? 0) + 200
        let maxY = (board.shapes.map { $0.y + max($0.h, 0) }.max() ?? 0) + 200
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { Icon("x", size: 15, color: p.fg.color).frame(width: 32, height: 32) }.buttonStyle(.plain)
                TextField("Title", text: $board.title).font(theme.font(15, .semibold)).foregroundStyle(p.fg.color)
                    .onSubmit { dirty = true }
                Button(dirty ? "Save" : "Saved") { Task { await save(force: false) } }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12.5, primary: dirty)).disabled(!dirty)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if let problem { Text(problem).font(theme.font(11)).foregroundStyle(p.colorError.color) }
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(width: max(maxX, 400) * scale, height: max(maxY, 600) * scale)
                        .contentShape(Rectangle()).onTapGesture { chosen = nil; joining = false }
                    ForEach(board.shapes.filter { $0.type == "arrow" || $0.type == "line" }) { s in line(s, p, scale) }
                    ForEach(board.shapes.filter { $0.type != "arrow" && $0.type != "line" }) { s in shape(s, p, scale) }
                }
            }
            .gesture(MagnificationGesture().updating($pinch) { v, st, _ in st = v }.onEnded { zoom = min(3, max(0.3, zoom * $0)) })
            toolbar(p)
        }
        .background(theme.bg.ignoresSafeArea())
        .onChange(of: events.tick) { _, _ in
            guard events.last?.event.str("event") == "canvas.changed", !dirty else { return }
            Task { if let b = try? await side.board(board.id) { board = b } }
        }
        .alert("Text", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Text", text: $text)
            Button("Cancel", role: .cancel) { editing = nil }
            Button("OK") { if let id = editing, let i = index(id) { board.shapes[i].text = text; dirty = true }; editing = nil }
        }
        .alert("Changed meanwhile", isPresented: $conflict) {
            Button("Reload theirs", role: .destructive) { Task { if let b = try? await side.board(board.id) { board = b; dirty = false } } }
            Button("Save mine over it") { Task { await save(force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This board was changed (by the model or someone else) since you opened it.") }
    }

    private func index(_ id: String) -> Int? { board.shapes.firstIndex { $0.id == id } }

    private func center(_ id: String?) -> CGPoint? {
        guard let id, let s = board.shapes.first(where: { $0.id == id }) else { return nil }
        return CGPoint(x: s.x + s.w / 2, y: s.y + s.h / 2)
    }

    /// Where a line from `id`'s middle toward `other` leaves the shape's box.
    private func edge(_ id: String?, toward other: CGPoint) -> CGPoint? {
        guard let id, let s = board.shapes.first(where: { $0.id == id }), let c = center(id) else { return nil }
        let dx = other.x - c.x, dy = other.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let t = min(dx == 0 ? .infinity : (s.w / 2 + 4) / abs(dx), dy == 0 ? .infinity : (s.h / 2 + 4) / abs(dy))
        return CGPoint(x: c.x + dx * min(t, 1), y: c.y + dy * min(t, 1))
    }

    private func line(_ s: Studio.Shape, _ p: Palette, _ k: CGFloat) -> some View {
        let a0 = center(s.from) ?? CGPoint(x: s.x, y: s.y)
        let b0 = center(s.to) ?? CGPoint(x: s.x + s.w, y: s.y + s.h)
        let a = edge(s.from, toward: b0) ?? a0
        let b = edge(s.to, toward: a0) ?? b0
        return Path { path in
            path.move(to: CGPoint(x: a.x * k, y: a.y * k))
            path.addLine(to: CGPoint(x: b.x * k, y: b.y * k))
            if s.type == "arrow" {
                let ang = atan2(b.y - a.y, b.x - a.x), len: CGFloat = 12
                for d in [CGFloat.pi * 0.85, -CGFloat.pi * 0.85] {
                    path.move(to: CGPoint(x: b.x * k, y: b.y * k))
                    path.addLine(to: CGPoint(x: b.x * k + cos(ang + d) * len, y: b.y * k + sin(ang + d) * len))
                }
            }
        }
        .stroke(chosen == s.id ? p.red.color : tint(s.color, p).opacity(0.8), lineWidth: 2)
        .contentShape(Path { $0.addRect(CGRect(x: min(a.x, b.x) * k - 8, y: min(a.y, b.y) * k - 8, width: abs(b.x - a.x) * k + 16, height: abs(b.y - a.y) * k + 16)) })
        .onTapGesture { chosen = s.id }
    }

    private func shape(_ s: Studio.Shape, _ p: Palette, _ k: CGFloat) -> some View {
        let c = tint(s.color, p)
        let on = chosen == s.id
        return ZStack {
            switch s.type {
            case "ellipse": Ellipse().fill(c.opacity(0.08)).overlay(Ellipse().strokeBorder(on ? p.red.color : c, lineWidth: on ? 2.5 : 1.5))
            case "sticky": RoundedRectangle(cornerRadius: 4).fill((s.color == nil || s.color == "default" ? Color.yellow : c).opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? p.red.color : .clear, lineWidth: 2.5))
            case "text": Rectangle().fill(Color.clear).overlay(Rectangle().strokeBorder(on ? p.red.color : .clear, style: StrokeStyle(lineWidth: 1.5, dash: [4])))
            default: RoundedRectangle(cornerRadius: 8).fill(c.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? p.red.color : c, lineWidth: on ? 2.5 : 1.5))
            }
            Text(s.text ?? "").font(theme.font(13 * k)).foregroundStyle(p.fg.color).multilineTextAlignment(.center).padding(6 * k)
        }
        .frame(width: max(s.w, 20) * k, height: max(s.h, 20) * k)
        .offset(x: s.x * k, y: s.y * k)
        .onTapGesture(count: 2) { text = s.text ?? ""; editing = s.id }
        .onTapGesture {
            if joining, let from = chosen, from != s.id {
                board.shapes.append(Studio.Shape(id: "s_" + String(Studio.newID("x").suffix(8)), type: "arrow", x: 0, y: 0, w: 0, h: 0, from: from, to: s.id))
                dirty = true
                joining = false
            }
            chosen = s.id
        }
        .gesture(DragGesture(minimumDistance: 4).onChanged { g in
            guard let i = index(s.id) else { return }
            chosen = s.id
            board.shapes[i].x = max(0, board.shapes[i].x + g.translation.width / k - (dragLast[s.id]?.width ?? 0))
            board.shapes[i].y = max(0, board.shapes[i].y + g.translation.height / k - (dragLast[s.id]?.height ?? 0))
            dragLast[s.id] = CGSize(width: g.translation.width / k, height: g.translation.height / k)
            dirty = true
        }.onEnded { _ in dragLast[s.id] = nil })
    }

    @State private var dragLast: [String: CGSize] = [:]

    private func add(_ type: String) {
        let n = board.shapes.count
        let w: Double = type == "text" ? 160 : type == "sticky" ? 150 : 180
        let h: Double = type == "text" ? 40 : type == "sticky" ? 120 : 80
        let s = Studio.Shape(id: "s_" + String(Studio.newID("x").suffix(8)), type: type, x: 40 + Double(n % 3) * 240, y: 40 + Double(n / 3) * 140,
                             w: w, h: h, text: type == "text" ? "Text" : "", color: nil)
        board.shapes.append(s)
        chosen = s.id
        dirty = true
        text = s.text ?? ""
        editing = s.id
    }

    private func toolbar(_ p: Palette) -> some View {
        HStack(spacing: 6) {
            if let id = chosen, let i = index(id) {
                Button("Text") { text = board.shapes[i].text ?? ""; editing = id }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
                Menu {
                    ForEach(Self.colors, id: \.self) { c in Button(c.capitalized) { board.shapes[i].color = c; dirty = true } }
                } label: { Text("Colour").font(theme.font(12)).foregroundStyle(p.fg.color).padding(.horizontal, 10).frame(height: 30).box(p.panel.color, border: p.border.color, radius: 6) }
                Button(joining ? "Tap another…" : "Arrow to…") { joining.toggle() }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12, primary: joining))
                Spacer()
                Button { board.shapes.removeAll { $0.id == id || $0.from == id || $0.to == id }; chosen = nil; dirty = true } label: {
                    Icon("trash", size: 14, color: p.colorError.color).frame(width: 34, height: 30)
                }
                .buttonStyle(.plain)
            } else {
                ForEach([("Box", "rect"), ("Oval", "ellipse"), ("Sticky", "sticky"), ("Text", "text")], id: \.1) { t, k in
                    Button(t) { add(k) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(p.panel.color.ignoresSafeArea(edges: .bottom))
    }

    private func save(force: Bool) async {
        do { board = try await side.save(board, force: force); dirty = false; problem = nil }
        catch is StudioSide.Conflict { conflict = true }
        catch { problem = error.localizedDescription }
    }
}

// MARK: - Home (apps)

struct HomeWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State var side: StudioSide
    @ObservedObject private var nav = StudioNav.shared
    @ObservedObject private var events = ServerEvents.shared
    @State private var list: [Studio.Page] = []
    @State private var open: Studio.Page?
    @State private var problem: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            SidePicker(side: $side)
            Text("Apps the model built for you. Ask for one: “make me a habit tracker”, “an app to split bills”. What you enter in an app stays in it.")
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(theme.font(11.5)).foregroundStyle(p.colorError.color) }
            ScrollView {
                if list.isEmpty { studioEmpty(theme, "No apps yet.") }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 12)], spacing: 14) {
                    ForEach(list) { a in
                        Button { open = a } label: {
                            VStack(spacing: 6) {
                                Text(a.icon).font(.system(size: 30)).frame(width: 60, height: 60)
                                    .background(p.red.alpha(0.12).color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                Text(a.name).font(theme.font(11)).foregroundStyle(p.fg.color).lineLimit(1)
                            }
                        }
                        .buttonStyle(PressScale())
                        .contextMenu { Button("Delete", role: .destructive) { Task { try? await side.deleteApp(a.id); await load() } } }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(maxHeight: 560)
        .task(id: side) { await load() }
        .onAppear(perform: take)
        .onChange(of: nav.target) { _, _ in take() }
        .onChange(of: events.tick) { _, _ in if events.last?.event.str("event") == "app.changed" { Task { await load() } } }
        .fullScreenCover(item: $open, onDismiss: { Task { await load() } }) { a in AppScreen(side: side, app: a) }
    }

    private func take() {
        switch nav.target {
        case .app(let s, let id):
            nav.target = nil
            side = s
            Task { open = try? await s.app(id) }
        case .home(let s):
            nav.target = nil
            side = s
        default: break
        }
    }

    private func load() async {
        do { list = try await side.apps(); problem = nil } catch { problem = error.localizedDescription }
    }
}

/// An app, full screen: its page, Change it (asks the model), its versions, rename and delete.
struct AppScreen: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let side: StudioSide
    @State var app: Studio.Page
    @State private var renaming = false
    @State private var name = ""
    @State private var icon = ""
    @State private var deleting = false

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { Icon("x", size: 15, color: p.fg.color).frame(width: 32, height: 32) }.buttonStyle(.plain)
                Text(app.icon).font(.system(size: 17))
                Text(app.name).font(theme.font(15, .semibold)).foregroundStyle(p.fg.color).lineLimit(1)
                Spacer()
                Button("Change it") {
                    StudioNav.shared.ask = "Change the app “\(app.name)” (\(app.id)): "
                    dismiss()
                }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12.5))
                Menu {
                    if app.versions.count > 1 {
                        Menu("Versions") {
                            ForEach(app.versions.reversed(), id: \.n) { v in
                                Button("Version \(v.n)" + (v.note.isEmpty ? "" : " · " + v.note)) {
                                    Task { try? await side.back(app: app.id, to: v.n); if let a = try? await side.app(app.id) { app = a } }
                                }
                            }
                        }
                    }
                    Button("Rename") { name = app.name; icon = app.icon; renaming = true }
                    Button("Delete", role: .destructive) { deleting = true }
                } label: { Icon("more", size: 15, color: p.fg.color).frame(width: 32, height: 32) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if let src = side.source(app: app) {
                WebPane(source: src, ask: { StudioNav.shared.ask = $0; dismiss() }, storage: side.storage(app.id))
            } else {
                Spacer()
            }
        }
        .background(theme.bg.ignoresSafeArea())
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $name)
            TextField("Icon (an emoji)", text: $icon)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { try? await side.rename(app: app.id, name: name, icon: icon); if let a = try? await side.app(app.id) { app = a } } }
        }
        .confirmationDialog("Delete “\(app.name)” and its data?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { try? await side.deleteApp(app.id); dismiss() } }
        }
    }
}

// MARK: - In the chat

/// Under a tool step that made something: the widget itself, or a card that opens the document, board or app.
struct StudioStepExtras: View {
    @ObservedObject var chat: ChatSession
    let steps: [ChatMessage]
    let maxWidth: CGFloat

    var body: some View {
        let side = StudioSide.of(chat)
        let marks = steps.filter { !$0.running }.flatMap { Studio.marks(in: $0.detail, tool: $0.tool) }
        // a server chat's sub-agent: its own window, live while it works
        if let r = chat.remote, let s = r.session, let step = steps.last(where: { $0.tool == "agent" || $0.tool == "run_agent" }) {
            SubAgentCard(server: r.server, session: s, task: (step.args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["task"] as? String,
                         running: step.running)
                .frame(maxWidth: maxWidth).padding(.vertical, 4)
        }
        // what the server sent (send_file, image_generate): the picture, or the file to save
        if let r = chat.remote {
            let sent = steps.filter { !$0.running }.flatMap { SentFile.all(in: $0.detail) }
            ForEach(sent, id: \.id) { f in SentFileCard(server: r.server, file: f).frame(maxWidth: maxWidth).padding(.vertical, 4) }
        }
        ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
            Group {
                switch m {
                case .widget(let id, let n): WidgetCard(side: side, id: id, version: n)
                case .app(let id): OpenCard(icon: "box", title: "App on the Home screen", action: "Open") { StudioNav.shared.target = .app(side, id) }
                case .doc(let id): OpenCard(icon: "note", title: "Document", action: "Open") { StudioNav.shared.target = .doc(side, id) }
                case .board(let id): OpenCard(icon: "palette", title: "Board", action: "Open") { StudioNav.shared.target = .board(side, id) }
                }
            }
            .frame(maxWidth: maxWidth).padding(.vertical, 4)
        }
    }
}

private struct OpenCard: View {
    @Environment(ThemeStore.self) private var theme
    let icon: String, title: String, action: String
    let open: () -> Void

    var body: some View {
        let p = theme.palette
        Button(action: open) {
            HStack(spacing: 8) {
                Icon(icon, size: 14, color: p.red.color)
                Text(title).font(theme.font(12.5)).foregroundStyle(p.fg.color)
                Spacer()
                Text(action + " ↗").font(theme.font(12)).foregroundStyle(p.red.color)
            }
            .padding(.horizontal, 12).frame(height: 38)
            .box(p.panel.color, border: p.border.color, radius: 10)
        }
        .buttonStyle(PressScale())
    }
}

/// A widget: its page in the chat, sized to it; Open for the whole screen, Add to Home to keep it as an app.
struct WidgetCard: View {
    @Environment(ThemeStore.self) private var theme
    let side: StudioSide
    let id: String
    let version: Int
    @State private var loaded: (title: String, source: WebPane.Source, versions: Int)?
    @State private var height: CGFloat = 220
    @State private var full = false
    @State private var note: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Icon("grid", size: 13, color: p.red.color)
                Text(loaded?.title ?? "Widget").font(theme.font(12, .semibold)).foregroundStyle(p.fg.color).lineLimit(1)
                if let n = loaded?.versions, n > 1 { Text("v\(version)").font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color) }
                Spacer()
                if let note { Text(note).font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.55).color) }
                Button("Add to Home") {
                    Task {
                        do { _ = try await side.addToHome(widget: id, version: version); note = "On Home" }
                        catch { note = error.localizedDescription }
                    }
                }
                .font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain)
                Button("Open ↗") { full = true }.font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain)
            }
            .padding(.horizontal, 12).frame(height: 34)
            if let l = loaded {
                WebPane(source: l.source, height: $height, ask: { StudioNav.shared.ask = $0 }, scrolls: false)
                    .frame(height: min(height, 480))
            } else {
                ProgressView().frame(maxWidth: .infinity).frame(height: 80)
            }
        }
        .box(p.panel.color, border: p.border.color, radius: 10)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task { loaded = await side.widget(id, version) }
        .fullScreenCover(isPresented: $full) {
            VStack(spacing: 0) {
                HStack {
                    Text(loaded?.title ?? "Widget").font(theme.font(15, .semibold)).foregroundStyle(p.fg.color)
                    Spacer()
                    Button { full = false } label: { Icon("x", size: 15, color: p.fg.color).frame(width: 32, height: 32) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                if let l = loaded { WebPane(source: l.source, ask: { StudioNav.shared.ask = $0; full = false }) }
            }
            .background(theme.bg.ignoresSafeArea())
        }
    }
}

extension StudioNav {
    /// For trying it in the simulator (NANOCODE_DEV_OPEN=studio): an app that counts its visits through
    /// nanocode.storage, a board and a document on this iPhone; NANOCODE_DEV_STUDIO=board or doc opens those.
    static func devSample() {
        let s = LocalStudio.shared
        if s.apps.isEmpty {
            _ = try? StudioTools.run("app", ["action": "create", "name": "Counter", "icon": "🔢",
                "html": "<h1 id=n style='font:40px sans-serif;color:#e44'>…</h1><button onclick=\"nanocode.ask('hi from app')\">Ask</button><script>(async()=>{const v=((await nanocode.storage.get('visits'))||0)+1;await nanocode.storage.set('visits',v);document.getElementById('n').textContent='Visit '+v;})()</script>"])
            _ = try? StudioTools.run("canvas", ["action": "create", "title": "Flow", "shapes": [
                ["id": "a", "type": "rect", "x": 20, "y": 30, "w": 160, "h": 70, "text": "Idea"],
                ["id": "b", "type": "sticky", "x": 220, "y": 160, "w": 150, "h": 110, "text": "Try it", "color": "yellow"],
                ["type": "arrow", "from": "a", "to": "b"]] as [[String: Any]]])
            _ = try? StudioTools.run("document", ["action": "create", "title": "Notes", "content": "# Notes\n\n- one\n- **two**"])
        }
        guard let a = s.apps.first else { return }
        let want = ProcessInfo.processInfo.environment["NANOCODE_DEV_STUDIO"] ?? "app"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            shared.target = want == "board" ? .board(.phone, s.boards.first?.id ?? "")
                : want == "doc" ? .doc(.phone, s.docs.first?.id ?? "") : .app(.phone, a.id)
        }
    }
}

private struct SubAgentCard: View {
    let server: UUID, session: String
    let task: String?
    let running: Bool
    @State private var open = false

    var body: some View {
        OpenCard(icon: "bot", title: running ? "Sub-agent working" : "Sub-agent", action: "Watch") { open = true }
            .sheet(isPresented: $open) { SubAgentsView(server: server, session: session, task: task) }
    }
}

/// A file the server sent to the user: "sent to the user: name (size) [file:id:mime]", kept at /v1/files/{id}.
struct SentFile: Hashable {
    let id: String, name: String, size: String, mime: String

    static func all(in text: String) -> [SentFile] {
        guard let re = try? NSRegularExpression(pattern: #"sent to the user: (.+?) \(([^)]*)\) \[file:([A-Za-z0-9_-]+):([^\]]+)\]"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            SentFile(id: ns.substring(with: $0.range(at: 3)), name: ns.substring(with: $0.range(at: 1)),
                     size: ns.substring(with: $0.range(at: 2)), mime: ns.substring(with: $0.range(at: 4)))
        }
    }
}

private struct SentFileCard: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    let file: SentFile
    @State private var image: UIImage?
    @State private var saved: URL?
    @State private var failed: String?
    @State private var share = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 420).clipShape(RoundedRectangle(cornerRadius: 8))
                    .contextMenu { Button("Save to Photos") { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil) }; Button("Share…") { share = true } }
            }
            HStack(spacing: 8) {
                Icon(file.mime.hasPrefix("image/") ? "image" : "download", size: 14, color: p.red.color)
                Text(file.name).font(theme.font(12.5)).foregroundStyle(p.fg.color).lineLimit(1)
                Text(file.size).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                Spacer()
                if let failed { Text(failed).font(theme.font(11)).foregroundStyle(p.red.color).lineLimit(1) }
                else { Button("Share ↗") { Task { await fetch(); if saved != nil { share = true } } }.font(theme.font(12)).foregroundStyle(p.red.color).buttonStyle(.plain) }
            }
        }
        .padding(10).box(p.panel.color, border: p.border.color, radius: 8)
        .task { if file.mime.hasPrefix("image/") { await fetch() } }
        .sheet(isPresented: $share) { if let saved { ShareSheet(items: [saved]) } }
    }

    /// Fetched once, with the server's key, into Caches (the system may clear it): never into the phone's chats.
    private func fetch() async {
        if saved != nil { return }
        guard let (session, req) = Connections.shared.authorized(server, "/v1/files/" + file.id) else { failed = "no key on this iPhone"; return }
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { failed = "gone from the server"; return }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("sent/" + file.id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent((file.name as NSString).lastPathComponent)
            try data.write(to: url)
            saved = url
            if file.mime.hasPrefix("image/") { image = UIImage(data: data) }
        } catch { failed = "couldn't fetch it" }
    }
}
