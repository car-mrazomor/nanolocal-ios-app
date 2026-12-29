import SwiftUI

/// Servers: the nanocode servers this iPhone can use besides itself, and adding one with its API key, the password
/// set in Settings → Remote, or an invite link. A server's chats are its own; the phone's stay on the phone.
struct ServersWindow: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject var connections = Connections.shared
    let close: () -> Void

    enum Way: String, CaseIterable { case key = "API key", password = "Password", invite = "Invite link" }
    @State private var way: Way = .key
    @State private var address = ""
    @State private var secret = ""
    @State private var name = UIDevice.current.name
    @State private var selfSigned = false
    @State private var working = false
    @State private var problem: String?
    @State private var adding = false
    @State private var renaming: Server?
    @State private var newName = ""
    @State private var removing: Server?

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Use nanocode on your Mac or a server: its model, tools and chats, from this iPhone. Chats you start on the phone stay on the phone; only a chat started on a server goes there.")
                    .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                ForEach(connections.servers) { s in row(s) }
                if adding || connections.servers.isEmpty {
                    form
                } else {
                    Button { withAnimation(.easeOut(duration: 0.15)) { adding = true } } label: {
                        HStack(spacing: 6) { Icon("plus", size: 13, color: p.fg.color); Text("Add a server") }
                    }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 6)
        }
        .frame(maxHeight: 560)
        .onAppear(perform: takeDraft)
        .onChange(of: connections.draft) { _, _ in takeDraft() }
        .alert("Rename server", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { if let s = renaming { connections.rename(s, to: newName) }; renaming = nil }
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let s = removing {
                    if chat.remote?.server == s.id { chat.usePhone() }
                    Task { await connections.remove(s) }
                }
                removing = nil
            }
        } message: { Text("Its key or sign-in leaves this iPhone. Its chats stay on the server.") }
    }

    private func takeDraft() {
        guard let d = connections.draft else { return }
        connections.draft = nil
        adding = true
        problem = nil
        switch d.kind {
        case .key: way = .key; address = d.address; secret = d.secret
        case .password: way = .password; address = d.address; secret = ""
        case .invite: way = .invite; address = d.address; secret = ""
        }
    }

    private func row(_ s: Server) -> some View {
        let p = theme.palette
        let me = connections.role(s.id)
        let here = chat.remote?.server == s.id
        let down = connections.down.contains(s.id)
        return HStack(spacing: 10) {
            Icon("plug", size: 15, color: (here ? p.red : p.fg.alpha(0.6)).color)
                .frame(width: 30, height: 30)
                .background((here ? p.red.alpha(0.12) : p.fg.alpha(0.05)).color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s.name).font(theme.font(13.6, .semibold)).foregroundStyle(p.fg.color).lineLimit(1)
                    Text(me.role).font(theme.font(10)).foregroundStyle(p.fg.alpha(0.6).color)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(p.border.color))
                }
                Text(s.shortAddress + (down ? " · can't reach it" : "") + (me.name.isEmpty ? "" : " · as " + me.name))
                    .font(theme.font(11)).foregroundStyle((down ? p.colorWarning : p.fg.alpha(0.5)).color).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("New chat") { chat.useServer(s.id); close() }
                .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12.5, primary: !here))
                .disabled(chat.phase == .generating || chat.phase == .loading)
            Menu {
                Button("Rename") { newName = s.name; renaming = s }
                Button("Check again") { Task { await connections.refreshMe(s.id); await ServerLists.shared.load(s.id) } }
                Button("Remove", role: .destructive) { removing = s }
            } label: { Icon("more", size: 14, color: p.fg.alpha(0.6).color).frame(width: 28, height: 28) }
        }
        .padding(.vertical, 4)
    }

    // MARK: Adding one

    private var form: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 8) {
            Text("ADD A SERVER").font(theme.rem(0.75)).tracking(0.5).foregroundStyle(p.fg.alpha(0.65).color).padding(.top, 6)
            HStack(spacing: 4) {
                ForEach(Way.allCases, id: \.self) { w in
                    Button { way = w; problem = nil } label: {
                        Text(w.rawValue).font(theme.font(12, way == w ? .semibold : .regular))
                            .foregroundStyle((way == w ? p.fg : p.fg.alpha(0.6)).color)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background((way == w ? p.red.alpha(0.12) : p.fg.alpha(0.04)).color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            field(way == .invite ? "Invite link (https://…/#invite=nci_…)" : "Address: 192.168.1.20:8765, mac.local or https://…", $address, url: true)
            switch way {
            case .key: field("API key (nanocode serve prints it)", $secret, secure: true)
            case .password: field("Password (Settings → Remote on the computer)", $secret, secure: true)
            case .invite: field("Your name", $name)
            }
            if way != .invite {
                Button { selfSigned.toggle() } label: {
                    HStack(spacing: 8) {
                        MiniSwitch(on: selfSigned)
                        Text("Trust a self-signed certificate (your own Caddy or nginx)").font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.7).color)
                    }
                }
                .buttonStyle(.plain)
            }
            if let problem {
                Text(problem).font(theme.font(11.5)).foregroundStyle(p.colorError.color).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { connect() } label: {
                    HStack(spacing: 6) {
                        if working { ProgressView().controlSize(.small) }
                        Text(working ? "Connecting" : way == .invite ? "Join" : way == .password ? "Sign in" : "Connect")
                    }
                }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true))
                .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty || (way != .invite && secret.isEmpty))
                if !connections.servers.isEmpty {
                    Button("Cancel") { adding = false; problem = nil }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                }
            }
            Text(help).font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: address) {
            // a server with a sign-in password: offer it (as the page's login card does)
            guard way == .key, !address.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if await connections.passwordOffered(address, trustSelfSigned: selfSigned), way == .key, secret.isEmpty { way = .password }
        }
    }

    private var help: String {
        switch way {
        case .key: return "On the computer: nanocode serve --host 0.0.0.0 --yes. It prints the key (also in ~/.nanocode/config.json, under \"api\"). Kept in this iPhone's Keychain."
        case .password: return "Set a password and an address (Tailscale, Cloudflare or your own) in nanocode's Settings → Remote. This iPhone gets a sign-in of its own, kept in the Keychain; sign it out there any time."
        case .invite: return "Someone with a nanocode server invited you (Settings → Remote → People). You join as editor or viewer: what you can do there depends on it."
        }
    }

    private func field(_ placeholder: String, _ text: Binding<String>, secure: Bool = false, url: Bool = false) -> some View {
        let p = theme.palette
        return Group {
            if secure {
                SecureField("", text: text, prompt: Text(placeholder).foregroundStyle(p.fg.alpha(0.35).color))
            } else {
                TextField("", text: text, prompt: Text(placeholder).foregroundStyle(p.fg.alpha(0.35).color))
                    .keyboardType(url ? .URL : .default)
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .font(theme.font(13)).foregroundStyle(p.fg.color).tint(p.red.color)
        .padding(.horizontal, 10).frame(height: 34)
        .box(p.inputBg.color, border: p.inputBorder.color, radius: 8)
    }

    private func connect() {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                let s: Server
                switch way {
                case .key: s = try await connections.add(address: address, key: secret, trustSelfSigned: selfSigned)
                case .password: s = try await connections.signIn(address: address, password: secret, trustSelfSigned: selfSigned)
                case .invite: s = try await connections.join(link: address, name: name.trimmingCharacters(in: .whitespaces))
                }
                secret = ""
                address = ""
                adding = false
                await ServerLists.shared.load(s.id)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
