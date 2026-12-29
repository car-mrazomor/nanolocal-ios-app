import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The one chat: the bar (new chat, the model, settings), the welcome or the messages, the engine's status line,
/// an attached document, and the box you type or talk in. Everything is drawn in nanocode's design, in the theme
/// you picked; what it does is the app this one is based on (the model runs on this iPhone, nothing goes out).
struct ChatScreen: View {
    @Environment(ThemeStore.self) private var theme
    @StateObject var chat = ChatSession()
    @StateObject var voice = VoiceChat()
    @ObservedObject var downloads = ModelDownloadCenter.shared
    @ObservedObject var ggufDownloads = GGUFDownloads.shared
    @ObservedObject var connections = Connections.shared
    @ObservedObject var studioNav = StudioNav.shared
    @State private var input = ""
    @State private var window: LocalWindow?
    @State private var menu: MenuRequest?
    @State private var downloadFamily: ModelFamily?
    @State private var showModels = false
    @State private var showCookbook = false
    @State private var devRepo: String?
    @State private var showAcknowledgements = false
    @State private var showCheck = false
    /// The window, sheet or Email open now came from Settings: closing it goes back there.
    @State private var fromSettings = false
    /// How far the chat is scrolled up from its end (nanocode's #scrollBtn and `pinned`).
    @State private var spot = ScrollSpot()
    @State private var showDown = false
    @State private var downTick = 0
    @State private var showFileImporter = false
    @State private var showPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var readingDocument = false
    @State private var notes = NotesHost()
    @State private var sideOpen = false
    /// iOS 26's glass look (Settings → Look).
    @AppStorage(GlassLook.key) private var glassPref = true
    private var glassOn: Bool { GlassLook.available && glassPref }
    @State private var modelMenu = false
    @State private var devActed = false
    @State private var inbox = AgentInbox.shared
    @State private var confirmEndNobody = false
    @AppStorage(ToolLook.key) private var toolLook = "nanocode"
    private var compactTools: Bool { toolLook == "compact" }
    @State private var focused = false
    @State private var mail = MailHost.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            SideDrawer(open: $sideOpen, enabled: !notes.open && notes.noteDraft == nil && window == nil && menu == nil && !modelMenu
                       && !mail.open && mail.compose == nil) {
                LocalSidebar(chat: chat, open: $sideOpen, window: $window, menu: $menu,
                             newChat: { chat.newChat(); input = "" }, cookbook: { showCookbook = true })
            } main: {
                chatColumn
            }
            .onChange(of: sideOpen) { _, open in if open { focused = false } }
            // a window over the chat takes the keyboard: typing shouldn't go on into the message box under it
            .onChange(of: mail.open) { _, open in if open { focused = false } else { mail.fromSettings = false; backToSettings() } }
            .onChange(of: mail.compose != nil) { _, open in if open { focused = false } }
            .onChange(of: notes.open) { _, open in if open { focused = false } }
            .onChange(of: notes.noteDraft != nil) { _, open in if open { focused = false } }
            if notes.open {
                NotesPane().environment(\.uiFont, true).tracking(-0.2).transition(.opacity).zIndex(4)
            }
            if let d = notes.noteDraft {
                NoteWindow(draft: d).environment(\.uiFont, true).tracking(-0.2).id(ObjectIdentifier(d)).transition(.opacity).zIndex(4.5)
            }
            if mail.open {
                MailPane().environment(\.uiFont, true).tracking(-0.2).transition(.opacity).zIndex(4.6)
            }
            if let c = mail.compose {
                MailComposeWindow(c).environment(\.uiFont, true).tracking(-0.2).id(c.id).transition(.opacity).zIndex(4.7)
            }
            // toasts (nanocode's), over everything at the top
            VStack(spacing: 8) {
                ForEach(notes.toasts) { ToastView(toast: $0).transition(.move(edge: .top).combined(with: .opacity)) }
            }
            .frame(maxWidth: .infinity).padding(.top, 6).zIndex(10).allowsHitTesting(false)
            if modelMenu {
                ModelMenu(chat: chat, close: { withAnimation(.easeOut(duration: 0.12)) { modelMenu = false } },
                          models: { showModels = true }, search: { devRepo = "" }, cookbook: { showCookbook = true },
                          servers: { withAnimation(.easeOut(duration: 0.2)) { window = .servers } })
                    .transition(.opacity).zIndex(4.8)
            }
            if let w = window {
                LocalWindowHost(window: w, close: { fromSettings = false; withAnimation(.easeOut(duration: 0.2)) { window = nil } },
                                back: fromSettings && w != .settings ? { fromSettings = false; withAnimation(.easeOut(duration: 0.2)) { window = .settings } } : nil) {
                    switch w {
                    case .theme: ThemeWindow()
                    case .themeShuffle: ThemeShuffleWindow()
                    case .chats: ChatsList(chat: chat, close: { withAnimation(.easeOut(duration: 0.2)) { window = nil } })
                    case .appIcon: ScrollView { LocalIconPicker().padding(2) }.frame(maxHeight: 520)
                    case .files: FilesList()
                    case .tools: ToolsWindow(web: chat.webTools, context: chat.contextLimit)
                    case .memory: MemoryWindow()
                    case .skills: SkillsWindow()
                    case .scheduled: ScheduledWindow()
                    case .servers: ServersWindow(chat: chat, close: { withAnimation(.easeOut(duration: 0.2)) { window = nil } })
                    case .documents: DocumentsWindow(side: StudioSide.of(chat))
                    case .canvas: CanvasWindow(side: StudioSide.of(chat))
                    case .home: HomeWindow(side: StudioSide.of(chat))
                    case .server: ServerWindow(chat: chat)
                    case .backups: BackupsWindow()
                    case .command: CommandMenu(chat: chat, open: { w in withAnimation(.easeOut(duration: 0.2)) { window = w } },
                                               notes: { window = nil; notes.openPane() },
                                               close: { if window == .command { withAnimation(.easeOut(duration: 0.2)) { window = nil } } })
                    case .inbox: InboxWindow(chat: chat, close: { withAnimation(.easeOut(duration: 0.2)) { window = nil } })
                    case .settings:
                        LocalSettings(chat: chat, voice: voice, open: { next in
                            withAnimation(.easeOut(duration: 0.2)) { window = nil }
                            fromSettings = true
                            switch next {
                            case .theme: withAnimation(.easeOut(duration: 0.2)) { window = .theme }
                            case .themeShuffle: withAnimation(.easeOut(duration: 0.2)) { window = .themeShuffle }
                            case .appIcon: withAnimation(.easeOut(duration: 0.2)) { window = .appIcon }
                            case .models: showModels = true
                            case .acknowledgements: showAcknowledgements = true
                            case .check: showCheck = true; chat.greedyCheck()
                            case .lastCheck: showCheck = true
                            case .email: mail.fromSettings = true; mail.openPane()
                            case .emailSetup: mail.fromSettings = true; mail.openPane(); mail.showSetup = true
                            case .tools, .memory, .skills, .scheduled, .servers, .backups:
                                let to: LocalWindow = next == .tools ? .tools : next == .memory ? .memory : next == .skills ? .skills
                                    : next == .servers ? .servers : next == .backups ? .backups : .scheduled
                                withAnimation(.easeOut(duration: 0.2)) { window = to }
                            }
                        })
                    }
                }
                .transition(.opacity)
                .zIndex(5)
            }
        }
        // swipe from the left edge: the sidebar
        .environment(notes)
        .onAppear {
            // the Email window: its toasts are the chat's; "AI reply" and "Ask about it" go to the chat
            mail.toast = { text, kind in notes.toast(text, kind) }
            mail.ask = { text, now in
                fromSettings = false; mail.fromSettings = false          // to the chat, not back to Settings
                if now && chat.phase == .ready {
                    chat.send(text)
                    mail.close()
                    notes.toast("Asked the model: its email shows here", .success)
                } else {
                    input = text
                    mail.close()
                    focused = true
                }
            }
            mail.startChecking()
            // a note sent to the chat goes with the next message, as a document
            notes.attach = { name, text in
                chat.attachments.append(ChatAttachment(kind: .file, name: name, doc: AttachedDocument(name: name, isPDF: false, pages: [text])))
            }
            notes.notes.checkReminders()
            notes.notes.scheduleReminders()
        }
        // reminders, while the app is open: every 30 s, as nanocode's page checks them
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                notes.notes.checkReminders()
            }
        }
        .menuHost($menu)
        .sheet(isPresented: $showCheck, onDismiss: backToSettings) { CheckSheet(chat: chat).environment(theme) }
        .sheet(item: $downloadFamily) { family in ModelDownloadSheet(family: family, chat: chat, downloads: downloads) }
        .sheet(isPresented: $showModels, onDismiss: backToSettings) { ModelsSheet(chat: chat, downloads: downloads) }
        .sheet(isPresented: $showCookbook) { CookbookSheet(chat: chat) }
        .sheet(isPresented: $showAcknowledgements, onDismiss: backToSettings) { AcknowledgementsView(downloads: downloads) }
        // Hugging Face: the search (from the model menu), or one repo
        .sheet(item: Binding(get: { devRepo.map { DevRepo(id: $0) } }, set: { devRepo = $0?.id })) { r in
            NavigationStack {
                if r.id.isEmpty { HFSearchView(chat: chat, done: { devRepo = nil }) } else { HFRepoView(repo: r.id, chat: chat, done: { devRepo = nil }) }
            }
        }
        // Attach (nanocode's): Photos, Files (several at once), or a picture on the clipboard
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            attachFiles(result)
        }
        .photosPicker(isPresented: $showPhotos, selection: $photos, maxSelectionCount: 10,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            readingDocument = true
            Task {
                for it in items {
                    let a: ChatAttachment?
                    if it.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                        guard let movie = try? await it.loadTransferable(type: PickedMovie.self) else {
                            notes.toast("Couldn't load that video", .error); continue
                        }
                        a = await Task.detached(priority: .userInitiated) {
                            defer { try? FileManager.default.removeItem(at: movie.url.deletingLastPathComponent()) }
                            return ChatAttachment.video(movie.url, name: nil)
                        }.value
                    } else {
                        guard let d = try? await it.loadTransferable(type: Data.self) else {
                            notes.toast("Couldn't load that picture", .error); continue
                        }
                        a = await Task.detached(priority: .userInitiated) { ChatAttachment.picture(d, name: nil) }.value
                    }
                    if let a { withAnimation(.easeOut(duration: 0.2)) { chat.attachments.append(a) } }
                }
                readingDocument = false
            }
        }
        .onChange(of: downloads.changes) { _, _ in modelsChanged() }
        // a link to add or join a server: the Servers window, filled in
        .modifier(KeyShortcuts(window: $window, chat: chat))
        // a card in the chat opens its document, board or app; a page's nanocode.ask fills the box
        .onChange(of: studioNav.target) { _, t in
            guard let t else { return }
            let to: LocalWindow
            switch t { case .doc: to = .documents; case .board: to = .canvas; case .app, .home: to = .home }
            if window != to { withAnimation(.easeOut(duration: 0.2)) { window = to } }
        }
        .onChange(of: studioNav.ask) { _, t in
            guard let t, !t.isEmpty else { return }
            studioNav.ask = nil
            input = t
            focused = true
        }
        .onChange(of: connections.draft) { _, d in if d != nil { withAnimation(.easeOut(duration: 0.2)) { window = .servers } } }
        .onChange(of: ggufDownloads.changes) { _, _ in
            chat.refreshModels()
            CookbookStore.shared.useArrived(chat)          // Download & use: into the chat once it's in
        }
        // one that arrived mid-answer or mid-load: once the chat is free (ready, or a model that failed to load)
        .onChange(of: chat.phase != .generating && chat.phase != .loading) { _, free in
            if free { CookbookStore.shared.useArrived(chat) }
        }
        .onAppear {
            voice.attach(chat)
            chat.load()
            // a Download & use that finished while the app was closed
            CookbookStore.shared.useArrived(chat)
            #if DEBUG
            // the local fake mail server of the mail test (its self-made certificate trusted, its account given)
            if let port = ProcessInfo.processInfo.environment["NANOCODE_DEV_MAILTEST"].flatMap(Int.init) {
                MailSocket.trustAnyForTests = true
                if ProcessInfo.processInfo.environment["NANOCODE_DEV_MAILFORM"] == nil {
                    Mail.testAccount = (Mail.Config(address: "me@test.dev", imapHost: "127.0.0.1", imapPort: port, smtpHost: "127.0.0.1",
                                                    smtpPort: port - 19930 + 19587, user: "me@test.dev"), "app-pass-ü")
                    mail.setUp = true
                }
            }
            let v = ProcessInfo.processInfo.environment["NANOCODE_DEV_OPEN"] ?? ""
            switch v {
            case "settings": window = .settings
            case "theme": window = .theme
            case "themeshuffle": window = .themeShuffle
            case "models": showModels = true
            case "cookbook": showCookbook = true
            case "servers": window = .servers
            case "inbox": window = .inbox
            case "documents": window = .documents
            case "canvas": window = .canvas
            case "home": window = .home
            case "studio": StudioNav.devSample()
            case "serverpanes": window = .server
            case "backups": window = .backups
            case "backuptest": Backups.devTest()
            case "chatstool": ChatsTool.devTest(chat)
            case "server":
                // a chat on the first server (NANOCODE_DEV_SEND then goes there, as for the phone's model)
                if let s = Connections.shared.servers.first {
                    // NANOCODE_DEV_SESSION: one of its chats, opened
                    if let id = ProcessInfo.processInfo.environment["NANOCODE_DEV_SESSION"] { chat.openRemote(server: s.id, session: id) }
                    else { chat.useServer(s.id) }
                }
            case "chats": window = .chats
            case "side": DispatchQueue.main.asyncAfter(deadline: .now() + 2) { setSide(true) }
            case "attach":
                chat.attachments.append(.paste((1...40).map { "line \($0) of a long paste" }.joined(separator: "\n")))
                chat.attachments.append(ChatAttachment(kind: .file, name: "notes.md", doc: AttachedDocument(name: "notes.md", isPDF: false, pages: ["# Notes\nSome text"])))
                let img = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300)).image { ctx in
                    UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
                    ("Hello from a picture\nTotal: 42 EUR" as NSString).draw(at: CGPoint(x: 40, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.black])
                }
                if let d = img.pngData(), let a = ChatAttachment.picture(d, name: "receipt.png") { chat.attachments.append(a) }
                if let v = ProcessInfo.processInfo.environment["NANOCODE_DEV_VIDEO"],
                   let a = ChatAttachment.video(URL(fileURLWithPath: v), name: "clip.mp4") { chat.attachments.append(a) }
            case "modelmenu": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openModels(at: CGRect(x: 100, y: 60, width: 200, height: 30)) }
            case "appicon": window = .appIcon
            case let v where v.hasPrefix("repo:"): devRepo = String(v.dropFirst(5))
            case "hf": devRepo = ""
            case "lastchat": if let c = ChatStore.shared.chats.first { chat.open(c) }
            case let v where v.hasPrefix("chat:"):
                if let c = ChatStore.shared.chats.first(where: { $0.title.hasPrefix(v.dropFirst(5)) }) { chat.open(c) }
            case "mail": mail.openPane()
            case "files": window = .files
            case "tools": window = .tools
            case "nobody": chat.startNobody()
            case "opentask": AgentInbox.shared.post(.task("Where is China?", id: "dev"))
            case "openask": AgentInbox.shared.post(.ask("Show Texas"))
            case "preamble":
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? AgentTools.preamble(web: chat.webTools, compact: AgentContext.compact(chat.contextLimit)).write(to: docs.appendingPathComponent("preamble.txt"), atomically: true, encoding: .utf8)
            case "memory": window = .memory
            case "skills": window = .skills
            case "scheduled": window = .scheduled
            case "mailnew": mail.write()
            case "notes", "note":
                let store = notes.notes
                if store.list.isEmpty {
                    var a = Note(); a.title = "Shopping"; a.content = "- [ ] milk\n- [x] bread\n- [ ] coffee"; a.color = "yellow"; a.pinned = true
                    var b = Note(); b.title = "Call the dentist"; b.content = "Ask about Thursday."; b.dueDate = isoLocal(Date().addingTimeInterval(3 * 3600))
                    var c = Note(); c.title = "App ideas"; c.content = "**Local** notes, like nanocode's.\n\nThe reply glows when it lands."; c.color = "blue"
                    for n in [c, b, a] { store.replace(n) }
                }
                notes.openPane()
                if v == "note", let first = store.list.first { notes.openNote(first) }
            default: break
            }
            #endif
        }
        .onChange(of: voice.transcript) { _, heard in input = heard }
        // the app leaving the screen pauses an answer (no GPU in the background); back, it goes on
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            chat.appLeaving()
            // a note being typed is saved now, not in a moment (the app may not come back)
            if let d = notes.noteDraft { Task { await d.save() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            chat.appBack()
            takeInbox()
        }
        // Siri, Shortcuts, a scheduled task, an "answer ready" notification
        .onChange(of: inbox.pending) { _, _ in takeInbox() }
        .onChange(of: chat.phase) { _, phase in if phase == .ready || phase.isFailure { takeInbox() } }
        #if DEBUG
        .onChange(of: chat.phase) { _, phase in
            // NANOCODE_DEV_SEND="question": ask it once the model is ready (screenshots)
            if phase == .ready, let all = ProcessInfo.processInfo.environment["NANOCODE_DEV_SENDS"] {
                // NANOCODE_DEV_SENDS="a|||b|||c": one after another, each once the last answer is done (a long chat)
                let qs = all.components(separatedBy: "|||")
                let sent = chat.messages.filter { $0.role == .user }.count
                if sent < qs.count { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { chat.send(qs[sent]) } }
            }
            else if phase == .ready, chat.messages.isEmpty, let q = ProcessInfo.processInfo.environment["NANOCODE_DEV_SEND"] { chat.send(q) }
            // NANOCODE_DEV_ACTION=regen|shorten|edit|delete|fork: once, on the first reply (the message buttons)
            else if phase == .ready, !devActed, let a = ProcessInfo.processInfo.environment["NANOCODE_DEV_ACTION"],
                    let reply = chat.messages.last(where: { $0.role == .assistant }), let q = chat.messages.first(where: { $0.role == .user }) {
                devActed = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    switch a {
                    case "regen": chat.regenerate(reply.id)
                    case "shorten": chat.askAbout(ReplyAction.shortenPrompt)
                    case "edit": chat.resend(q.id, text: "an edited question")
                    case "delete": chat.deleteMessage(reply.id)
                    case "fork": chat.fork(reply.id)
                    default: break
                    }
                }
            }
        }
        #endif
    }

    /// Something opened from Settings was closed: Settings again.
    private func backToSettings() {
        guard fromSettings else { return }
        fromSettings = false
        withAnimation(.easeOut(duration: 0.2)) { window = .settings }
    }

    /// What came from outside the chat: a question or a scheduled task goes into a new chat once the model is
    /// ready; a chat is opened.
    private func takeInbox() {
        guard let item = inbox.pending.first else { return }
        fromSettings = false
        EventLog.add("inbox: \(item), phase \(chat.phase)")
        switch item {
        case .openChat(let id):
            guard chat.phase != .generating else { return }
            inbox.pending.removeFirst()
            if let c = ChatStore.shared.chats.first(where: { $0.id == id }), c.id != chat.chatID { chat.open(c) }
            window = nil
        case .ask(let q), .task(let q, _):
            // no model to answer (none on the phone, or it didn't load): the question waits in the composer
            if chat.phase.isFailure {
                inbox.pending.removeFirst()
                if case .task(_, let id) = item { Timers.ran(id) }
                window = nil
                input = q
                return
            }
            guard chat.phase == .ready else { return }
            inbox.pending.removeFirst()
            if case .task(_, let id) = item { Timers.ran(id) }
            window = nil
            if !chat.messages.isEmpty || chat.nobody { chat.newChat() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { chat.send(q) }
        }
    }

    /// The chat: the top bar, the messages (or the welcome), the status line and the composer.
    @ViewBuilder private var chatColumn: some View {
        if #available(iOS 26, *), glassOn {
            // iOS 26's look: the chat scrolls on under the glass top bar and message box
            chatArea
                .safeAreaBar(edge: .top, spacing: 0) { topBar.padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 4) }
                .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
        } else {
            VStack(spacing: 0) {
                topBar
                chatArea
                bottomBar
            }
        }
    }

    private var chatArea: some View {
            GeometryReader { geo in
                // .msg.user/.msg.ai: max-width min(92%, --b-max) of #chat (main's 16 on each side, 12 more on the right)
                let maxW = (geo.size.width - 44) * min(0.92, theme.bubbles.max / 100)
                if shown.isEmpty {
                    ScrollView { Welcome(chat: chat, downloads: downloads, download: { downloadFamily = $0 }, models: { showModels = true }, send: { chat.send($0) })
                        .frame(minHeight: geo.size.height) }
                        .scrollDismissesKeyboard(.interactively)
                } else {
                    messages(maxW, height: geo.size.height)
                        .environment(\.openAttachment) { url in MediaGallery.show(galleryItems, at: url) }
                }
            }
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 0) {
            if let peek = chat.peek {
                PeekBar(chat: chat, saved: peek).padding(.horizontal, 16)
                    .overlay(alignment: .topTrailing) { downButton.padding(.trailing, 16) }
            } else {
                ChatQuestions(chat: chat).padding(.horizontal, 16)
                StatusLine(chat: chat)
                LocalComposer(chat: chat, voice: voice, input: $input, focused: $focused, readingDocument: readingDocument,
                              photos: { showPhotos = true }, files: { showFileImporter = true },
                              pasteImage: pasteImage, send: send, toast: { notes.toast($0) })
                    .overlay(alignment: .topTrailing) { downButton }
                    .padding(.horizontal, 16)       // main's padding: the box as wide as the page's
            }
        }
    }

    /// #scrollBtn: scrolled up more than 160 from the end, a button 16 above the message box (8 in from its right)
    /// takes you back; while an answer is written a red arc turns round it.
    private var downButton: some View {
        let p = theme.palette
        let on = showDown && !shown.isEmpty && window == nil
        return Button { downTick += 1 } label: {
            Icon("down", size: 12, color: p.fg.color, strokeWidth: 2.5)
                .frame(width: 36, height: 36)
                .glassButtonFace(p.panel, border: p.border, radius: 10, strength: 0.5)
                .overlay { if chat.phase == .generating { DownSpinner(color: p.red.color) } }
                .shadow(color: .black.opacity(0.3), radius: 7, y: 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scroll to bottom")
        .padding(.trailing, 8)
        .offset(y: -(36 + 16) + (on ? 0 : 20))
        .opacity(on ? 1 : 0)
        .allowsHitTesting(on)
        .animation(.easeOut(duration: 0.2), value: on)
    }

    private func setSide(_ open: Bool) {
        withAnimation(SideDrawer<EmptyView, EmptyView>.spring()) { sideOpen = open }
    }

    // #top: new chat, the model (·the engine, offline), settings. As nanocode's: icons in --hamburger, text centered.
    private var topBar: some View {
        let p = theme.palette
        let busy = chat.phase == .generating || chat.phase == .loading
        return ZStack {
            HStack(spacing: 0) {
                // ☰: the sidebar (the chats, Notes, Settings…), as nanocode's
                Button { setSide(true) } label: {
                    Icon("menu", size: 18, color: p.hamburger.color).frame(width: 40, height: 36)
                        .glassBarItem()
                        .overlay(alignment: .topTrailing) { if notes.notes.fired { FiredDot().offset(x: -6, y: 7) } }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Menu")
                // #tempInd: a Nobody chat is on; tapped, it ends (asked first when it has messages)
                if chat.nobody {
                    Button {
                        if chat.messages.contains(where: { $0.role == .user }) { confirmEndNobody = true }
                        else { chat.endNobody() }
                    } label: {
                        Icon("eye-x", size: 16, color: p.red.color)
                            .frame(width: 26, height: 26)
                            .background(p.red.alpha(0.12).color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .opacity(0.85)
                            .frame(width: 34, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("End the Nobody chat")
                    .transition(.opacity)
                }
                Spacer()
                Button { chat.newChat(); input = "" } label: { Icon("plus", size: 18, color: p.hamburger.color).frame(width: 40, height: 36).glassBarItem() }
                    .buttonStyle(.plain)
                    .opacity(chat.messages.isEmpty ? 0 : 1)
                    .disabled(chat.phase != .ready || chat.messages.isEmpty)
            }
            GeometryReader { g in
                Button { openModels(at: g.frame(in: .global)) } label: {
                    HStack(spacing: 4) {
                        Text(chat.modelName).lineLimit(1).opacity(chat.hasModel ? 1 : 0.6)
                        Icon("down", size: 12, color: p.fg.alpha(0.7).color, strokeWidth: 2.5).frame(width: 18, height: 22)
                    }
                    .font(theme.rem(0.75)).foregroundStyle(p.fg.alpha(0.7).color)
                    .glassBarItem(capsule: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
            .padding(.horizontal, 48)
            .padding(.leading, chat.nobody ? 30 : 0)
        }
        .frame(height: 40)
        .animation(.easeOut(duration: 0.15), value: chat.nobody)
        .confirmationDialog("End the Nobody chat? It's gone for good.", isPresented: $confirmEndNobody, titleVisibility: .visible) {
            Button("End it", role: .destructive) { voice.stopSpeaking(); chat.endNobody(); input = "" }
        }
    }

    private func openModels(at r: CGRect) {
        _ = r
        withAnimation(.easeOut(duration: 0.12)) { modelMenu = true }
    }

    /// The chat's rows: each message, and the tool calls between two messages together (nanocode's .thread).
    enum Row: Identifiable {
        case message(ChatMessage)
        case tools([ChatMessage])
        var id: UUID { switch self { case .message(let m): m.id; case .tools(let t): t[0].id } }
    }

    private var rows: [Row] {
        var out: [Row] = []
        for m in shown {
            if m.role == .tool {
                if case .tools(let t) = out.last { out[out.count - 1] = .tools(t + [m]) } else { out.append(.tools([m])) }
            } else {
                // a reply with no answer in it (a tool call, only thinking, or empty) draws nothing: it doesn't
                // split the thread. The thinking is never shown; while it goes on, "Thinking…" is.
                if m.role == .assistant, ChatSession.visibleText(m.text).isEmpty,
                   !(chat.peek == nil && chat.phase == .generating && m.id == chat.messages.last?.id) { continue }
                out.append(.message(m))
            }
        }
        return out
    }

    private var messageActions: MessageActions {
        MessageActions(
            resend: { id, text in chat.resend(id, text: text) },
            regenerate: { chat.regenerate($0) },
            delete: { chat.deleteMessage($0) },
            editReply: { chat.editReply($0, text: $1) },
            ask: { chat.askAbout($0) },
            fork: { chat.fork($0) },
            canFork: !chat.nobody,
            menu: { menu = $0 },
            enabled: chat.phase == .ready && chat.peek == nil)
    }

    /// The messages on screen: the chat, or a saved one opened to read while the chat's reply is written.
    private var shown: [ChatMessage] { chat.peek == nil ? chat.messages : chat.peekMessages }

    private func messages(_ maxW: CGFloat, height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView { messageList(maxW) }
                .coordinateSpace(name: "chatScroll")
                // where the end is: nanocode's scroll listener (pinned = within 80, the button past 160)
                .onPreferenceChange(ChatEndY.self) { y in
                    let from = max(0, y - height)
                    spot.moved(from)
                    if (from > 160) != showDown { showDown = from > 160 }
                }
                .scrollDismissesKeyboard(.interactively)
                // your own scrolling (what takes the chat off the end)
                .simultaneousGesture(DragGesture(minimumDistance: 6)
                    .onChanged { _ in spot.touched = Date() }
                    .onEnded { _ in spot.touched = Date() })
                // nanocode's #chat mask: messages fade out over the last 14px above the composer, as they scroll under it
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                    }
                }
                .modifier(StickToEnd(proxy: proxy, chat: chat, spot: spot, tick: downTick))
        }
    }

    private func messageList(_ maxW: CGFloat) -> some View {
        VStack(spacing: 0) {
            let actions = messageActions
            ForEach(rows) { row in
                switch row {
                case .tools(let steps):
                    if toolLook == "answers" {
                        EmptyView()
                    } else if compactTools {
                        ForEach(steps) { msg in
                            ToolStepRow(icon: msg.icon, text: msg.text, summary: msg.summary, detail: msg.detail, running: msg.running)
                        }
                    } else {
                        ToolThread(steps: steps, maxWidth: maxW)
                    }
                    MapStepExtras(steps: steps, maxWidth: maxW)
                    FileStepExtras(steps: steps, maxWidth: maxW)
                    ActionStepExtras(steps: steps, maxWidth: maxW)
                    MailStepExtras(steps: steps, maxWidth: maxW)
                    StudioStepExtras(chat: chat, steps: steps, maxWidth: maxW)
                case .message(let msg):
                    MessageRow(id: msg.id, role: msg.role, text: msg.text, sources: msg.sources,
                               images: msg.images, files: msg.files, time: msg.time,
                               streaming: chat.peek == nil && chat.phase == .generating && msg.id == chat.messages.last?.id,
                               model: chat.modelShort, typing: chat.typingLabel, maxWidth: maxW, actions: actions)
                        .equatable()
                }
            }
            Color.clear.frame(height: 16).id("end")
                .background { GeometryReader { g in Color.clear.preference(key: ChatEndY.self, value: g.frame(in: .named("chatScroll")).maxY) } }
        }
        // as nanocode's page on a phone: main's 16 on each side, then #chat's 12 on the right (the messages' own 8
        // margin is in their rows)
        .padding(.top, 6).padding(.leading, 16).padding(.trailing, 16 + 12)
    }

    /// A picture on the clipboard (the photo button's long press).
    private func pasteImage() {
        guard let d = UIPasteboard.general.image?.pngData() else { notes.toast("No picture to paste"); return }
        readingDocument = true
        Task {
            if let a = await Task.detached(operation: { ChatAttachment.picture(d, name: "pasted image") }).value {
                withAnimation(.easeOut(duration: 0.2)) { chat.attachments.append(a) }
            }
            readingDocument = false
        }
    }

    /// Everything sent in this chat that opens (pictures, videos, files), in order: the gallery.
    private var galleryItems: [MediaGallery.Item] {
        MediaGallery.items(shown.flatMap { m -> [(url: URL, label: String?)] in
            m.files.compactMap { f in let e = ChatAttachment.parse(f); return e.url.map { ($0, e.label) } }
                + m.images.map { (ChatAttachment.url($0), nil) }
        })
    }

    private func attachFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result { notes.toast(error.localizedDescription, .error) }
            return
        }
        readingDocument = true
        Task {
            for url in urls {
                let loaded = await Task.detached(priority: .userInitiated) { Result { try ChatAttachment.file(url) } }.value
                switch loaded {
                case .success(let a): withAnimation(.easeOut(duration: 0.2)) { chat.attachments.append(a) }
                case .failure(let error): notes.toast(error.localizedDescription, .error)
                }
            }
            readingDocument = false
        }
    }

    func send() {
        // while a reply is written: into it, at its next step (as the page's Enter)
        if chat.phase == .generating, chat.peek == nil {
            chat.sendWhileBusy(input, after: false)
            input = ""
            return
        }
        guard chat.phase == .ready else { return }
        // Sending while the mic is still listening is a spoken question: the voice layer sends it, so the microphone
        // is released and the answer is read aloud like any other voice turn.
        if voice.mode == .listening { voice.micTapped(); return }
        chat.send(input)
        input = ""
    }
}

// MARK: - Welcome

/// #hero, for a model on this phone: the theme's logo and the name, what runs, and then: loading, what went wrong
/// (with Retry and Download), or a few things to ask.
struct Welcome: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    let download: (ModelFamily) -> Void
    let models: () -> Void
    let send: (String) -> Void
    @State private var shown = false

    private let starters = [
        "Explain why the sky is blue in 3 simple sentences.",
        "Write a clean Swift function to check palindromes.",
        "Plan a 2-day weekend itinerary in Helsinki.",
    ]

    var body: some View {
        let p = theme.palette, brand = p.brand
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if chat.nobody {
                    Icon("eye-x", size: 28, color: brand.color).frame(width: 30, height: 30).padding(.trailing, 8)
                    Text("Nobody chat").font(theme.rem(1.8, .bold)).tracking(1.8 * 16 * 0.03)
                        .foregroundStyle(LinearGradient(colors: [brand.color, brand.mix(p.fg, 0.6).color], startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    Image(uiImage: LocalLook.logo(theme)).resizable().interpolation(.high).scaledToFit().frame(height: 30).padding(.trailing, 8)
                    Text("nanolocal").font(theme.rem(1.8, .bold)).tracking(1.8 * 16 * 0.03)
                        .foregroundStyle(LinearGradient(colors: [brand.color, brand.mix(p.fg, 0.6).color], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .id(chat.nobody)
            .transition(.scale(scale: 0.92, anchor: .leading).combined(with: .opacity))
            .scaleEffect(shown ? 1 : 0.92, anchor: .leading)
            .padding(.bottom, 12)
            if chat.nobody {
                Text("Nobody will remember this.")
                    .font(theme.rem(0.85)).foregroundStyle(p.fg.alpha(0.6).color).opacity(0.6)
                    .multilineTextAlignment(.center).frame(maxWidth: 300)
                VStack(spacing: 2) {
                    Text("No memory or skill activation.")
                    Text("Nobody chat — won’t be saved.")
                }
                .font(theme.rem(0.75)).foregroundStyle(p.fg.color).opacity(0.5).multilineTextAlignment(.center)
                .frame(maxWidth: 440).padding(.top, 14)
            } else {
                Text(chat.hasModel ? chat.modelName + " on this iPhone" : "No model on this iPhone yet")
                    .font(theme.rem(0.85)).foregroundStyle(p.fg.alpha(0.6).color).opacity(0.6)
                    .multilineTextAlignment(.center).frame(maxWidth: 300)
                (privacyLine(p) + Text(!chat.hasModel ? "" : " · " + chat.modelSubtitle
                    + (chat.gguf == nil ? " · cache " + EngineMemory.formatMB(chat.cacheMB) : " · \(chat.contextLimit / 1024)K context")))
                    .font(theme.rem(0.75)).foregroundStyle(p.fg.alpha(0.5).color).opacity(0.6).multilineTextAlignment(.center)
                    .lineSpacing(3).frame(maxWidth: 440).padding(.top, 14)
            }
            state(p).padding(.top, 24)
            if chat.hasModel { nobodyButton(p).padding(.top, 16) }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: chat.nobody)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -30)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.spring(response: 0.55, dampingFraction: 0.7)) { shown = true } }
    }

    /// .temp-btn: the pill that starts a Nobody chat (no memory or skills, nothing saved), and ends it again.
    private func nobodyButton(_ p: Palette) -> some View {
        Button { if chat.nobody { chat.endNobody() } else { chat.startNobody() } } label: {
            HStack(spacing: 6) {
                Icon(chat.nobody ? "eye-x" : "eye-open", size: 14, color: chat.nobody ? p.red.color : p.fg.color)
                Text("Nobody chat").font(theme.font(11, .medium)).tracking(0.3)
            }
            .foregroundStyle(chat.nobody ? p.red.color : p.fg.color)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(chat.nobody ? p.red.alpha(0.1).color : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(p.border.color))
            .opacity(chat.nobody ? 1 : 0.25)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(chat.phase == .generating)
        .accessibilityLabel(chat.nobody ? "Back to a normal chat" : "Nobody chat: no memory or skills, nothing saved")
    }

    private func privacyLine(_ p: Palette) -> Text {
        chat.webTools
            ? Text("Web tools on: ") + Text("it searches when it needs to").foregroundColor(p.mdInlineCode.color)
            : Text("Offline: ") + Text("nothing leaves the phone").foregroundColor(p.mdInlineCode.color)
    }

    @ViewBuilder private func state(_ p: Palette) -> some View {
        if !chat.hasModel && chat.phase != .loading {
            VStack(spacing: 12) {
                Text("Download a model to start. Qwen3.5-4B (Q4_K_M, 2.7 GB) is a good first one; any GGUF model from Hugging Face works.")
                    .font(theme.font(12.5)).foregroundStyle(p.fg.alpha(0.8).color).multilineTextAlignment(.center).lineSpacing(3)
                Button("Get a model") { models() }.buttonStyle(PrimaryButtonStyle()).fixedSize()
            }
            .padding(14)
            .box(p.panel.color, border: p.border.color, radius: 10)
            .frame(maxWidth: 440)
        } else {
            modelState(p)
        }
    }

    @ViewBuilder private func modelState(_ p: Palette) -> some View {
        switch chat.phase {
        case .idle, .loading:
            HStack(spacing: 10) {
                Whirl(size: 14)
                Text("Loading \(chat.modelShort)…").font(theme.font(13)).foregroundStyle(p.fg.alpha(0.75).color)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .box(p.panel.color, border: p.border.color, radius: 10)
        case .failed(let why):
            VStack(spacing: 12) {
                Text(why).font(theme.font(12.5)).foregroundStyle(p.fg.alpha(0.85).color).multilineTextAlignment(.center).lineSpacing(3)
                HStack(spacing: 8) {
                    Button("Retry") { chat.load() }.buttonStyle(PageButtonStyle(radius: 8, height: 32, fontSize: 13))
                    Button("Models…") { models() }.buttonStyle(PageButtonStyle(radius: 8, height: 32, fontSize: 13))
                    if chat.gguf == nil && !chat.availableModels.contains(chat.selectedModel) && downloads.manifest(chat.selectedModel) != nil {
                        Button(downloads.snapshot(chat.selectedModel).phase == .idle
                               ? "Download \(chat.selectedModel.shortName)"
                               : "\(chat.selectedModel.shortName): \(downloads.pickerNote(chat.selectedModel))") { download(chat.selectedModel) }
                            .buttonStyle(PrimaryButtonStyle())
                            .fixedSize()
                    }
                }
            }
            .padding(14)
            .box(p.colorError.mix(p.panel, 0.08).color, border: p.colorError.alpha(0.35).color, radius: 10)
            .frame(maxWidth: 440)
        case .ready:
            VStack(spacing: 8) {
                ForEach(starters, id: \.self) { s in
                    Button { send(s) } label: {
                        HStack(spacing: 10) {
                            Text(s).font(theme.font(13)).foregroundStyle(p.fg.alpha(0.85).color).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Icon("up", size: 12, color: p.red.color, strokeWidth: 2.5).rotationEffect(.degrees(45))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .box(p.panel.alpha(0.7).color, border: p.border.color, radius: 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale())
                }
            }
            .frame(maxWidth: 440)
        case .generating:
            EmptyView()
        }
    }
}

// MARK: - Messages

/// One message, from plain values. Equatable on what it shows (the actions' closures do the same thing every time): a row that didn't change isn't
/// laid out again while the reply below it is written.
struct MessageRow: View, Equatable {
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.id == b.id && a.role == b.role && a.text == b.text && a.sources == b.sources && a.images == b.images
            && a.files == b.files && a.time == b.time && a.streaming == b.streaming && a.model == b.model
            && (!a.streaming || a.typing == b.typing) && a.maxWidth == b.maxWidth
            && a.actions.enabled == b.actions.enabled && a.actions.canFork == b.actions.canFork
    }

    let id: UUID
    let role: ChatMessage.Role
    let text: String
    var sources: [WebSource] = []
    var images: [String] = []
    var files: [String] = []
    var time: Date? = nil
    let streaming: Bool
    let model: String
    var typing = ChatSession.readingLabel
    let maxWidth: CGFloat
    var actions = MessageActions()

    var body: some View {
        switch role {
        case .user: LocalUserBubble(id: id, text: text, images: images, files: files, time: time, maxWidth: maxWidth, actions: actions)
        case .assistant:
            // Only the answer shows: until it starts, "Thinking…" (or what the chat is doing); a tool call shows as
            // its step. The model's thinking itself is never shown.
            let answer = ChatSession.visibleText(text)
            if answer.isEmpty {
                if streaming { LocalTyping(label: ChatSession.thinkingText(text)?.open == true ? "Thinking" : typing) }
            } else {
                LocalAIBubble(id: id, text: text, sources: sources, model: model, time: time, streaming: streaming, maxWidth: maxWidth, actions: actions)
                // words first, then a tool call being written: its step shows under them
                if streaming, ReplyText.pendingToolCall(text) != nil { LocalTyping(label: typing) }
            }
        case .note: MetaLine(text: text)
        case .tool: EmptyView()
        }
    }
}

/// .msg.user: the bubble's colors, radius, padding, border and bar from the theme's Bubbles settings; Copy under it.
/// .role-timestamp: the time a message was said, small and muted after the name; not today, the date too
/// ("Dec 12, 9:41"; another year adds it). Long-press shows the full date and time.
struct MessageTime: View {
    @Environment(ThemeStore.self) private var theme
    let date: Date

    var body: some View {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        let day = cal.isDateInToday(date) ? "" :
            date.formatted(cal.isDate(date, equalTo: .now, toGranularity: .year) ? .dateTime.month(.abbreviated).day()
                                                                              : .dateTime.month(.abbreviated).day().year()) + ", "
        Text(day + time)
            .font(theme.font(ChatMetrics(theme: theme).body * 0.7))
            .foregroundStyle(theme.palette.colorMutedAlt.color)
            .lineLimit(1).fixedSize()
            .contextMenu { Text(date.formatted(date: .complete, time: .standard)) }
    }
}

struct LocalUserBubble: View {
    @Environment(ThemeStore.self) private var theme
    let id: UUID
    let text: String
    var images: [String] = []
    var files: [String] = []
    var time: Date? = nil
    let maxWidth: CGFloat
    var actions = MessageActions()
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let p = theme.palette, b = theme.bubbles.user, m = ChatMetrics(theme: theme)
        let shape = UnevenRoundedRectangle(topLeadingRadius: b.radius, bottomLeadingRadius: b.radius, bottomTrailingRadius: 0, topTrailingRadius: b.radius)
        VStack(alignment: .trailing, spacing: 0) {
            if b.name || (b.time && time != nil) {
                HStack(spacing: 6) {
                    if b.name {
                        Circle().fill(p.fg.alpha(0.4).color).frame(width: 8, height: 8)
                        // a message another chat sent: from that chat, not you
                        (ChatLetter.parse(text).map { Text(verbatim: "Chat “\($0.from)”") } ?? Text("You"))
                            .font(theme.font(m.body * 0.9, .semibold)).foregroundStyle(p.fg.alpha(0.6).color).lineLimit(1)
                    }
                    if b.time, let time { MessageTime(date: time) }
                }
                .padding(.bottom, 6)
            }
            if editing {
                LocalEditBox(text: $draft, hint: "replies after this are replaced", action: "Send") {
                    editing = false
                    actions.resend(id, draft)
                } cancel: { editing = false }
            } else {
                if !text.isEmpty {
                    Text(ChatLetter.parse(text)?.body ?? text).font(m.bodyFont).foregroundStyle(p.fg.color).lineSpacing(m.body * 0.5).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                SentAttachments(images: images, files: files)
                if theme.bubbles.copy { UserFooter(id: id, text: text, actions: actions) { draft = text; editing = true } }
            }
        }
        .padding(.vertical, b.pad).padding(.horizontal, b.pad * 1.2)
        .background(b.bg ? p.userBubbleBg.color : .clear, in: shape)
        .overlay { if b.border { shape.strokeBorder(p.bubbleBorder.color) } }
        .overlay(alignment: .trailing) { if b.bar { Rectangle().fill(p.red.color).frame(width: 3) } }
        .frame(maxWidth: maxWidth, alignment: .trailing)
        .fixedSize(horizontal: !editing && text.count < 40 && images.isEmpty && files.isEmpty, vertical: false)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 8).padding(.vertical, 8)
        .contextMenu {
            Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
            if actions.enabled {
                Button { draft = text; editing = true } label: { Label("Edit", systemImage: "pencil") }
                Button { actions.resend(id, nil) } label: { Label("Resend", systemImage: "arrow.clockwise") }
                Button(role: .destructive) { actions.delete(id) } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .transition(.opacity.combined(with: .offset(y: 8)))
    }
}

/// .msg.ai: the model's name in --model-name, the reply as Markdown in the theme, Copy under it once it's done.
struct LocalAIBubble: View {
    @Environment(ThemeStore.self) private var theme
    var id = UUID()
    let text: String
    var sources: [WebSource] = []
    let model: String
    var time: Date? = nil
    let streaming: Bool
    let maxWidth: CGFloat
    var actions = MessageActions()
    @State private var pulse = 0
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let p = theme.palette, b = theme.bubbles.ai, m = ChatMetrics(theme: theme)
        let shape = UnevenRoundedRectangle(topLeadingRadius: b.radius, bottomLeadingRadius: 0, bottomTrailingRadius: b.radius, topTrailingRadius: b.radius)
        VStack(alignment: .leading, spacing: 0) {
            if b.name || (b.time && time != nil) {
                HStack(spacing: 6) {
                    if b.name {
                        Icon(def: Icons.provider(for: model) ?? Icons.provider(for: "qwen") ?? Icons.named("cpu"), size: 12, color: p.modelName.color).frame(width: 14, height: 14)
                        Text(model).font(theme.font(m.body * 0.9, .semibold)).foregroundStyle(p.modelName.color).lineLimit(1)
                    }
                    if b.time, let time { MessageTime(date: time) }
                    if streaming { Whirl(size: 11) }
                }
                .padding(.bottom, 6)
            }
            if editing {
                LocalEditBox(text: $draft, hint: "the model sees your version from the next message on", action: "Save", tall: true) {
                    editing = false
                    actions.editReply(id, draft)
                } cancel: { editing = false }
            } else if !answer.isEmpty { MarkdownView(text: LinkText.shorten(answer)) }
            if !sources.isEmpty { SourcesRow(sources: sources).padding(.top, 8) }
            if !streaming && !editing && theme.bubbles.copy && !answer.isEmpty {
                ReplyFooter(id: id, answer: answer, actions: actions) { draft = answer; editing = true }
            }
        }
        .padding(.vertical, b.pad).padding(.horizontal, b.pad * 1.2)
        .background(b.bg ? p.aiBubbleBg.color : .clear, in: shape)
        .overlay { if b.border { shape.strokeBorder(p.bubbleBorder.color) } }
        // The bubble lights up as it lands: nanocode's stream-complete-pulse (.7s ease-out; at its middle an inset
        // 1.5px outline in the theme's red, none before and after).
        .keyframeAnimator(initialValue: 0.0, trigger: pulse) { content, k in
            content.overlay {
                shape.inset(by: b.border ? 1 : 0).strokeBorder(p.red.color.opacity(k), lineWidth: 1.5).allowsHitTesting(false)
            }
        } keyframes: { _ in
            LinearKeyframe(1, duration: 0.35, timingCurve: .easeOut)
            LinearKeyframe(0, duration: 0.35, timingCurve: .easeOut)
        }
        .overlay(alignment: .leading) { if b.bar { Rectangle().fill(p.red.color).frame(width: 3) } }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 8).padding(.vertical, 8)
        .onChange(of: streaming) { was, now in
            guard was, !now, !answer.isEmpty else { return }
            pulse += 1
        }
        .contextMenu {
            Button { UIPasteboard.general.string = Markdown.plainText(answer) } label: { Label("Copy", systemImage: "doc.on.doc") }
            if actions.enabled && !streaming {
                Button { draft = answer; editing = true } label: { Label("Edit", systemImage: "pencil") }
                Button { actions.regenerate(id) } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                Button { actions.ask(ReplyAction.shortenPrompt) } label: { Label("Shorten", systemImage: "arrow.down.right.and.arrow.up.left") }
                Button { actions.ask(ReplyAction.explainPrompt) } label: { Label("Explain", systemImage: "questionmark.circle") }
                if actions.canFork {
                    Button { actions.fork(id) } label: { Label("Fork conversation", systemImage: "arrow.triangle.branch") }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: streaming)
    }

    private var answer: String { ChatSession.visibleText(text) }
}

/// One tool call, as nanocode's tool rows: the icon, what it did and on what, the result in one line; tap for all
/// of it. A whirl while it runs.
struct ToolStepRow: View {
    @Environment(ThemeStore.self) private var theme
    let icon: String
    let text: String
    let summary: String
    let detail: String
    let running: Bool
    @State private var open = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 6) {
            Button { if !detail.isEmpty { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } } label: {
                HStack(spacing: 7) {
                    Icon(icon.isEmpty ? "tools" : icon, size: 12, color: p.red.color).frame(width: 14)
                    Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(p.fg.alpha(0.8).color).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if running { Whirl(size: 10) } else if !summary.isEmpty {
                        Text(summary).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(p.fg.alpha(0.45).color).lineLimit(1)
                    }
                    if !detail.isEmpty {
                        Icon("down", size: 9, color: p.fg.alpha(0.4).color, strokeWidth: 2.5).rotationEffect(.degrees(open ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ScrollView {
                    Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.hlFg.alpha(0.85).color)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(8)
                .background(p.hlBg.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(p.panel.alpha(0.7).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border.color))
        .overlay(alignment: .leading) { Rectangle().fill(p.red.alpha(0.6).color).frame(width: 2).padding(.vertical, 4) }
        .padding(.leading, 8).padding(.trailing, 20).padding(.vertical, 3)
        .transition(.opacity.combined(with: .offset(y: 6)))
    }
}

/// The pages a web answer came from: [1] host, tappable.
struct SourcesRow: View {
    @Environment(ThemeStore.self) private var theme
    let sources: [WebSource]

    var body: some View {
        let p = theme.palette
        FlowRow(spacing: 6) {
            ForEach(Array(sources.enumerated()), id: \.offset) { i, s in
                if let url = URL(string: s.url) {
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Text("\(i + 1)").font(theme.font(10, .bold)).foregroundStyle(p.red.color)
                            // a long host (find-and-update.company-information.service.gov.uk) shortened: a chip
                            // can't be wider than the bubble
                            Text(LinkText.short(s.host, limit: 28)).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.7).color)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(p.panel.color, in: Capsule())
                        .overlay(Capsule().strokeBorder(p.border.color))
                    }
                }
            }
        }
    }
}

/// .msg.typing: the red wave and what it's doing, until the first word comes.
struct LocalTyping: View {
    @Environment(ThemeStore.self) private var theme
    let label: String
    static let wave = ["▁▂▃", "▂▃▄", "▃▄▅", "▄▅▆", "▅▆▅", "▆▅▄", "▅▄▃", "▄▃▂", "▃▂▁"]

    var body: some View {
        let p = theme.palette, b = theme.bubbles.ai
        TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 8) {
                Text(Self.wave[Int(t / 0.12) % Self.wave.count]).font(.system(size: 12, design: .monospaced)).tracking(0.5).foregroundStyle(p.red.color)
                Text(label + [".", "..", "..."][Int(t / 0.4) % 3]).font(theme.font(16 * 0.95 * 0.9)).foregroundStyle(p.fg.alpha(0.7).color).lineLimit(1)
            }
        }
        .padding(.vertical, b.pad * 0.8).padding(.horizontal, 14)
        .background(p.aiBubbleBg.color, in: RoundedRectangle(cornerRadius: b.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: b.radius, style: .continuous).strokeBorder(p.bubbleBorder.color))
        .padding(.leading, 8).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity.combined(with: .offset(y: 6)))
    }
}

/// .msg.meta: a line from the app (a model switched, a voice note), small and centered.
struct MetaLine: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    var body: some View {
        let p = theme.palette
        Text(text).font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.6).color).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(p.panel.alpha(0.8).color, in: Capsule())
            .overlay(Capsule().strokeBorder(p.border.color))
            .frame(maxWidth: .infinity).padding(.vertical, 6).padding(.leading, 12)
    }
}

/// The engine's line: loading, reading the prompt, tokens per second, memory. A dot in the state's color.
struct StatusLine: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession

    var body: some View {
        let p = theme.palette
        let gauge = ContextGauge(chat: chat)
        let hasGauge = gauge.fill.length > 0 && gauge.fill.used > 0 && !chat.messages.isEmpty
        if !chat.status.isEmpty || hasGauge {
            let c: RGB = {
                switch chat.phase {
                case .ready: return p.colorSuccess
                case .generating: return p.red
                case .loading, .idle: return p.colorWarning
                case .failed: return p.colorError
                }
            }()
            HStack(spacing: 7) {
                if !chat.status.isEmpty {
                    Circle().fill(c.color).frame(width: 6, height: 6).shadow(color: c.alpha(0.7).color, radius: 3)
                }
                Text(chat.status).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasGauge { gauge }
            }
            .padding(.horizontal, 16).padding(.vertical, 5)
        }
    }
}

// MARK: - Composer

/// #composer: the box (the text, then attach · talk · Send or Stop), as nanocode's.
struct LocalComposer: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject var voice: VoiceChat
    @Binding var input: String
    @Binding var focused: Bool
    let readingDocument: Bool
    let photos: () -> Void
    let files: () -> Void
    let pasteImage: () -> Void
    let send: () -> Void
    var toast: (String) -> Void = { _ in }
    @State private var launch = false
    @State private var mentions: [Mentions.Item] = []

    var body: some View {
        let p = theme.palette
        let hasText = !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = chat.phase == .ready && (hasText || !chat.attachments.isEmpty)
        // a message while the reply is written: into it, or (held) after it
        let canSteer = chat.phase == .generating && chat.peek == nil && hasText && chat.attachments.isEmpty
        let listening = voice.mode == .listening
        VStack(alignment: .leading, spacing: 8) {
            if !mentions.isEmpty { MentionList(items: mentions, pick: pickMention) }
            if !chat.queued.isEmpty || !chat.steering.isEmpty { waiting }
            if !chat.attachments.isEmpty || readingDocument { chips }
            // never disabled: a disabled field that had focus takes it (and the keyboard) back when it's enabled
            // again, after you'd put the keyboard away. Send still waits for the model.
            ComposerField(text: $input, focused: $focused, font: theme.uiFont(16), color: UIColor(p.fg.color),
                          tint: UIColor(p.red.color), longPaste: takePaste, pasteImage: { _ in pasteImage() })
                .frame(minHeight: 24)
                .background(alignment: .topLeading) {
                    if input.isEmpty {
                        Text(placeholder).font(theme.font(16)).foregroundStyle(p.fg.alpha(0.35).color).lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: input) { old, new in pasteCheck(old, new) }
                .task(id: input) { await findMentions() }
            HStack(spacing: 8) {
                // Files, and Photos (pictures and videos; hold it to paste a picture)
                Button(action: files) {
                    Icon("paperclip", size: 16, color: p.fg.color).frame(width: 30, height: 32).opacity(0.5)
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("Attach files")
                Button(action: photos) {
                    Icon("image", size: 16, color: p.fg.color).frame(width: 30, height: 32).opacity(0.5)
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("Attach photos or videos")
                .contextMenu {
                    Button { photos() } label: { Label("Photos and videos", systemImage: "photo.on.rectangle") }
                    Button { pasteImage() } label: { Label("Paste picture", systemImage: "doc.on.clipboard") }
                        .disabled(!UIPasteboard.general.hasImages)
                }
                // nanocode's think button: the brain, how hard the model thinks (for models that can: GGUF ones)
                if chat.gguf != nil { thinkButton }
                Spacer(minLength: 0)
                MicButton(voice: voice, canListen: chat.phase == .ready)
                if chat.phase == .generating {
                    if canSteer {
                        Button { send() } label: {
                            Icon("up", size: 16, color: .white, strokeWidth: 2.5).frame(width: 32, height: 32)
                                .glassButtonFace(p.sendBtn)
                        }
                        .buttonStyle(PressScale())
                        .accessibilityLabel("Send into this reply")
                        .contextMenu {
                            Button { send() } label: { Label("Send into this reply", systemImage: "arrow.turn.down.right") }
                            Button { chat.sendWhileBusy(input, after: true); input = "" } label: {
                                Label("Send after this reply", systemImage: "clock")
                            }
                        }
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                    Button { if chat.stop() { voice.stopSpeaking() } } label: {
                        Icon("stop", size: 12, color: p.fg.color).frame(width: 32, height: 32)
                            .glassButtonFace(p.sendBtn.mix(p.panel, 0.3), border: p.border, strength: 0.6)
                    }
                    .buttonStyle(.plain)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    Button {
                        guard canSend || listening else { return }
                        withAnimation(.timingCurve(0.6, 0, 0.4, 1, duration: 0.3)) { launch = true }
                        Task { try? await Task.sleep(nanoseconds: 300_000_000); launch = false }
                        send()
                    } label: {
                        Icon("up", size: 16, color: .white, strokeWidth: 2.5)
                            .offset(y: launch ? -26 : 0).opacity(launch ? 0 : 1)
                            .frame(width: 32, height: 32)
                            .glassButtonFace(p.sendBtn)
                    }
                    .buttonStyle(PressScale())
                    .opacity(canSend || listening ? 1 : 0.55)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.top, 4)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: chat.phase == .generating)
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .modifier(GlassComposer(border: listening ? p.red.alpha(0.6) : focused ? p.red.mix(p.inputBorder, 0.45) : p.inputBorder, listening: listening))
        .padding(.bottom, 6)
    }

    /// @ at the end of the box: what it could mean (the phone's notes, documents, files and chats, or the server's).
    private func findMentions() async {
        guard let q = Mentions.query(input) else { mentions = []; return }
        if chat.remote != nil {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            mentions = await Mentions.server(q, chat: chat)
        } else {
            mentions = Mentions.local(q, chat: chat)
        }
    }

    private func pickMention(_ item: Mentions.Item) {
        if let at = input.lastIndex(of: "@") { input = String(input[..<at]) + item.insert }
        if chat.remote == nil, let a = Mentions.attachment(item) { chat.attachments.append(a) }
        mentions = []
        focused = true
    }

    /// Messages waiting: sent into the reply (it reads them at its next step) or after it, as the page shows
    /// them: "Sends when this reply is done · Edit · Cancel".
    private var waiting: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array((chat.steering.map { ($0, false) } + chat.queued.map { ($0, true) }).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 6) {
                    Icon(item.1 ? "clock" : "send", size: 11, color: p.fg.alpha(0.5).color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ChatLetter.parse(item.0).map { "“\($0.from)”: " + $0.body } ?? item.0).font(theme.font(12.5)).foregroundStyle(p.fg.alpha(0.8).color).lineLimit(2)
                        Text(ChatLetter.parse(item.0) != nil && chat.phase != .generating ? "From another chat: sends when the model is ready"
                             : item.1 ? "Sends when this reply is done" : "Goes into the reply at its next step")
                            .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
                    }
                    Spacer(minLength: 4)
                    Button("Edit") { chat.unqueue(item.0); input = item.0; focused = true }
                        .font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain)
                    Button("Cancel") { chat.unqueue(item.0) }
                        .font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.55).color).buttonStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(p.fg.alpha(0.04).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    /// A long paste becomes a file chip (as the page does past 1500 characters or 25 lines).
    /// A paste this long goes as a chip (nanocode's: over 1500 characters, or 25 lines).
    private static func isLong(_ s: String) -> Bool {
        s.count > ChatAttachment.pasteChars || s.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } >= ChatAttachment.pasteLines
    }

    /// A paste, before it lands in the box: a long one becomes a chip.
    private func takePaste(_ s: String) -> Bool {
        guard Self.isLong(s) else { return false }
        withAnimation(.easeOut(duration: 0.2)) { chat.attachments.append(.paste(s)) }
        toast("Long paste attached as a file: tap it to put it back in the box")
        return true
    }

    /// Text that got into the box some other way (the keyboard's own paste, dictation, a share): what came in,
    /// wherever it went (at the end, the middle, over a selection), and if it's long, it's a chip instead.
    private func pasteCheck(_ old: String, _ new: String) {
        guard new.count - old.count > 200 else { return }
        let o = Array(old), n = Array(new)
        var pre = 0
        while pre < o.count, pre < n.count, o[pre] == n[pre] { pre += 1 }
        var suf = 0
        while suf < o.count - pre, suf < n.count - pre, o[o.count - 1 - suf] == n[n.count - 1 - suf] { suf += 1 }
        let inserted = String(n[pre..<(n.count - suf)])
        guard Self.isLong(inserted) else { return }
        input = String(n[..<pre]) + String(o[(o.count - suf)...])
        withAnimation(.easeOut(duration: 0.2)) { chat.attachments.append(.paste(inserted)) }
        toast("Long paste attached as a file: tap it to put it back in the box")
    }

    /// #chips: pictures as thumbnails, a paste as "Pasted text · N lines" (tap: back in the box), files by name; ×.
    private var chips: some View {
        let p = theme.palette
        let fit = chat.attachedDocumentFit
        return VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chat.attachments) { a in
                        ZStack(alignment: .topTrailing) {
                            Group {
                                if a.kind == .picture || a.kind == .video {
                                    ZStack {
                                        if let t = a.thumbnail { Image(uiImage: t).resizable().scaledToFill() } else { p.panel.color }
                                        if a.kind == .video {
                                            Image(systemName: "play.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                                                .frame(width: 24, height: 24).background(.black.opacity(0.45), in: Circle())
                                        }
                                    }
                                    .frame(width: 54, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.border.color))
                                    .contentShape(Rectangle())
                                    .onTapGesture { openChip(a) }
                                } else if a.kind == .pasted {
                                    VStack(alignment: .leading, spacing: 0) {
                                        HStack(spacing: 6) { Icon("file", size: 14, color: p.red.color); Text("Pasted text").font(theme.font(12, .medium)).foregroundStyle(p.fg.color) }
                                        Text("\(a.lines) lines").font(theme.font(10)).foregroundStyle(p.fg.alpha(0.5).color)
                                    }
                                    .padding(.horizontal, 10).frame(height: 40).box(p.bg.color, border: p.border.color, radius: 8)
                                    .onTapGesture {
                                        input += a.pasted ?? ""
                                        chat.attachments.removeAll { $0.id == a.id }
                                    }
                                } else {
                                    HStack(spacing: 6) {
                                        Icon("file", size: 14, color: p.red.color)
                                        Text(a.name).font(theme.font(12)).foregroundStyle(p.fg.alpha(0.7).color).lineLimit(1).frame(maxWidth: 150)
                                    }
                                    .padding(.horizontal, 10).frame(height: 40).box(p.bg.color, border: p.border.color, radius: 8)
                                    .contentShape(Rectangle())
                                    .onTapGesture { openChip(a) }
                                }
                            }
                            Button { withAnimation(.easeOut(duration: 0.15)) { chat.attachments.removeAll { $0.id == a.id } } } label: {
                                Text("×").font(.system(size: 11)).foregroundStyle(p.fg.color).frame(width: 18, height: 18)
                                    .background(p.panel.color, in: Circle()).overlay(Circle().strokeBorder(p.border.color))
                            }
                            .buttonStyle(.plain).offset(x: 6, y: -6)
                        }
                        .transition(.scale.combined(with: .opacity))
                    }
                    if readingDocument { Whirl(size: 14).frame(width: 40, height: 40) }
                }
                .padding(.top, 6).padding(.trailing, 6).padding(.leading, 2)
            }
            // what reaches the model, when it's not all of it
            if let fit, fit.truncated || fit.text.isEmpty {
                Text(fit.text.isEmpty ? "No room left in this chat: start a new chat"
                     : "Too long to read at once: it's read in parts, all of it (takes a while)")
                    .font(theme.font(10.5)).foregroundStyle((fit.text.isEmpty ? p.colorWarning : p.fg.alpha(0.5)).color).lineLimit(2)
            }
        }
    }

    /// .icon.think: the brain in red at .5 (.85 on high); a menu of the levels, the one in use checked.
    private var thinkButton: some View {
        let p = theme.palette
        let level = GGUFSettings.think
        return Menu {
            Section("How hard the model thinks") {
                ForEach(GGUFSettings.thinkLevels, id: \.self) { l in
                    Button { chat.setThink(l); toast("Thinking: " + l) } label: {
                        if l == level { Label(l + " · " + (GGUFSettings.thinkHelp[l] ?? ""), systemImage: "checkmark") }
                        else { Text(l + " · " + (GGUFSettings.thinkHelp[l] ?? "")) }
                    }
                }
            }
        } label: {
            Icon("brain", size: 15, color: p.red.color)
                .frame(width: 30, height: 32)
                .opacity(level == "high" ? 0.85 : level == "off" ? 0.35 : 0.5)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Thinking: " + level)
    }

    /// A chip opens in the gallery with the others waiting to be sent.
    private func openChip(_ a: ChatAttachment) {
        guard let u = a.openURL else { return }
        let list = chat.attachments.compactMap { x in x.openURL.map { (url: $0, label: x.kind == .picture || x.kind == .video ? nil : x.name) } }
        MediaGallery.show(MediaGallery.items(list), at: u)
    }

    private var placeholder: String {
        switch voice.mode {
        case .listening: return "Listening…"
        case .speaking: return "Speaking…"
        case .idle: return !chat.attachments.isEmpty ? "Ask about it, or send to summarize…" : (chat.hasModel ? "Message \(chat.modelShort)…" : "Get a model to start")
        }
    }
}

/// Talk: the mic (idle), the wave (listening: tap to send), the speaker crossed out (speaking: tap to stop).
struct MicButton: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var voice: VoiceChat
    let canListen: Bool

    var body: some View {
        let p = theme.palette
        let active = voice.mode != .idle
        Button { voice.micTapped() } label: {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: voice.mode != .listening)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                let k = voice.mode == .listening ? 0.5 - 0.5 * cos(2 * .pi * t) : 0
                Icon(def: icon, size: 16, color: active ? p.red.color : p.fg.color)
                    .opacity(active ? 1 : (canListen ? 0.5 : 0.25))
                    .frame(width: 32, height: 32)
                    .background(p.red.alpha(active ? 0.12 : 0).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        if active { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.red.alpha(0.35 + 0.35 * k).color) }
                    }
                    .shadow(color: p.red.alpha(0.35 * k).color, radius: 6 * k)
            }
        }
        .buttonStyle(PressScale())
        .disabled(!active && !canListen)
        .accessibilityLabel(voice.mode == .idle ? "Talk" : voice.mode == .listening ? "Stop listening and send" : "Stop speaking")
    }

    private var icon: IconDef {
        switch voice.mode {
        case .idle: return LocalIcons.mic
        case .listening: return LocalIcons.wave
        case .speaking: return LocalIcons.speakerOff
        }
    }
}

/// Icons nanocode's page doesn't have, drawn the same way (24-unit, stroke, round caps).
enum LocalIcons {
    private static let box = CGRect(x: 0, y: 0, width: 24, height: 24)
    static let mic = IconDef(viewBox: box, shapes: [.rect(9, 2, 6, 12, 3, .stroke), .path("M19 10v2a7 7 0 0 1-14 0v-2", .stroke), .line(12, 19, 12, 22)])
    static let wave = IconDef(viewBox: box, shapes: [.path("M2 10v3M6 6v11M10 3v18M14 8v7M18 5v13M22 10v3", .stroke)])
    static let speakerOff = IconDef(viewBox: box, shapes: [.poly([11, 5, 6, 9, 2, 9, 2, 15, 6, 15, 11, 19], closed: true, .stroke), .line(22, 9, 16, 15), .line(16, 9, 22, 15)])

    /// By name, for the ones asked for by name (a name the page lacks would be drawn as the wrench): a filled star
    /// for a starred email, scissors for Shorten.
    static let extra: [String: IconDef] = [
        "star-fill": IconDef(viewBox: box, shapes: [
            .path("m12 2 3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01z", .both)]),
        "scissors": IconDef(viewBox: box, shapes: [
            .circle(6, 6, 3, .stroke), .circle(6, 18, 3, .stroke),
            .path("M20 4 8.12 15.88M14.47 14.48 20 20M8.12 8.12 12 12", .stroke)]),
    ]

    static func named(_ name: String) -> IconDef { extra[name] ?? Icons.named(name) }
}

private struct DevRepo: Identifiable { let id: String }

/// In place of the composer while a saved chat is open to read: the reply still being written in the other chat
/// (or done), Back to it, and, once it's done, Continue to go on in this one.
private struct PeekBar: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    let saved: SavedChat

    var body: some View {
        let p = theme.palette
        let running = chat.phase == .generating
        let other = chat.messages.first { $0.role == .user }.map { ChatStore.title(from: $0.text) } ?? "the chat"
        HStack(spacing: 10) {
            if running { Whirl(size: 12) } else { Icon("check", size: 13, color: p.red.color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(running ? "Answering in another chat…" : "Answer ready")
                    .font(theme.font(13, .medium)).foregroundStyle(p.fg.color).lineLimit(1)
                Text(other).font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(1)
            }
            Spacer(minLength: 6)
            if !running {
                Button("Continue here") { chat.open(saved) }
                    .lineLimit(1).fixedSize()
                    .font(theme.font(12.5, .medium)).foregroundStyle(p.fg.alpha(0.75).color)
                    .buttonStyle(.plain)
            }
            Button { withAnimation(.easeOut(duration: 0.2)) { chat.closePeek() } } label: {
                Text("Back").font(theme.font(12.5, .semibold)).foregroundStyle(p.bg.color)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(p.sendBtn.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.inputBg.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.inputBorder.color))
        .padding(.bottom, 8)
    }
}

/// The chat keeps to its newest message: when a chat opens, as a reply streams, when one is done (its buttons come
/// in under it and the status line changes after the last word), and when the room for it gets smaller.
/// How far the chat is from its end, read while scrolling (not state: it changes every frame).
final class ScrollSpot {
    var fromBottom: CGFloat = 0
    /// nanocode's stick(): the chat follows what's written while it's at the end. Only your own scrolling takes it
    /// away (a reply growing, or the scroll to your message still on its way, doesn't); back within 80 of the end, it
    /// follows again.
    var pinned = true
    /// When your finger last moved the chat.
    var touched = Date.distantPast

    func moved(_ from: CGFloat) {
        fromBottom = from
        if from < 80 { pinned = true }
        else if Date().timeIntervalSince(touched) < 1.5 { pinned = false }   // you scrolled (or flicked) up
    }
}

/// The y of the chat's end in the scroll view.
private struct ChatEndY: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The red arc round the scroll button while an answer is written (#scrollBtn.working::after).
private struct DownSpinner: View {
    let color: Color
    @State private var turn = false
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .trim(from: 0, to: 0.5)
            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .padding(-1)
            .rotationEffect(.degrees(turn ? 360 : 0))
            .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { turn = true } }
            .allowsHitTesting(false)
    }
}

private struct StickToEnd: ViewModifier {
    let proxy: ScrollViewProxy
    @ObservedObject var chat: ChatSession
    let spot: ScrollSpot
    /// The scroll button was tapped.
    let tick: Int

    func body(content: Content) -> some View {
        content
            .onAppear { DispatchQueue.main.async { end() } }
            // another chat opened (its messages, not its id: a new chat gets its id when its first answer is saved,
            // and that mustn't pull you down from where you're reading)
            .onChange(of: chat.messages.first?.id) { _, _ in DispatchQueue.main.async { end() } }
            .onChange(of: chat.peek?.id) { _, _ in DispatchQueue.main.async { end() } }
            .onChange(of: tick) { _, _ in end() }
            // the reply is followed only while you're at the end (scrolled up to read, it stays there, as the page);
            // a chat opened to read stays where it's scrolled while the reply goes on in the other
            .onChange(of: chat.messages.last?.text) { _, _ in if chat.peek == nil, spot.pinned { end() } }
            .onChange(of: chat.messages.count) { old, new in
                // your own message always brings you to the end
                let yours = new > old && chat.messages[max(0, min(old, new))..<new].contains { $0.role == .user }
                if chat.peek == nil, spot.pinned || yours { end(animated: true) }
            }
            .onChange(of: chat.phase) { old, new in
                guard old == .generating, new != .generating, chat.peek == nil, spot.pinned else { return }
                for delay in [0.0, 0.12, 0.35] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { end(animated: true) }
                }
            }
            .background {
                GeometryReader { g in
                    Color.clear.onChange(of: g.size.height) { old, new in if new < old - 0.5, spot.pinned { end() } }
                }
            }
    }

    private func end(animated: Bool = false) {
        spot.pinned = true
        if animated { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
        else { proxy.scrollTo("end", anchor: .bottom) }
    }
}
