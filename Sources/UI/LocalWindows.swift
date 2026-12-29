import SwiftUI
import AVFoundation

enum LocalWindow: Equatable {
    case settings, theme, chats, appIcon, files, tools, memory, skills, scheduled, themeShuffle, servers, inbox, documents, canvas, home, server, backups, command

    var icon: String {
        switch self {
        case .theme, .themeShuffle: return "palette"
        case .chats: return "chat"
        case .appIcon: return "image"
        case .files: return "folder"
        case .tools: return "tools"
        case .memory: return "brain"
        case .skills: return "puzzle"
        case .scheduled: return "clock"
        case .settings: return "gear"
        case .servers: return "plug"
        case .inbox: return "inbox"
        case .documents: return "note"
        case .canvas: return "palette"
        case .home: return "grid"
        case .server: return "term"
        case .backups: return "archive"
        case .command: return "search"
        }
    }

    var title: String {
        switch self {
        case .theme: return "Theme"
        case .themeShuffle: return "Themes to shuffle"
        case .chats: return "Chats"
        case .appIcon: return "App icon"
        case .files: return "Files"
        case .tools: return "Tools"
        case .memory: return "Memory"
        case .skills: return "Skills"
        case .scheduled: return "Scheduled"
        case .settings: return "Settings"
        case .servers: return "Servers"
        case .inbox: return "Inbox"
        case .documents: return "Documents"
        case .canvas: return "Canvas"
        case .home: return "Home"
        case .server: return "Server"
        case .backups: return "Backups"
        case .command: return "Search and do"
        }
    }
}

/// .modal-wrap + .theme-win, as nanocode's windows: the backdrop, var(--bg), 1px border, radius 10, the title in red
/// and ×.
struct LocalWindowHost<Content: View>: View {
    @Environment(ThemeStore.self) private var theme
    let window: LocalWindow
    let close: () -> Void
    /// Opened from Settings: ‹ goes back there.
    var back: (() -> Void)? = nil
    @ViewBuilder var content: Content
    @State private var shown = false

    var body: some View {
        let p = theme.palette
        ZStack(alignment: .top) {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 6) {
                        if let back {
                            Button(action: back) {
                                Icon("back", size: 14, color: p.fg.alpha(0.7).color).frame(width: 28, height: 28).contentShape(Rectangle())
                            }
                            .buttonStyle(HoverTint(radius: 6))
                            .accessibilityLabel("Back to Settings")
                            .padding(.leading, -6)
                        }
                        Icon(window.icon, size: 14, color: p.red.color)
                        Text(LocalizedStringKey(window.title)).font(theme.font(14, .semibold)).foregroundStyle(p.red.color)
                    }
                    Spacer()
                    Button(action: close) { Icon("x", size: 14, color: p.fg.alpha(0.58).color).frame(width: 28, height: 28) }
                        .buttonStyle(HoverTint(radius: 6))
                }
                .padding(.horizontal, 2).padding(.bottom, 6)
                content
            }
            .padding(10)
            .frame(maxWidth: 760)
            .glassPanel(fill: p.bg)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 10)
            .scaleEffect(shown ? 1 : 0.97).opacity(shown ? 1 : 0)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.22)) { shown = true } }
    }
}

/// Settings: what the app this one is based on had in its ⋯ menu (the model, how it answers, the voice, the expert
/// cache, the reference check, the models, the licences), and the look: the theme and the app icon.
struct LocalSettings: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @AppStorage(ToolLook.key) private var toolLook = "nanocode"
    @AppStorage(LocalTheme.randomKey) private var randomTheme = false
    @AppStorage(LocalPattern.autoKey) private var autoPattern = false
    @AppStorage(GlassLook.key) private var glassLook = true
    @AppStorage(ThemeShuffle.autoKey) private var autoTheme = false
    @AppStorage(ThemeShuffle.everyKey) private var themeEvery = ThemeShuffle.defaultEvery
    @AppStorage(ThemeShuffle.poolKey) private var themePool = ""
    @AppStorage(LocalPattern.everyKey) private var patternEvery = LocalPattern.defaultEvery
    @ObservedObject var voice: VoiceChat
    enum Next { case theme, themeShuffle, appIcon, models, acknowledgements, check, lastCheck, email, emailSetup, tools, memory, skills, scheduled, servers, backups }
    let open: (Next) -> Void

    var body: some View {
        let p = theme.palette
        let busy = chat.phase == .generating || chat.phase == .loading
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                CardText(chat.webTools
                    ? "Everything runs on this iPhone: the model, listening and speaking. With web tools on, the model may search DuckDuckGo and open pages when it needs to."
                    : "Everything runs on this iPhone: the model, listening and speaking. Nothing is sent anywhere.").padding(.bottom, -4)
                section("Look") {
                    HStack(spacing: 10) {
                        Image(uiImage: LocalLook.logo(theme)).resizable().scaledToFit().frame(width: 26, height: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Theme").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Text(theme.allThemes.first { $0.name == theme.spec.name }?.label ?? theme.spec.name)
                                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        Spacer()
                        Button("Theme…") { open(.theme) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                    }
                    // the app icon: its own window, as the theme
                    HStack(spacing: 10) {
                        IconPreview(id: LocalLook.currentIcon).frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("App icon").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Text(LocalLook.label(LocalLook.currentIcon)).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        Spacer()
                        Button("App icon…") { open(.appIcon) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                    }
                    .padding(.top, 10)
                    // the background pattern (nanocode's Theme → Pattern)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Pattern").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Text(LocalPattern.title(theme.spec.pattern) + (LocalPattern.isDefault(theme) ? " · the theme's own" : ""))
                                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        Spacer()
                        Menu {
                            ForEach(LocalPattern.all, id: \.id) { pat in
                                Button { LocalPattern.set(pat.id, theme) } label: {
                                    if pat.id == theme.spec.pattern { Label(pat.title, systemImage: "checkmark") } else { Text(pat.title) }
                                }
                            }
                        } label: { valueChip(LocalPattern.title(theme.spec.pattern)) }
                    }
                    .padding(.top, 10)
                    FlowRow(spacing: 8) {
                        Button("New pattern") { LocalPattern.shuffle(theme) }
                            .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        Button("Theme's pattern") { LocalPattern.reset(theme) }
                            .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                            .disabled(LocalPattern.isDefault(theme)).opacity(LocalPattern.isDefault(theme) ? 0.5 : 1)
                    }
                    .padding(.top, 4)
                    if GlassLook.available {
                        toggle("Liquid Glass", "iOS's glass on the bars, buttons, windows and sidebar, in your theme's colours. Off: the classic look.", $glassLook)
                            .padding(.top, 6)
                    }
                    toggle("Change pattern automatically", "A new pattern at random every \(patternEvery == 1 ? "minute" : "\(patternEvery) minutes") while the app is open.",
                           $autoPattern)
                        .padding(.top, 6)
                    if autoPattern {
                        HStack {
                            Text("Every").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Spacer()
                            Menu {
                                ForEach(LocalPattern.everyChoices, id: \.self) { m in
                                    Button { patternEvery = m } label: {
                                        let t = m == 1 ? "1 minute" : "\(m) minutes"
                                        if m == patternEvery { Label(t, systemImage: "checkmark") } else { Text(t) }
                                    }
                                }
                            } label: { valueChip(patternEvery == 1 ? "1 min" : "\(patternEvery) min") }
                        }
                        .padding(.vertical, 4)
                    }
                    toggle("Change theme automatically", "Another theme every \(themeEvery == 1 ? "minute" : "\(themeEvery) minutes") while the app is open, from the themes you choose.",
                           $autoTheme)
                        .padding(.top, 6)
                    if autoTheme {
                        HStack {
                            Text("Every").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Spacer()
                            Menu {
                                ForEach(LocalPattern.everyChoices, id: \.self) { m in
                                    Button { themeEvery = m } label: {
                                        let t = m == 1 ? "1 minute" : "\(m) minutes"
                                        if m == themeEvery { Label(t, systemImage: "checkmark") } else { Text(t) }
                                    }
                                }
                            } label: { valueChip(themeEvery == 1 ? "1 min" : "\(themeEvery) min") }
                        }
                        .padding(.vertical, 4)
                    }
                    toggle("Random theme at launch", "Each time the app starts fresh (closed, not just left), it picks another theme at random, from the themes you choose.",
                           $randomTheme)
                        .padding(.top, 6)
                    if autoTheme || randomTheme {
                        let n = ThemeShuffle.pool(themePool).intersection(theme.allThemes.map(\.name)).count
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Themes to shuffle").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                                Text(n == 0 ? "All \(theme.allThemes.count)" : "\(n) chosen").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                            }
                            Spacer()
                            Button("Choose…") { open(.themeShuffle) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        }
                        .padding(.vertical, 4)
                    }
                    // detail: how much of the tool steps shows
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Detail").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Text("How much of the model's tool steps shows in a chat.").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        Spacer()
                        Menu {
                            ForEach(ToolLook.levels, id: \.0) { k, t in
                                Button { toolLook = k } label: { if toolLook == k { Label(t, systemImage: "checkmark") } else { Text(t) } }
                            }
                        } label: { valueChip(ToolLook.levels.first { $0.0 == toolLook }?.1 ?? "Every step") }
                    }
                    .padding(.top, 6)
                }
                section("Answers") {
                    if chat.gguf != nil {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Context").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                                Text("How much of the chat, a document or web pages the model keeps in mind. More takes more memory.")
                                    .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Menu {
                                ForEach(GGUFSettings.contextChoices, id: \.self) { n in
                                    Button { chat.setGGUFContext(n) } label: {
                                        let t = "\(n / 1024)K tokens"
                                        if n == GGUFSettings.contextTokens { Label(t, systemImage: "checkmark") } else { Text(t) }
                                    }
                                }
                            } label: { valueChip("\(GGUFSettings.contextTokens / 1024)K") }
                            .disabled(busy)
                        }
                        .padding(.vertical, 4)
                    } else {
                    toggle("Sampling (temperature 0.7)", "Off: the same question gets the same answer.", $chat.sampling)
                    if chat.selectedModel == .qwen4 {
                        toggle("Fast mode", "4-bit weights and 2-bit experts: quicker, a little less exact.",
                               Binding(get: { chat.fastMode }, set: { chat.setFastMode($0) }), disabled: busy)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Expert cache").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                            Text("More is faster, until the phone runs short of memory.").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        Spacer()
                        Menu {
                            ForEach(chat.selectedModel.cacheChoicesMB, id: \.self) { mb in
                                Button { chat.updateCacheMB(mb) } label: {
                                    if mb == chat.cacheMB { Label(EngineMemory.formatMB(mb), systemImage: "checkmark") } else { Text(EngineMemory.formatMB(mb)) }
                                }
                            }
                        } label: { valueChip(EngineMemory.formatMB(chat.cacheMB)) }
                        .disabled(busy)
                    }
                    .padding(.vertical, 4)
                    }
                    toggle("Web tools", "The model searches the web and reads pages by itself when a question needs it (ask for deep research for a report with sources). Off: nothing leaves the phone.", $chat.webTools)
                }
                section("Agent") {
                    Text("Tools the model uses on its own, all on this iPhone: your notes, files, a map, a calculator, your calendar, reminders and contacts, timers and scheduled tasks. It remembers what you tell it, and follows skills for kinds of tasks.")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    FlowRow(spacing: 8) {
                        Button("Tools…") { open(.tools) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        Button("Memory…") { open(.memory) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        Button("Skills…") { open(.skills) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        Button("Scheduled…") { open(.scheduled) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                    }
                    .padding(.top, 6)
                }
                section("Servers") {
                    let n = Connections.shared.servers.count
                    Text(n == 0 ? "Use nanocode on your Mac or a server too: its model, tools and chats, with an API key, a password or an invite link. Chats on this iPhone stay here."
                         : "\(n) nanocode server\(n == 1 ? "" : "s"). Pick one in the model menu for a chat on it; chats on this iPhone stay here.")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    Button(n == 0 ? "Add a server…" : "Servers…") { open(.servers) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                }
                section("Language") {
                    Text("nanolocal follows your iPhone's language, or the one you pick for it in iOS Settings (Deutsch, Español, Français, Hrvatski, Italiano, Português, Srpski, as nanocode's).")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    Button("Choose in iOS Settings…") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                }
                section("Backups") {
                    Text("Your chats, notes, memory, documents, apps and settings in one zip, to keep in Files; put one back later.")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    Button("Backups…") { open(.backups) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                }
                section("Email") {
                    let cfg = Mail.config
                    Text(cfg.map { "Connected as \($0.address). The model can read, search, sort and draft your email; anything it writes to send waits in the chat for you." }
                         ?? "Connect your mailbox (Gmail, iCloud, Outlook, Yahoo, Fastmail or any IMAP/SMTP server) to read and write email here, and to let the model help with it.")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                    FlowRow(spacing: 8) {
                        if cfg != nil {
                            Button("Open Email") { open(.email) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                            Button("Email settings") { open(.emailSetup) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        } else {
                            Button("Connect email") { open(.emailSetup) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true))
                        }
                    }
                }
                section("Voice") {
                    toggle("Speak answers aloud", "After a spoken question the mic opens again by itself, until you're quiet for 10 seconds.", $voice.speakAnswers)
                    HStack {
                        Text("Voice").font(theme.font(13.6)).foregroundStyle(p.fg.color)
                        Spacer()
                        Menu {
                            Button { voice.voiceIdentifier = nil } label: {
                                if voice.voiceIdentifier == nil { Label("Automatic", systemImage: "checkmark") } else { Text("Automatic") }
                            }
                            ForEach(voice.voiceChoices, id: \.identifier) { v in
                                Button { voice.voiceIdentifier = v.identifier } label: {
                                    let t = "\(v.name) (\(v.language), \(SpokenLanguage.qualityName(v)))"
                                    if voice.voiceIdentifier == v.identifier { Label(t, systemImage: "checkmark") } else { Text(t) }
                                }
                            }
                        } label: { valueChip(voiceName) }
                    }
                    .padding(.vertical, 4)
                }
                section("Models") {
                    FlowRow(spacing: 8) {
                        Button("Models…") { open(.models) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        if chat.gguf == nil {
                            Button("Run greedy check") { open(.check) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13)).disabled(busy)
                        }
                        if !chat.checkLines.isEmpty {
                            Button("Last check") { open(.lastCheck) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                        }
                        Button("Acknowledgements") { open(.acknowledgements) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                    }
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 6)
        }
    }

    private var voiceName: String {
        guard let id = voice.voiceIdentifier, let v = AVSpeechSynthesisVoice(identifier: id) else { return "Automatic" }
        return v.name
    }

    // .section h3: .75rem, uppercase, fg 65%
    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: String.LocalizationValue(title)).uppercased()).font(theme.rem(0.75)).tracking(0.5).foregroundStyle(theme.palette.fg.alpha(0.65).color)
            c()
        }
        .padding(.top, 14).padding(.bottom, 12)
    }

    /// A setting with nanocode's switch (.mini-switch) at the right.
    private func toggle(_ title: String, _ hint: String, _ on: Binding<Bool>, disabled: Bool = false) -> some View {
        let p = theme.palette
        return Button { on.wrappedValue.toggle() } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(theme.font(13.6)).foregroundStyle(p.fg.color)
                    Text(hint).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MiniSwitch(on: on.wrappedValue)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled).opacity(disabled ? 0.5 : 1)
    }

    private func valueChip(_ text: String) -> some View {
        let p = theme.palette
        return HStack(spacing: 4) {
            Text(text).lineLimit(1)
            Icon("down", size: 10, color: p.fg.alpha(0.6).color, strokeWidth: 2.5)
        }
        .font(theme.font(12)).foregroundStyle(p.fg.color)
        .padding(.horizontal, 10).frame(height: 28)
        .box(p.bg.color, border: p.border.color, radius: 6)
    }
}

/// The greedy check: the engine answers a fixed prompt and the reply is compared with its reference.
struct CheckSheet: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chat: ChatSession

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    Icon("shield", size: 14, color: p.red.color)
                    Text("Greedy check").font(theme.font(14, .semibold)).foregroundStyle(p.red.color)
                }
                Spacer()
                if !chat.checkLines.isEmpty {
                    Button("Copy") { UIPasteboard.general.string = chat.checkLines.joined(separator: "\n") }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                }
                Button { dismiss() } label: { Icon("x", size: 14, color: p.fg.alpha(0.58).color).frame(width: 28, height: 28) }
                    .buttonStyle(HoverTint(radius: 6))
            }
            .padding(.bottom, 10)
            HStack(spacing: 8) {
                if chat.checking { Whirl(size: 12) }
                Text(chat.checking ? "Checking against the reference…" : chat.checkMatched ? "Matches the reference" : "Check output")
                    .font(theme.font(13, .semibold))
                    .foregroundStyle((chat.checking ? p.fg : chat.checkMatched ? p.colorSuccess : p.colorWarning).color)
            }
            .padding(.bottom, 10)
            ScrollView {
                Text(chat.checkLines.joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(p.hlFg.color).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(p.hlBg.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border.color))
        }
        .padding(16)
        .background(p.bg.color.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .preferredColorScheme(theme.scheme)
    }
}
