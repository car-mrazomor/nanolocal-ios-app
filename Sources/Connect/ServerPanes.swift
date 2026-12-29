import SwiftUI

/// A server's own panes, as the page has them: what changed in its project, its files and a terminal, the ports
/// listening there, its plugins, and (for its owner) the people and devices that can use it.
struct ServerWindow: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject private var connections = Connections.shared
    @State private var server: UUID?
    @State private var tab: Tab = .changes

    enum Tab: String, CaseIterable { case changes = "Changes", files = "Files", terminal = "Terminal", ports = "Ports", plugins = "Plugins", people = "People" }

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            if connections.servers.isEmpty {
                Text("Add a nanocode server (Settings → Servers) to see its project's changes, files, terminal, ports and plugins here.")
                    .font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color).padding(.vertical, 14)
            } else if let id = server {
                if connections.servers.count > 1 {
                    Picker("Server", selection: Binding(get: { id }, set: { server = $0 })) {
                        ForEach(connections.servers) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu).tint(p.fg.color)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs(id), id: \.self) { t in
                            Button { tab = t } label: {
                                Text(t.rawValue).font(theme.font(11.5, tab == t ? .semibold : .regular))
                                    .foregroundStyle((tab == t ? p.fg : p.fg.alpha(0.6)).color)
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .background((tab == t ? p.red.alpha(0.12) : p.fg.alpha(0.04)).color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Group {
                    switch tab {
                    case .changes: ChangesPane(server: id)
                    case .files: FilesPane(server: id)
                    case .terminal: TerminalPane(server: id)
                    case .ports: PortsPane(server: id)
                    case .plugins: PluginsPane(server: id)
                    case .people: PeoplePane(server: id)
                    }
                }
                .id(id.uuidString + tab.rawValue)
            }
        }
        .frame(maxHeight: 600)
        .onAppear {
            server = server ?? chat.remote?.server ?? connections.servers.first?.id
            // for trying it in the simulator: NANOCODE_DEV_TAB=Terminal
            if let t = ProcessInfo.processInfo.environment["NANOCODE_DEV_TAB"].flatMap(Tab.init(rawValue:)) { tab = t }
        }
    }

    /// People is the owner's; the terminal and file editing need more than a viewer.
    private func tabs(_ id: UUID) -> [Tab] {
        let me = connections.role(id)
        return Tab.allCases.filter { t in
            switch t {
            case .people: return me.isOwner
            case .terminal: return me.canSend
            default: return true
            }
        }
    }
}

/// Loads JSON from a server, with a line for what went wrong.
private struct Loaded<Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    let path: String
    var reload = 0
    @ViewBuilder let content: (JSON) -> Content
    @State private var json: JSON?
    @State private var problem: String?

    var body: some View {
        Group {
            if let json { content(json) }
            else if let problem { Text(problem).font(theme.font(12)).foregroundStyle(theme.palette.fg.alpha(0.55).color).padding(.vertical, 12) }
            else { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20) }
        }
        .task(id: path + "\(reload)") {
            guard let c = Connections.shared.client(server) else { problem = "No key for this server."; return }
            do { json = try await c.get(path); problem = nil } catch { problem = error.localizedDescription }
        }
    }
}

private func mono(_ theme: ThemeStore, _ size: CGFloat = 11.5) -> Font { .system(size: size, design: .monospaced) }

// MARK: Changes

private struct ChangesPane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    @State private var open: String?
    @State private var reload = 0

    var body: some View {
        let p = theme.palette
        Loaded(server: server, path: "/v1/changes", reload: reload) { j in
            let files = j.arr("files") ?? []
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(j.str("branch") ?? "") · \(files.count) files · +\(Int(j.num("additions") ?? 0)) −\(Int(j.num("deletions") ?? 0))")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.55).color)
                    Spacer()
                    Button { reload += 1 } label: { Icon("refresh", size: 13, color: p.fg.alpha(0.6).color) }.buttonStyle(.plain)
                }
                if files.isEmpty { Text("Nothing changed since the last commit.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(files.indices, id: \.self) { i in file(files[i], p) }
                    }
                }
            }
        }
    }

    private func file(_ f: JSON, _ p: Palette) -> some View {
        let path = f.str("path") ?? ""
        let shown = open == path
        return VStack(alignment: .leading, spacing: 2) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = shown ? nil : path } } label: {
                HStack(spacing: 6) {
                    Text(String((f.str("status") ?? "m").prefix(1)).uppercased()).font(mono(theme, 11)).foregroundStyle(p.red.color).frame(width: 14)
                    Text(path).font(mono(theme, 11.5)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Text("+\(Int(f.num("additions") ?? 0))").font(mono(theme, 10.5)).foregroundStyle(p.colorSuccess.color)
                    Text("−\(Int(f.num("deletions") ?? 0))").font(mono(theme, 10.5)).foregroundStyle(p.colorError.color)
                }
                .padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if shown {
                if f.bool("binary") { Text("binary file").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color) }
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array((f.arr("hunks") ?? []).enumerated()), id: \.offset) { _, h in
                            Text(h.str("header") ?? "").font(mono(theme, 10.5)).foregroundStyle(p.fg.alpha(0.45).color).padding(.vertical, 2)
                            ForEach(Array((h.arr("lines") ?? []).enumerated()), id: \.offset) { _, l in
                                let t = l.str("t") ?? " "
                                Text((t == "+" ? "+ " : t == "-" ? "− " : "  ") + (l.str("text") ?? ""))
                                    .font(mono(theme, 11)).foregroundStyle(p.fg.color)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background((t == "+" ? p.colorSuccess.alpha(0.12) : t == "-" ? p.colorError.alpha(0.12) : p.bg.alpha(0)).color)
                            }
                        }
                    }
                }
                .padding(6).box(p.inputBg.color, border: p.border.color, radius: 6)
            }
        }
    }
}

// MARK: Files

private struct FilesPane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    @State private var machine = "local"
    @State private var path = ""
    @State private var file: String?
    @State private var text = ""
    @State private var original = ""
    @State private var note: String?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Loaded(server: server, path: "/v1/machines") { j in
                let ms = j.arr("data") ?? []
                if ms.count > 1 {
                    Picker("Machine", selection: $machine) { ForEach(ms.indices, id: \.self) { i in Text(ms[i].str("name") ?? "").tag(ms[i].str("id") ?? "") } }
                        .pickerStyle(.menu).tint(p.fg.color)
                }
            }
            if let file {
                HStack {
                    Button { self.file = nil } label: { Icon("back", size: 13, color: p.fg.color).frame(width: 26, height: 26) }.buttonStyle(.plain)
                    Text(file).font(mono(theme, 11)).foregroundStyle(p.fg.alpha(0.7).color).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if let note { Text(note).font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color) }
                    if Connections.shared.role(server).canSend {
                        Button("Save") { save() }.buttonStyle(PageButtonStyle(radius: 6, height: 26, fontSize: 11.5, primary: text != original)).disabled(text == original)
                    }
                }
                TextEditor(text: $text).font(mono(theme, 11.5)).foregroundStyle(p.fg.color).scrollContentBackground(.hidden)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .frame(minHeight: 360).box(p.inputBg.color, border: p.border.color, radius: 6)
            } else {
                HStack(spacing: 6) {
                    if !path.isEmpty {
                        Button { path = (path as NSString).deletingLastPathComponent } label: { Icon("back", size: 13, color: p.fg.color).frame(width: 26, height: 26) }
                            .buttonStyle(.plain)
                    }
                    Text(path.isEmpty ? "the project" : path).font(mono(theme, 11)).foregroundStyle(p.fg.alpha(0.6).color).lineLimit(1).truncationMode(.head)
                }
                Loaded(server: server, path: "/v1/machines/\(machine)/files?path=" + (path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) { j in
                    let items = (j.arr("items") ?? []).sorted { ($0.bool("dir") ? 0 : 1, $0.str("name") ?? "") < ($1.bool("dir") ? 0 : 1, $1.str("name") ?? "") }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items.indices, id: \.self) { i in
                                let it = items[i], name = it.str("name") ?? ""
                                Button { open(name, dir: it.bool("dir")) } label: {
                                    HStack(spacing: 8) {
                                        Icon(it.bool("dir") ? "folder" : "file", size: 13, color: p.fg.alpha(0.6).color)
                                        Text(name).font(mono(theme, 12)).foregroundStyle(p.fg.color).lineLimit(1)
                                        Spacer()
                                        if !it.bool("dir"), let n = it.num("size") { Text(ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)).font(theme.font(10)).foregroundStyle(p.fg.alpha(0.45).color) }
                                    }
                                    .padding(.vertical, 6).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func open(_ name: String, dir: Bool) {
        let full = path.isEmpty ? name : path + "/" + name
        if dir { path = full; return }
        Task {
            guard let c = Connections.shared.client(server) else { return }
            do {
                let j = try await c.get("/v1/machines/\(machine)/file?path=" + (full.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
                if j.bool("binary") { note = "a binary file"; return }
                text = j.str("text") ?? ""
                original = text
                note = nil
                file = full
            } catch { note = error.localizedDescription }
        }
    }

    private func save() {
        guard let f = file, let c = Connections.shared.client(server) else { return }
        Task {
            do { _ = try await c.call("PUT", "/v1/machines/\(machine)/file", ["path": f, "text": text]); original = text; note = "Saved" }
            catch { note = error.localizedDescription }
        }
    }
}

// MARK: Terminal

private struct TerminalPane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    @State private var id: String?
    @State private var screen = ""
    @State private var line = ""
    @State private var alive = true
    @State private var problem: String?
    @State private var stream: Task<Void, Never>?

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView([.vertical]) {
                    Text(screen.isEmpty ? (problem ?? "Starting…") : screen)
                        .font(mono(theme, 11)).foregroundStyle(p.fg.color).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(minHeight: 320)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: screen) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            HStack(spacing: 6) {
                TextField("", text: $line, prompt: Text(alive ? "Command" : "Ended").foregroundStyle(p.fg.alpha(0.35).color))
                    .font(mono(theme, 12)).foregroundStyle(p.fg.color).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(.horizontal, 8).frame(height: 32).box(p.inputBg.color, border: p.inputBorder.color, radius: 6)
                    .onSubmit { type(line + "\r"); line = "" }
                    .disabled(!alive)
                Button("⌃C") { type("\u{3}") }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12)).disabled(!alive)
                Button("Tab") { type(line + "\t"); line = "" }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12)).disabled(!alive)
            }
            Text("A shell on the server's machine, in its project. It ends when you close this.")
                .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
        }
        .task { await start() }
        .onDisappear {
            stream?.cancel()
            if let id, let c = Connections.shared.client(server) { Task { _ = try? await c.call("DELETE", "/v1/terminals/" + id) } }
        }
    }

    private func start() async {
        guard let c = Connections.shared.client(server) else { return }
        do {
            let t = try await c.post("/v1/terminals", ["machine": "local", "cols": 56, "rows": 30])
            guard let tid = t.str("id") else { return }
            id = tid
            stream = Task { await follow(tid) }
        } catch { problem = error.localizedDescription; alive = false }
    }

    private func follow(_ tid: String) async {
        var end = 0
        var raw = ""
        while !Task.isCancelled {
            guard let (session, req) = Connections.shared.authorized(server, "/v1/terminals/\(tid)/stream?after=\(end)") else { return }
            do {
                let (bytes, response) = try await session.bytes(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { alive = false; return }
                for try await l in bytes.lines {
                    if l.hasPrefix("event: end") { alive = false; return }
                    guard l.hasPrefix("data:"), let j = (try? JSONSerialization.jsonObject(with: Data(l.dropFirst(5).utf8))) as? JSON else { continue }
                    if let d = j.str("d"), let data = Data(base64Encoded: d) { raw += String(decoding: data, as: UTF8.self) }
                    end = Int(j.num("end") ?? Double(end))
                    if raw.count > 60_000 { raw = String(raw.suffix(40_000)) }
                    screen = Self.plain(raw)
                }
            } catch { if Task.isCancelled { return } }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func type(_ s: String) {
        guard let id, let c = Connections.shared.client(server) else { return }
        Task { _ = try? await c.post("/v1/terminals/\(id)/input", ["data": s]) }
    }

    /// The terminal's text without its colours and cursor moves: lines as they'd read.
    static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\x1B\][^\x07\x1B]*(\x07|\x1B\\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\x1B[()][0-9A-Za-z]|\x1B[=>78]"#, with: "", options: .regularExpression)
        var out: [String] = []
        for raw in t.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            var line: [Character] = []
            var col = 0
            for ch in raw {
                switch ch {
                case "\r": col = 0
                case "\u{08}": col = max(0, col - 1)
                case "\u{07}": break
                default:
                    if col < line.count { line[col] = ch } else { line.append(ch) }
                    col += 1
                }
            }
            out.append(String(line))
        }
        return out.suffix(600).joined(separator: "\n")
    }
}

// MARK: Ports

private struct PortsPane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID

    var body: some View {
        let p = theme.palette
        Loaded(server: server, path: "/v1/ports") { j in
            let ports = j.arr("data") ?? []
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if ports.isEmpty { Text("Nothing listening.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color) }
                    ForEach(ports.indices, id: \.self) { i in
                        let o = ports[i]
                        HStack(spacing: 8) {
                            Text("\(Int(o.num("port") ?? 0))").font(mono(theme, 13)).foregroundStyle((o.bool("here") ? p.red : p.fg).color).frame(width: 56, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((o.str("command") ?? "") + (o.bool("nanocode") ? " · this server" : "")).font(theme.font(12)).foregroundStyle(p.fg.color)
                                Text((o.bool("local_only") ? "only on that machine" : "on its network") + ((o.str("cwd") ?? "").isEmpty ? "" : " · " + (o.str("cwd") ?? "")))
                                    .font(theme.font(10)).foregroundStyle(p.fg.alpha(0.45).color).lineLimit(1).truncationMode(.head)
                            }
                            Spacer()
                            if !o.bool("local_only"), let u = link(Int(o.num("port") ?? 0)) { Link("Open ↗", destination: u).font(theme.font(11.5)).foregroundStyle(p.red.color) }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    /// The port on the server's host, for one that listens on its network.
    private func link(_ port: Int) -> URL? {
        guard let host = Connections.shared.server(server)?.url?.host else { return nil }
        return URL(string: "http://\(host):\(port)")
    }
}

// MARK: Plugins

private struct PluginsPane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    @State private var reload = 0

    var body: some View {
        let p = theme.palette
        Loaded(server: server, path: "/v1/plugins", reload: reload) { j in
            let list = j.arr("data") ?? []
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if list.isEmpty {
                        Text("No plugins. They live in \(j.str("folder") ?? "~/.nanocode/plugins") on the server.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color)
                    }
                    ForEach(list.indices, id: \.self) { i in
                        let pl = list[i], name = pl.str("name") ?? "", on = (pl.str("status") ?? "") != "off"
                        HStack(spacing: 8) {
                            Icon("puzzle", size: 14, color: p.fg.alpha(0.6).color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).font(theme.font(13)).foregroundStyle(p.fg.color)
                                Text([pl.str("scope"), pl.str("status"), pl.str("error")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(theme.font(10.5)).foregroundStyle((pl.str("error") == nil ? p.fg.alpha(0.5) : p.colorError).color).lineLimit(2)
                            }
                            Spacer()
                            if Connections.shared.role(server).isOwner {
                                Button { Task { _ = try? await Connections.shared.client(server)?.post("/v1/plugins/\(name)/\(on ? "off" : "on")"); reload += 1 } } label: { MiniSwitch(on: on) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }
}

// MARK: People (the owner's)

private struct PeoplePane: View {
    @Environment(ThemeStore.self) private var theme
    let server: UUID
    @State private var reload = 0
    @State private var role = "editor"
    @State private var made: URL?
    @State private var problem: String?

    var body: some View {
        let p = theme.palette
        Loaded(server: server, path: "/v1/remote", reload: reload) { j in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("INVITE SOMEONE").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color)
                    HStack(spacing: 6) {
                        Picker("Role", selection: $role) { Text("Editor").tag("editor"); Text("Viewer").tag("viewer") }.pickerStyle(.segmented).frame(width: 170)
                        Button("Make a link") { invite() }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12.5, primary: true))
                    }
                    if let made {
                        HStack(spacing: 6) {
                            Text(made.absoluteString).font(mono(theme, 10.5)).foregroundStyle(p.fg.alpha(0.7).color).lineLimit(1).truncationMode(.middle)
                            ShareLink(item: made) { Icon("send", size: 13, color: p.red.color) }
                            Button { UIPasteboard.general.url = made } label: { Icon("copy", size: 13, color: p.red.color) }.buttonStyle(.plain)
                        }
                        Text("Shown once: it works for 7 days, for one person.").font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
                    }
                    if let problem { Text(problem).font(theme.font(11)).foregroundStyle(p.colorError.color) }
                    let invites = j.arr("invites") ?? []
                    if !invites.isEmpty {
                        Text("OPEN INVITES").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color).padding(.top, 6)
                        ForEach(invites.indices, id: \.self) { i in
                            let v = invites[i]
                            HStack {
                                Text((v.str("role") ?? "") + ((v.str("note") ?? "").isEmpty ? "" : " · " + (v.str("note") ?? ""))).font(theme.font(12)).foregroundStyle(p.fg.color)
                                Spacer()
                                Button("Cancel") { post("/v1/remote/invites/\(v.str("id") ?? "")/revoke") }.font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain)
                            }
                        }
                    }
                    Text("PEOPLE AND DEVICES").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color).padding(.top, 6)
                    let devices = j.arr("devices") ?? []
                    if devices.isEmpty { Text("Only you, with the key.").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color) }
                    ForEach(devices.indices, id: \.self) { i in
                        let d = devices[i], id = d.str("id") ?? ""
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.str("name") ?? "device").font(theme.font(13)).foregroundStyle(p.fg.color)
                                Text((d.str("role") ?? "owner") + (d.num("seen").map { " · seen " + Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named)) } ?? ""))
                                    .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                            }
                            Spacer()
                            Menu {
                                ForEach(["owner", "editor", "viewer"], id: \.self) { r in Button("Make " + r) { post("/v1/remote/devices/\(id)/role", ["role": r]) } }
                                Button("Sign out", role: .destructive) { post("/v1/remote/devices/\(id)/sign-out") }
                            } label: { Icon("more", size: 14, color: p.fg.alpha(0.6).color).frame(width: 28, height: 28) }
                        }
                    }
                }
            }
        }
    }

    private func post(_ path: String, _ body: [String: Any] = [:]) {
        Task {
            do { _ = try await Connections.shared.client(server)?.post(path, body); reload += 1; problem = nil }
            catch { problem = error.localizedDescription }
        }
    }

    private func invite() {
        Task {
            guard let c = Connections.shared.client(server), let base = Connections.shared.server(server)?.url else { return }
            do {
                let j = try await c.post("/v1/remote/invites", ["role": role, "days": 7, "uses": 1])
                guard let code = j.str("code") ?? (j["invite"] as? JSON)?.str("code") else { return }
                var u = URLComponents(url: base, resolvingAgainstBaseURL: false)
                u?.path = "/"
                u?.fragment = "invite=" + code
                made = u?.url
                reload += 1
                problem = nil
            } catch { problem = error.localizedDescription }
        }
    }
}

// MARK: Sub-agents

/// A server chat's sub-agents (the `agent` tool): each one's task, steps and report, live while it works.
struct SubAgentsView: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    let server: UUID
    let session: String
    var task: String? = nil
    @ObservedObject private var events = ServerEvents.shared
    @State private var list: [JSON] = []
    @State private var chosen: String?
    @State private var agent: JSON = [:]

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Icon("bot", size: 15, color: p.red.color)
                Text("Sub-agent" + ((agent.str("label")).map { ": " + $0 } ?? "")).font(theme.font(15, .semibold)).foregroundStyle(p.fg.color).lineLimit(1)
                Spacer()
                Button { dismiss() } label: { Icon("x", size: 15, color: p.fg.color).frame(width: 32, height: 32) }.buttonStyle(.plain)
            }
            if list.count > 1 {
                Picker("Sub-agent", selection: Binding(get: { chosen ?? "" }, set: { chosen = $0 })) {
                    ForEach(list.indices, id: \.self) { i in Text(list[i].str("label") ?? "").tag(list[i].str("id") ?? "") }
                }
                .pickerStyle(.menu).tint(p.fg.color)
            }
            if !agent.isEmpty {
                let secs = Int((agent.num("ended") ?? Date().timeIntervalSince1970) - (agent.num("started") ?? 0))
                Text((agent.str("status") == "running" ? "working" : agent.str("status") ?? "") + " · \(Int(agent.num("steps") ?? 0)) steps · " + (secs < 60 ? "\(secs)s" : "\(secs / 60)m \(secs % 60)s"))
                    .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.55).color)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((agent.arr("messages") ?? []).enumerated()), id: \.offset) { _, m in message(m, p) }
                    if list.isEmpty { Text(task == nil ? "No sub-agents in this chat yet." : "It's starting…").font(theme.font(12)).foregroundStyle(p.fg.alpha(0.5).color) }
                }
            }
        }
        .padding(16)
        .background(theme.bg.ignoresSafeArea())
        .task { await load() }
        .onChange(of: chosen) { _, _ in Task { await load() } }
        .onChange(of: events.tick) { _, _ in
            if (events.last?.event.str("event") ?? "").hasPrefix("agent.") { Task { await load() } }
        }
    }

    @ViewBuilder private func message(_ m: JSON, _ p: Palette) -> some View {
        switch m.str("role") {
        case "user":
            VStack(alignment: .leading, spacing: 2) {
                Text("TASK").font(theme.font(10, .semibold)).foregroundStyle(p.fg.alpha(0.5).color)
                Text(m.str("content") ?? "").font(theme.font(12.5)).foregroundStyle(p.fg.color)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).box(p.panel.color, border: p.border.color, radius: 8)
        case "assistant":
            VStack(alignment: .leading, spacing: 4) {
                if let t = m.str("content"), !t.isEmpty { MarkdownView(text: t) }
                ForEach(Array((m.arr("tool_calls") ?? []).enumerated()), id: \.offset) { _, c in
                    let f = c["function"] as? JSON ?? [:]
                    let args = (f.str("arguments")?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } ?? [:]
                    let what = args.str("path") ?? args.str("pattern") ?? args.str("query") ?? args.str("url") ?? args.str("command") ?? ""
                    HStack(spacing: 6) {
                        Text((f.str("name") ?? "?").uppercased()).font(theme.font(11, .semibold)).foregroundStyle(p.red.color)
                        Text(what).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.fg.alpha(0.6).color).lineLimit(1)
                    }
                }
            }
        default: EmptyView()
        }
    }

    private func load() async {
        guard let c = Connections.shared.client(server) else { return }
        let base = "/v1/sessions/" + ChatSession.path(session) + "/agents"
        list = (try? await c.get(base).arr("data")) ?? []
        if chosen == nil {
            let match = list.filter { task == nil || $0.str("task") == task }
            chosen = (match.last ?? list.last)?.str("id")
        }
        if let id = chosen, let a = try? await c.get(base + "/" + id) { agent = a }
    }
}
