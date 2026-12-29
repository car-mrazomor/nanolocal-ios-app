import SwiftUI

/// nanocode's sidebar (its iOS app's Views/MainView.swift Sidebar, the page's #side): ☰ and the name, New Chat and
/// Search, the chats by day (the newest 10 until Show all, each with its ⌄ menu), the tools, and at the foot the
/// model and Settings. It scrolls; it slides over the chat from the left.
struct LocalSidebar: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(NotesHost.self) private var notes
    @ObservedObject var chat: ChatSession
    @ObservedObject var store = ChatStore.shared
    @ObservedObject var connections = Connections.shared
    @ObservedObject var lists = ServerLists.shared
    @ObservedObject var inbox = Inbox.shared
    @Binding var open: Bool
    @Binding var window: LocalWindow?
    @Binding var menu: MenuRequest?
    let newChat: () -> Void
    let cookbook: () -> Void
    @AppStorage("nanolocal.side.chats") private var chatsOpen = true
    @AppStorage("nanolocal.chats.days") private var closedDays = "{}"
    @State private var showAll = false
    @State private var share: URL?
    @State private var renaming: SavedChat?
    @State private var newTitle = ""

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            // .side-head: the brand, on the left (the sidebar closes with a swipe or a tap beside it)
            HStack(spacing: 8) {
                Image(uiImage: LocalLook.logo(theme)).resizable().interpolation(.high).scaledToFit().frame(height: 14)
                Text("nanolocal").font(theme.rem(1, .semibold)).foregroundStyle(p.brand.color).lineLimit(1)
                Spacer()
            }
            .padding(.leading, 16).padding(.trailing, 12).padding(.top, 8).frame(height: 44)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    nav("New Chat", "plus") { newChat(); close() }
                    nav("Search", "search") { window = .chats; close() }
                    // Notes with the other things to go to (the Tools heading went with Models, Theme, App icon)
                    nav("Notes", "note") { notes.openPane(); close() }
                        .overlay(alignment: .topTrailing) { if notes.notes.fired { FiredDot().padding(.top, 8).padding(.trailing, 10) } }
                    nav("Email", "mail") { MailHost.shared.openPane(); close() }
                    nav("Files", "folder") { window = .files; close() }
                    nav("Documents", "note") { window = .documents; close() }
                    nav("Canvas", "palette") { window = .canvas; close() }
                    nav("Home", "grid") { window = .home; close() }
                    // a server's changes, files, terminal, ports, plugins and people
                    if !connections.servers.isEmpty { nav("Server", "term") { window = .server; close() } }
                    // the model's questions waiting for you, here and on servers (as the page's Inbox)
                    nav("Inbox", "inbox") { window = .inbox; close() }
                        .overlay(alignment: .trailing) {
                            if !inbox.all.isEmpty {
                                Text("\(inbox.all.count) waiting").font(theme.font(9.5)).foregroundStyle(theme.palette.red.color)
                                    .padding(.trailing, 10)
                            }
                        }
                    // nanocode's Cookbook: the models that fit this iPhone, to download
                    nav("Cookbook", "book") { cookbook(); close() }
                    section("Chats", "chat", open: $chatsOpen)
                    if chatsOpen { sessions }
                    ForEach(connections.servers) { s in serverChats(s) }
                }
                .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 8)
            }
            footer
        }
        .frame(maxHeight: .infinity)
        .background { Rectangle().fill(p.sidebarBg.color).ignoresSafeArea() }
        .overlay(alignment: .trailing) { Rectangle().fill(p.fg.alpha(0.11).color).frame(width: 1).ignoresSafeArea() }
        .sheet(item: Binding(get: { share.map(ShareItem.init) }, set: { share = $0?.url })) { ShareSheet(items: [$0.url]) }
        // the servers' chats and the questions waiting, looked at again each time the sidebar opens
        .task(id: open || docked) { if open || docked { await lists.loadAll(); await inbox.load() } }
        .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { if let c = renaming { store.rename(c.id, to: newTitle) }; renaming = nil }
        }
    }

    @Environment(\.sidebarDocked) private var docked
    /// The drawer closes after a choice; beside the chat (docked) it stays.
    private func close() { if !docked { withAnimation(SideDrawer<EmptyView, EmptyView>.spring()) { open = false } } }

    // .nav.top: padding 8, gap 6; the icon 15px in red (stroke 2), the label .6094rem
    private func nav(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: action) {
            HStack(spacing: 6) {
                Icon(icon, size: 15, color: p.red.color, strokeWidth: 2)
                Text(LocalizedStringKey(label)).font(theme.rem(0.6094)).foregroundStyle(p.fg.color).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 4))
    }

    // .nav.sec: 29 high, 10px, the icon 13px in red; the chevron only while it's closed
    private func section(_ label: String, _ icon: String, open: Binding<Bool>) -> some View {
        let p = theme.palette
        return Button { withAnimation(.easeOut(duration: 0.2)) { open.wrappedValue.toggle() } } label: {
            HStack(spacing: 6) {
                Icon(icon, size: 13, color: p.red.color, strokeWidth: 2)
                Text(LocalizedStringKey(label)).font(theme.font(10)).foregroundStyle(p.fg.color)
                Spacer(minLength: 0)
                if !open.wrappedValue { Icon("chev", size: 13, color: p.red.color, strokeWidth: 2).opacity(0.45) }
            }
            .padding(.horizontal, 8).frame(height: 29).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 4))
        .padding(.vertical, 1)
    }

    private var closed: [String: Bool] {
        (try? JSONSerialization.jsonObject(with: Data(closedDays.utf8)) as? [String: Bool]) ?? [:]
    }

    private func flipDay(_ day: String) {
        var c = closed
        if c[day] != nil { c[day] = nil } else { c[day] = true }
        closedDays = (try? JSONSerialization.data(withJSONObject: c)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // #sessions: by day (a day's header hides it), the newest 10 until Show all
    private var sessions: some View {
        let p = theme.palette
        let all = store.chats.filter { $0.pinned == true } + store.chats.filter { $0.pinned != true }
        let list = showAll ? all : Array(all.prefix(10))
        let groups = Dictionary(grouping: list, by: { $0.pinned == true ? "Pinned" : dayLabel($0.updated) })
        let order = list.map { $0.pinned == true ? "Pinned" : dayLabel($0.updated) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let shut = closed
        return VStack(alignment: .leading, spacing: 0) {
            if all.isEmpty {
                Text("no chats yet").font(theme.rem(0.6875)).foregroundStyle(p.fg.alpha(0.45).color).padding(.horizontal, 8).padding(.vertical, 4)
            }
            ForEach(order, id: \.self) { day in
                let isClosed = shut[day] == true
                Button { withAnimation(.easeOut(duration: 0.15)) { flipDay(day) } } label: {
                    HStack(spacing: 7) {
                        Text(day.uppercased()).font(theme.font(10, .bold)).lineLimit(1).fixedSize()
                            .foregroundStyle(p.fg.alpha(isClosed ? 0.36 : 0.58).color)
                        Rectangle().fill(p.border.alpha(0.72).color).frame(height: 1).opacity(isClosed ? 0.45 : 1)
                    }
                    .padding(.leading, 10).padding(.trailing, 8).padding(.top, 8).padding(.bottom, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !isClosed { ForEach(groups[day] ?? []) { c in sessionRow(c) } }
            }
            if all.count > 10 {
                Button(showAll ? "Show less" : "Show all") { withAnimation { showAll.toggle() } }
                    .font(theme.rem(0.8)).foregroundStyle(p.fg.color).opacity(0.4).buttonStyle(.plain)
                    .frame(maxWidth: .infinity).padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
    }

    // .session: the model's mark, "title · model", the ⌄ for its menu
    private func sessionRow(_ c: SavedChat) -> some View {
        let p = theme.palette
        let active = c.id == (chat.peek?.id ?? chat.chatID)
        let running = c.id == chat.chatID && chat.phase == .generating
        let title = (c.title.isEmpty ? "untitled" : c.title) + (running ? " · answering…" : c.model.isEmpty ? "" : " · " + shortModel(c.model))
        return HStack(spacing: 6) {
            if let logo = Icons.provider(for: c.model) ?? Icons.provider(for: "qwen") {
                Icon(def: logo, size: 12, color: p.fg.color).opacity(running ? 1 : 0.4).frame(width: 12, height: 12)
            } else {
                Circle().strokeBorder(running ? p.red.color : p.fg.alpha(0.22).color, lineWidth: 1.5).frame(width: 10, height: 10)
            }
            Text(title).font(theme.font(9.75)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if c.unread == true && !active { Circle().fill(p.red.color).frame(width: 6, height: 6) }
            GeometryReader { g in
                Icon("down", size: 13, color: p.fg.color).frame(width: 24, height: 18)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let f = g.frame(in: .global)
                        menu = MenuRequest(items: chatMenu(c), point: CGPoint(x: f.minX, y: f.maxY))
                    }
            }
            .frame(width: 24, height: 18).opacity(active ? 1 : 0.5)
        }
        .padding(.vertical, 3).padding(.horizontal, 8).frame(minHeight: 24)
        .background(p.red.alpha(active ? 0.10 : 0).color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { chat.open(c); close() }
    }

    // A server's chats (`/v1/sessions`), under its name: pinned first, a dot on ones with an answer you haven't seen.
    @ViewBuilder private func serverChats(_ s: Server) -> some View {
        let p = theme.palette
        let list = lists.chats[s.id] ?? []
        let shut = closed["server:" + s.id.uuidString] == true
        Button { withAnimation(.easeOut(duration: 0.15)) { flipDay("server:" + s.id.uuidString) } } label: {
            HStack(spacing: 6) {
                Icon("plug", size: 13, color: p.red.color, strokeWidth: 2)
                Text(s.name).font(theme.font(10)).foregroundStyle(p.fg.color).lineLimit(1)
                if connections.down.contains(s.id) {
                    Text("offline").font(theme.font(9)).foregroundStyle(p.fg.alpha(0.45).color)
                }
                Spacer(minLength: 0)
                Button { chat.useServer(s.id); close() } label: { Icon("plus", size: 12, color: p.fg.alpha(0.6).color).frame(width: 24, height: 20) }
                    .buttonStyle(.plain).accessibilityLabel("New chat on \(s.name)")
                if shut { Icon("chev", size: 13, color: p.red.color, strokeWidth: 2).opacity(0.45) }
            }
            .padding(.horizontal, 8).frame(height: 29).contentShape(Rectangle())
        }
        .buttonStyle(HoverTint(radius: 4))
        .padding(.top, 6)
        if !shut {
            if list.isEmpty {
                Text(lists.problems[s.id] ?? "no chats yet").font(theme.rem(0.6875)).foregroundStyle(p.fg.alpha(0.45).color)
                    .lineLimit(2).padding(.horizontal, 8).padding(.vertical, 4)
            }
            ForEach(list.prefix(showAll ? 200 : 10)) { c in serverRow(s, c) }
        }
    }

    private func serverRow(_ s: Server, _ c: ServerLists.Chat) -> some View {
        let p = theme.palette
        let active = chat.remote?.server == s.id && chat.remote?.session == c.id
        let running = c.running || (active && chat.phase == .generating)
        let unread = !active && lists.unread(s.id, c)
        let title = (c.title.isEmpty ? "untitled" : c.title) + (running ? " · answering…" : "")
        return HStack(spacing: 6) {
            if c.pinned { Icon("pin", size: 11, color: p.fg.alpha(0.5).color).frame(width: 12, height: 12) }
            else { Circle().strokeBorder(running ? p.red.color : p.fg.alpha(0.22).color, lineWidth: 1.5).frame(width: 10, height: 10) }
            Text(title).font(theme.font(9.75)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if unread { Circle().fill(p.red.color).frame(width: 6, height: 6) }
            GeometryReader { g in
                Icon("down", size: 13, color: p.fg.color).frame(width: 24, height: 18)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let f = g.frame(in: .global)
                        menu = MenuRequest(items: serverMenu(s, c), point: CGPoint(x: f.minX, y: f.maxY))
                    }
            }
            .frame(width: 24, height: 18).opacity(active ? 1 : 0.5)
        }
        .padding(.vertical, 3).padding(.horizontal, 8).frame(minHeight: 24)
        .background(p.red.alpha(active ? 0.10 : 0).color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { chat.openRemote(server: s.id, session: c.id); close() }
    }

    private func serverMenu(_ s: Server, _ c: ServerLists.Chat) -> [PopItem] {
        var items = [
            PopItem(label: "Open") { chat.openRemote(server: s.id, session: c.id); close() },
            PopItem(label: c.pinned ? "Unpin" : "Pin") { Task { await lists.pin(s.id, c.id, !c.pinned) } },
        ]
        if connections.role(s.id).isOwner {
            items.append(PopItem(label: "Delete", desc: "can't be undone", danger: true) {
                Task {
                    try? await lists.delete(s.id, c.id)
                    if chat.remote?.session == c.id { chat.newChat() }
                }
            })
        }
        return items
    }

    private func shortModel(_ m: String) -> String {
        m.replacingOccurrences(of: "-Instruct", with: "").replacingOccurrences(of: "-GGUF", with: "")
    }

    /// chatMenu: Open, Rename, Export Markdown, Delete.
    private func chatMenu(_ c: SavedChat) -> [PopItem] {
        [
            PopItem(label: "Open") { chat.open(c); close() },
            PopItem(label: "Rename") { newTitle = c.title; renaming = c },
            PopItem(label: c.pinned == true ? "Unpin" : "Pin") { store.setPinned(c.id, c.pinned != true) },
            PopItem(label: "Export Markdown") {
                // a name Files and other apps take: no / \ : or line breaks, never empty
                let name = c.title.replacingOccurrences(of: #"[/\\:*?"<>|\n\r\t]+"#, with: "-", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".-")))
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(
                    (name.isEmpty ? "chat" : String(name.prefix(60))) + ".md")
                try? ChatStore.markdown(c).write(to: url, atomically: true, encoding: .utf8)
                share = url
            },
            PopItem(label: "Delete", desc: "can't be undone", danger: true) { store.delete(c.id); chat.forget(c.id) },
        ]
    }

    // .side-foot: the model in use, and Settings (the gear)
    private var footer: some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            Button { window = .settings; close() } label: {
                HStack(spacing: 6) {
                    if let logo = Icons.provider(for: chat.modelName) ?? Icons.provider(for: "qwen") {
                        Icon(def: logo, size: 12, color: p.fg.color).opacity(0.6)
                    }
                    Text(chat.hasModel ? chat.modelShort : "No model").font(theme.rem(0.6094, .medium)).foregroundStyle(p.fg.color)
                        .opacity(0.8).lineLimit(1)
                }
                .padding(.vertical, 6).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(HoverTint(radius: 6))
            Button { window = .settings; close() } label: {
                Icon("gear", size: 15, color: p.fg.color).opacity(0.35).frame(width: 28, height: 32)
            }
            .buttonStyle(HoverTint(radius: 6))
            .accessibilityLabel("Settings")
        }
        .padding(12).frame(minHeight: 60)
        .overlay(alignment: .top) { Rectangle().fill(p.fg.alpha(0.07).color).frame(height: 1) }
    }
}

/// The red dot on Notes when a reminder went off (pulsing, as the page's).
struct FiredDot: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            Circle().fill(theme.palette.red.color).frame(width: 7, height: 7)
                .opacity(0.55 + 0.45 * (0.5 + 0.5 * cos(2 * .pi * t)))
        }
        .frame(width: 7, height: 7).allowsHitTesting(false)
    }
}

/// dayLabel: Today, Yesterday, the weekday, "30 days ago"…
func dayLabel(_ d: Date) -> String {
    let cal = Calendar.current
    let diff = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
    if diff <= 0 { return "Today" }
    if diff == 1 { return "Yesterday" }
    if diff < 7 { return d.formatted(.dateTime.weekday(.wide)) }
    if diff >= 365 { let y = diff / 365; return "\(y) " + (y == 1 ? "year" : "years") + " ago" }
    if diff >= 180 { return "6 months ago" }
    if diff >= 30 { return "\(diff / 30 * 30) days ago" }
    return cal.isDate(d, equalTo: Date(), toGranularity: .year) ? d.formatted(.dateTime.month(.wide).day()) : d.formatted(.dateTime.month(.wide).day().year())
}

// MARK: - The drawer

/// The chat over the sidebar: it slides right with your finger, dimming as it goes, and the sidebar fades in from
/// under it with a parallax. Where you let go, and how fast,
/// decides open or closed, and the spring starts at your finger's speed.
///
/// The drag lives here, not in the chat screen: moving a finger only moves these two layers, and the chat itself
/// isn't drawn again on every frame.
struct SideDrawer<Side: View, Main: View>: View {
    @Environment(ThemeStore.self) private var theme
    @Binding var open: Bool
    /// Off while something is over the chat (notes, a window, a menu): then a swipe is theirs.
    var enabled = true
    @ViewBuilder let side: () -> Side
    @ViewBuilder let main: () -> Main

    /// The finger's distance since the swipe was taken (UIKit's pan: see DrawerPan), and whether one is going on.
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    /// With room for both (an iPad, a wide phone on its side): the sidebar stands beside the chat, shown or not.
    @AppStorage("nanolocal.sidebarDocked") private var dockShown = true
    static var dockWidth: CGFloat { 900 }

    /// The spring: quick and with no bounce, like the system's sidebars.
    static func spring(velocity: CGFloat = 0) -> Animation {
        .interpolatingSpring(mass: 1, stiffness: 340, damping: 36, initialVelocity: velocity)
    }

    var body: some View {
        GeometryReader { root in
            let insets = root.safeAreaInsets
            let sideW = min(root.size.width * 0.82, 320)
            let x = min(sideW, max(0, (open ? sideW : 0) + drag))
            let k = x / sideW
            let fullW = root.size.width + insets.leading + insets.trailing
            let fullH = root.size.height + insets.top + insets.bottom

            if fullW >= Self.dockWidth {
                docked(insets)
            } else {
            ZStack(alignment: .topLeading) {
                side()
                    .frame(width: sideW)
                    .padding(.top, insets.top).padding(.bottom, insets.bottom).padding(.leading, insets.leading)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .offset(x: -sideW * 0.25 * (1 - k))
                    .opacity(0.4 + 0.6 * k)
                    .allowsHitTesting(open && !dragging)

                // the chat's shadow on the sidebar: a plain shape behind it, cheap to draw on every frame
                Rectangle()
                    .fill(theme.palette.bg.color)
                    .frame(width: fullW, height: fullH)
                    .shadow(color: .black.opacity(0.35 * k), radius: 20, x: -4)
                    .offset(x: x)
                    .opacity(k > 0.001 ? 1 : 0)

                ZStack(alignment: .topLeading) {
                    BackgroundEffect()
                    main()
                        .padding(.top, insets.top).padding(.bottom, insets.bottom)
                        .padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                }
                .frame(width: fullW, height: fullH)
                    .overlay {
                        // open: the chat dims as it goes, and a tap on it closes the sidebar
                        Color.black.opacity(0.4 * k)
                            .contentShape(Rectangle())
                            .allowsHitTesting(open && !dragging)
                            .onTapGesture { withAnimation(Self.spring()) { open = false } }
                    }
                    .offset(x: x)
            }
            .ignoresSafeArea()
            .background {
                DrawerPan(open: open, enabled: enabled,
                          began: { dragging = true },
                          changed: { dx in
                              var t = Transaction(); t.disablesAnimations = true
                              withTransaction(t) { drag = dx }
                          },
                          ended: { dx, speed, cancelled in finish(dx, speed: speed, cancelled: cancelled, sideW: sideW) })
            }
            }
        }
    }

    /// The sidebar as a column beside the chat; the menu button (which opens the drawer) shows or hides it.
    private func docked(_ insets: EdgeInsets) -> some View {
        HStack(spacing: 0) {
            if dockShown {
                side()
                    .frame(width: 300)
                    .padding(.top, insets.top).padding(.bottom, insets.bottom).padding(.leading, insets.leading)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .environment(\.sidebarDocked, true)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                Rectangle().fill(theme.palette.border.color).frame(width: 1)
            }
            ZStack(alignment: .topLeading) {
                BackgroundEffect()
                main()
                    .padding(.top, insets.top).padding(.bottom, insets.bottom)
                    .padding(.leading, dockShown ? 0 : insets.leading).padding(.trailing, insets.trailing)
            }
        }
        .ignoresSafeArea()
        .onChange(of: open) { _, now in
            guard now else { return }
            withAnimation(Self.spring()) { dockShown.toggle() }
            open = false
        }
    }

    private func finish(_ dx: CGFloat, speed: CGFloat, cancelled: Bool, sideW: CGFloat) {
        let from = min(sideW, max(0, (open ? sideW : 0) + dx))
        // a flick decides by its direction; a slow release by where it is; a cancelled swipe goes back
        let target: Bool = cancelled ? open : abs(speed) > 300 ? speed > 0 : from > sideW / 2
        let to: CGFloat = target ? sideW : 0
        let distance = to - from
        let velocity = abs(distance) > 1 && !cancelled ? max(-12, min(12, speed / distance)) : 0
        withAnimation(Self.spring(velocity: velocity)) {
            open = target
            drag = 0
            dragging = false
        }
    }
}

/// The drawer's swipe, as a UIKit pan on the window: from the left edge when closed, anywhere sideways when open.
/// It decides before the chat scrolls (scroll views wait for it), so a sideways swipe never moves the chat up or
/// down, and an up-and-down one is left to the chat at once. Nothing over the chat (a sheet, the gallery) gets it.
struct DrawerPan: UIViewRepresentable {
    var open: Bool
    var enabled: Bool
    var began: () -> Void
    var changed: (CGFloat) -> Void
    var ended: (_ dx: CGFloat, _ speed: CGFloat, _ cancelled: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.coordinator = context.coordinator
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: Host, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ v: Host, coordinator: Coordinator) { coordinator.detach() }

    /// Puts the pan on its window.
    final class Host: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: DrawerPan
        private let pan = UIPanGestureRecognizer()
        private weak var window: UIWindow?
        /// The left edge, where a swipe opens it.
        private let edge: CGFloat = 30

        init(_ parent: DrawerPan) {
            self.parent = parent
            super.init()
            pan.addTarget(self, action: #selector(moved(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
        }

        func attach(to w: UIWindow?) {
            guard w !== window else { return }
            detach()
            window = w
            w?.addGestureRecognizer(pan)
        }
        func detach() { window?.removeGestureRecognizer(pan); window = nil }

        @objc private func moved(_ g: UIPanGestureRecognizer) {
            guard let w = window else { return }
            switch g.state {
            case .began:
                // from here: no jump of the hysteresis' few points
                g.setTranslation(.zero, in: w)
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                parent.began()
            case .changed:
                parent.changed(g.translation(in: w).x)
            case .ended:
                parent.ended(g.translation(in: w).x, g.velocity(in: w).x, false)
            case .cancelled, .failed:
                parent.ended(g.translation(in: w).x, 0, true)
            default: break
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent.enabled, let w = window, w.rootViewController?.presentedViewController == nil else { return false }
            return parent.open || touch.location(in: w).x < edge
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let w = window else { return false }
            let v = pan.velocity(in: w)
            guard abs(v.x) > abs(v.y) else { return false }
            return parent.open || v.x > 0
        }

        // scroll views (the chat, the sidebar's list) wait to see if it's the drawer's swipe
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    }
}

private struct SidebarDockedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The sidebar stands beside the chat (an iPad, a wide phone on its side) rather than over it.
    var sidebarDocked: Bool {
        get { self[SidebarDockedKey.self] }
        set { self[SidebarDockedKey.self] = newValue }
    }
}
