import SwiftUI

/// The Email window (the web page's #mailWin), over everything on a phone: the head with the unread badge, the folder
/// and filter menus, search, select, the list by day, one message read in place, and the setup form.
struct MailPane: View {
    @Environment(ThemeStore.self) private var theme
    @Bindable var mail = MailHost.shared
    @State private var shown = false
    @State private var searchText = ""
    @State private var confirmDelete = false

    var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            head
            if mail.showSetup || !mail.setUp {
                ScrollView { MailSetupForm().padding(12) }.scrollDismissesKeyboard(.interactively)
            } else if let r = mail.reading {
                MailReader(reading: r)
            } else {
                bar.padding(.horizontal, 10).padding(.top, 8)
                searchRow.padding(.horizontal, 10).padding(.top, 8)
                if mail.selecting { bulkBar.padding(.horizontal, 10).padding(.top, 8) }
                list
            }
        }
        .background(p.panel.color.ignoresSafeArea())
        .offset(y: shown ? 0 : 30).opacity(shown ? 1 : 0)
        .onAppear {
            searchText = mail.query
            withAnimation(.easeOut(duration: 0.22)) { shown = true }
        }
        .confirmationDialog("Move \(mail.picked.count) email\(mail.picked.count == 1 ? "" : "s") to the Trash?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { mail.bulk(moveTo: "trash", done: "Moved to Trash") }
        }
    }

    // .win-head: Email, the unread badge, "N in Inbox", ×
    private var head: some View {
        let p = theme.palette
        let f = mail.currentFolder
        return HStack(spacing: 6) {
            if mail.reading != nil {
                Button { mail.back() } label: { HStack(spacing: 4) { Icon("back", size: 14, color: p.fg.color); Text("Back") } }
                    .buttonStyle(PaneButtonStyle(height: 28, fontSize: 12, padX: 8, plain: true))
                Spacer()
            } else if mail.showSetup && mail.setUp {
                Button { mail.showSetup = false; if !mail.loaded { Task { await mail.load() } } } label: {
                    HStack(spacing: 4) { Icon("back", size: 14, color: p.fg.color); Text("Back") }
                }
                .buttonStyle(PaneButtonStyle(height: 28, fontSize: 12, padX: 8, plain: true))
                Spacer()
            } else {
                if mail.fromSettings {
                    Button { mail.close() } label: { Icon("back", size: 14, color: p.fg.alpha(0.7).color) }
                        .buttonStyle(PaneButtonStyle(height: 28, padX: 6, plain: true))
                        .accessibilityLabel("Back to Settings")
                        .padding(.leading, -6)
                }
                Icon("mail", size: 15, color: p.red.color)
                Text("Email").font(theme.ui(14, .semibold)).foregroundStyle(p.red.color)
                if mail.setUp && !mail.showSetup {
                    if (f.unread ?? 0) > 0 || mail.filter == "unread" {
                        Button { mail.setFilter(mail.filter == "unread" ? "all" : "unread") } label: {
                            Text(mail.filter == "unread" ? "show all" : "\((f.unread ?? 0) > 999 ? "999+" : "\(f.unread ?? 0)") unread")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle((mail.filter == "unread" ? p.red : p.bg).color)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(mail.filter == "unread" ? Color.clear : p.red.color, in: Capsule())
                                .overlay(Capsule().strokeBorder(mail.filter == "unread" ? p.red.alpha(0.5).color : .clear))
                        }
                        .buttonStyle(.plain)
                    }
                    if let t = f.total {
                        Text("\(t.formatted()) in \(f.label)").font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.45).color).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            Button { mail.close() } label: { Icon("x", size: 14, color: p.fg.color) }
                .buttonStyle(PaneButtonStyle(height: 28, padX: 8, plain: true))
                .accessibilityLabel("Close")
        }
        .frame(minHeight: 30)
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(p.border.color).frame(height: 1).padding(.horizontal, 10) }
    }

    // .mail-bar: the folder, the filter, Select, refresh, settings, New
    private var bar: some View {
        let p = theme.palette
        let f = mail.currentFolder
        return HStack(spacing: 6) {
            Menu {
                Section("Folders") {
                    ForEach(mail.folders.isEmpty ? [Mail.Folder(name: "INBOX", kind: "inbox")] : mail.folders) { x in
                        let label = (x.unread ?? 0) > 0 ? "\(x.label)  ·  \(x.unread!)" : x.label
                        Button { mail.pick(folder: x) } label: {
                            if x.name == mail.folder { Label(label, systemImage: "checkmark") } else { Text(label) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Icon(f.icon, size: 13, color: p.red.color)
                    Text(f.label).lineLimit(1)
                    Icon("down", size: 10, color: p.fg.alpha(0.6).color, strokeWidth: 2.5)
                }
            }
            .buttonStyle(PaneButtonStyle(height: 30, fontSize: 12))
            Menu {
                ForEach([("all", "All"), ("unread", "Unread"), ("starred", "Starred")], id: \.0) { k, label in
                    Button { mail.setFilter(k) } label: { if mail.filter == k { Label(label, systemImage: "checkmark") } else { Text(label) } }
                }
            } label: {
                HStack(spacing: 5) {
                    Icon("sliders", size: 13, color: (mail.filter != "all" ? p.red : p.fg).color)
                    Text(mail.filter == "unread" ? "Unread" : mail.filter == "starred" ? "Starred" : "All")
                    Icon("down", size: 10, color: p.fg.alpha(0.6).color, strokeWidth: 2.5)
                }
            }
            .buttonStyle(PaneButtonStyle(height: 30, fontSize: 12, on: mail.filter != "all"))
            Button { mail.selecting.toggle(); if !mail.selecting { mail.picked = [] } } label: { Icon("check", size: 13, color: (mail.selecting ? p.red : p.fg).color) }
                .buttonStyle(PaneButtonStyle(height: 30, padX: 8, on: mail.selecting)).accessibilityLabel("Select several")
            Button { mail.refresh() } label: { Icon("refresh", size: 13, color: p.fg.color) }
                .buttonStyle(PaneButtonStyle(height: 30, padX: 8)).accessibilityLabel("Refresh")
            Button { mail.showSetup = true } label: { Icon("gear", size: 13, color: p.fg.color) }
                .buttonStyle(PaneButtonStyle(height: 30, padX: 8)).accessibilityLabel("Email settings")
            Spacer(minLength: 0)
            Button { mail.write() } label: {
                HStack(spacing: 5) { Icon("pencil", size: 13, color: .white); Text("New") }
                    .font(theme.ui(12, .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(p.sendBtn.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var searchRow: some View {
        let p = theme.palette
        return HStack(spacing: 6) {
            Icon("search", size: 13, color: p.fg.alpha(0.5).color)
            TextField("", text: $searchText, prompt: Text("Search by name or text").foregroundColor(p.faint.color))
                .font(theme.ui(12)).foregroundStyle(p.fg.color)
                .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                .onSubmit { mail.search(searchText) }
            if !mail.query.isEmpty || !searchText.isEmpty {
                Button { searchText = ""; mail.search("") } label: { Icon("x", size: 12, color: p.fg.alpha(0.6).color) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .box(p.bg.color, border: p.border.color, radius: 6)
    }

    // .mail-bulk: All in view, N selected, Actions, Delete, ×
    private var bulkBar: some View {
        let p = theme.palette
        let all = !mail.shown.isEmpty && mail.shown.allSatisfy { mail.picked.contains($0.uid) }
        return HStack(spacing: 8) {
            Button {
                if all { mail.picked = [] } else { mail.picked = Set(mail.shown.map(\.uid)) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: all ? "checkmark.square.fill" : "square").foregroundStyle((all ? p.red : p.fg.alpha(0.6)).color)
                    Text("All")
                }
                .font(theme.ui(12)).foregroundStyle(p.fg.color)
            }
            .buttonStyle(.plain)
            Text("\(mail.picked.count) selected").font(theme.ui(12)).foregroundStyle(p.fg.alpha(0.6).color)
            Spacer(minLength: 0)
            Menu {
                Button("Mark as read") { mail.bulk(add: ["read"], done: "Marked as read") }
                Button("Mark as unread") { mail.bulk(remove: ["read"], done: "Marked as unread") }
                Button("Star") { mail.bulk(add: ["starred"], done: "Starred") }
                Button("Unstar") { mail.bulk(remove: ["starred"], done: "Unstarred") }
                Divider()
                if mail.kind != "archive" && mail.kind != "all" { Button("Archive") { mail.bulk(moveTo: "archive", done: "Archived") } }
                if mail.kind != "inbox" { Button("Move to Inbox") { mail.bulk(moveTo: "inbox", done: "Moved to Inbox") } }
                if mail.kind != "junk" { Button("Move to Junk") { mail.bulk(moveTo: "junk", done: "Moved to Junk") } }
            } label: {
                HStack(spacing: 4) { Text("Actions"); Icon("down", size: 10, color: p.fg.alpha(0.6).color, strokeWidth: 2.5) }
            }
            .buttonStyle(PaneButtonStyle(height: 28, fontSize: 12))
            .disabled(mail.picked.isEmpty)
            Button { confirmDelete = true } label: { HStack(spacing: 4) { Icon("trash", size: 12, color: p.fg.color); Text("Delete") } }
                .buttonStyle(PaneButtonStyle(height: 28, fontSize: 12, danger: true))
                .disabled(mail.picked.isEmpty || mail.kind == "trash")
            Button { mail.selecting = false; mail.picked = [] } label: { Icon("x", size: 12, color: p.fg.color) }
                .buttonStyle(PaneButtonStyle(height: 28, padX: 7))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .box(p.red.alpha(0.05).color, border: p.red.alpha(0.3).color, radius: 8)
    }

    private var list: some View {
        let p = theme.palette
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if mail.loading {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8).fill(p.fg.alpha(0.05).color).frame(height: 54)
                    }
                } else if let e = mail.listError {
                    Text(e).font(theme.ui(12)).foregroundStyle(p.fg.alpha(0.6).color).frame(maxWidth: .infinity).padding(.top, 40)
                } else if mail.shown.isEmpty {
                    Text(!mail.query.isEmpty ? "Nothing matches “\(mail.query)”." : mail.filter == "unread" ? "No unread email ☺"
                         : mail.filter == "starred" ? "Nothing starred here." : "No emails ☺")
                        .font(theme.ui(12)).foregroundStyle(p.fg.alpha(0.55).color).frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    ForEach(groups, id: \.day) { g in
                        HStack(spacing: 8) {
                            Text(g.day.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.6).foregroundStyle(p.fg.alpha(0.5).color)
                            Rectangle().fill(p.border.alpha(0.72).color).frame(height: 1)
                        }
                        .padding(.top, 8).padding(.bottom, 2).padding(.horizontal, 2)
                        ForEach(g.items) { MailRowView(row: $0) }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await mail.loadFolders(); await mail.load(keep: true) }
    }

    /// The list by day, the unread first in each day (not in a search).
    private var groups: [(day: String, items: [Mail.Row])] {
        var out: [(day: String, items: [Mail.Row])] = []
        for r in mail.shown {
            let d = MailFormat.day(r.date)
            if out.last?.day == d { out[out.count - 1].items.append(r) } else { out.append((d, [r])) }
        }
        guard mail.query.isEmpty else { return out }
        return out.map { ($0.day, $0.items.filter(\.unread) + $0.items.filter { !$0.unread }) }
    }
}

/// .mail-item: the subject, its marks (attachment, answered, star, unread dot); who and when. Long press: select.
struct MailRowView: View {
    @Environment(ThemeStore.self) private var theme
    let row: Mail.Row
    var mail = MailHost.shared

    var body: some View {
        let p = theme.palette
        let picked = mail.picked.contains(row.uid)
        HStack(alignment: .top, spacing: 8) {
            if mail.selecting {
                Image(systemName: picked ? "checkmark.square.fill" : "square").foregroundStyle((picked ? p.red : p.fg.alpha(0.5)).color)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(row.subject.isEmpty ? "(no subject)" : row.subject)
                        .font(theme.ui(12.5, row.unread ? .bold : .medium)).foregroundStyle(p.fg.color).lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 7) {
                        if row.hasAttachment { Icon("paperclip", size: 12, color: p.fg.alpha(0.55).color) }
                        if row.answered { Icon("reply", size: 13, color: p.red.alpha(0.9).color) }
                        Button { Task { await mail.tag([row.uid], add: row.starred ? [] : ["starred"], remove: row.starred ? ["starred"] : []) } } label: {
                            Icon(def: LocalIcons.named(row.starred ? "star-fill" : "star"), size: 14, color: row.starred ? p.red.color : p.fg.alpha(0.25).color)
                                .frame(width: 20, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(row.starred ? "Unstar" : "Star")
                        if row.unread { UnreadDot() }
                    }
                }
                HStack(spacing: 6) {
                    if mail.mine {
                        Text("to " + (MIME.addresses(row.to).map(\.short).joined(separator: ", ").nilIfEmpty ?? "—"))
                            .font(theme.ui(11, .semibold)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(1)
                    } else {
                        Text(row.from.short.isEmpty ? "(unknown)" : row.from.short).font(theme.ui(11, .semibold))
                            .foregroundStyle(MailFormat.hue(row.from.address)).lineLimit(1)
                    }
                    Text("·").font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.4).color)
                    Text(MailFormat.when(row.date)).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(1).layoutPriority(1)
                }
                if !row.snippet.isEmpty {
                    Text(row.snippet).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.45).color).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(picked ? p.red.alpha(0.04).color : (row.unread ? p.red.alpha(0.03).color : p.bg.alpha(0.5).color),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(picked ? p.red.color : row.unread ? p.red.mix(p.border, 0.5).color : p.border.alpha(0.8).color, lineWidth: picked ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture {
            if mail.selecting {
                if picked { mail.picked.remove(row.uid) } else { mail.picked.insert(row.uid) }
            } else {
                mail.read(row)
            }
        }
        .onLongPressGesture(minimumDuration: 0.5) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            mail.selecting = true
            mail.picked.insert(row.uid)
        }
    }
}

/// .mail-dot: a 6px dot that breathes.
struct UnreadDot: View {
    @Environment(ThemeStore.self) private var theme
    var body: some View {
        let p = theme.palette
        // the breath from the clock, so no animation leaks into the row around it
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            let t = (sin(ctx.date.timeIntervalSinceReferenceDate * .pi / 1.1) + 1) / 2
            Circle().fill(p.red.color).frame(width: 6, height: 6)
                .background(Circle().fill(p.red.alpha(0.22 * t).color).frame(width: 12, height: 12))
        }
        .frame(width: 12, height: 12)
    }
}

enum MailFormat {
    /// The day heading: Today, Yesterday, a weekday, a date, "30 days ago"…
    static func day(_ d: Date?) -> String {
        guard let d else { return "Undated" }
        let cal = Calendar.current
        let diff = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
        if diff <= 0 { return "Today" }
        if diff == 1 { return "Yesterday" }
        if diff < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        if diff >= 365 { let y = diff / 365; return "\(y) year\(y == 1 ? "" : "s") ago" }
        if diff >= 180 { return "6 months ago" }
        if diff >= 30 { return "\(diff / 30 * 30) days ago" }
        return cal.isDate(d, equalTo: Date(), toGranularity: .year) ? d.formatted(.dateTime.month(.wide).day())
            : d.formatted(.dateTime.month(.wide).day().year())
    }

    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        return Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
            ? d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            : d.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())
    }

    /// A sender's color: hsl(hash, 55%, 65%), as mailHue.
    static func hue(_ s: String) -> Color {
        var h = 0
        for ch in s.unicodeScalars { h = (h * 31 + Int(ch.value)) % 360 }
        return Color(hue: Double(h) / 360, saturation: 0.45, brightness: 0.82)
    }

    static func size(_ n: Int) -> String {
        n >= 1_048_576 ? String(format: "%.1f MB", Double(n) / 1_048_576) : "\(max(1, n / 1024)) KB"
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// "Connect your email" / "Email settings": the address, an app password, the servers when they aren't known.
struct MailSetupForm: View {
    @Environment(ThemeStore.self) private var theme
    var mail = MailHost.shared
    @State private var address = Mail.savedConfig?.address ?? ""
    @State private var password = ""
    @State private var imap = Mail.savedConfig?.imapHost ?? ""
    @State private var imapPort = Mail.savedConfig.map { String($0.imapPort) } ?? ""
    @State private var smtp = Mail.savedConfig?.smtpHost ?? ""
    @State private var smtpPort = Mail.savedConfig.map { String($0.smtpPort) } ?? ""
    @State private var user = Mail.savedConfig.map { $0.user == $0.address ? "" : $0.user } ?? ""
    @State private var more = false
    @State private var message = ""
    @State private var failed = false
    @State private var working = false
    @State private var confirmDisconnect = false
    @FocusState private var focus: String?

    var body: some View {
        let p = theme.palette
        let cfg = Mail.config
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Icon("mail", size: 16, color: p.red.color)
                Text(cfg != nil ? "Email settings" : "Connect your email").font(theme.ui(15, .semibold)).foregroundStyle(p.fg.color)
            }
            if let cfg {
                Text("Connected as \(cfg.address) · \(cfg.imapHost) / \(cfg.smtpHost)").font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.6).color)
            }
            Text("nanolocal reads and sends your mail over IMAP and SMTP, straight from this iPhone. For Gmail, iCloud and Yahoo use an **app password** (made in your account’s security settings), not your usual one. The password stays in this iPhone’s Keychain and is never shown again.")
                .font(theme.ui(12)).foregroundStyle(p.fg.alpha(0.75).color).fixedSize(horizontal: false, vertical: true)
            field("Email address", $address, placeholder: "you@example.com", email: true)
                .onChange(of: address) { _, a in
                    if a.contains("@"), (a.split(separator: "@").last ?? "").contains("."), Mail.preset(a) == nil { more = true }
                }
            secure
            DisclosureGroup(isExpanded: $more) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) { field("IMAP server", $imap, placeholder: "imap.example.com"); field("Port", $imapPort, placeholder: "993", number: true).frame(width: 74) }
                    HStack(spacing: 8) { field("SMTP server", $smtp, placeholder: "smtp.example.com"); field("Port", $smtpPort, placeholder: "465 or 587", number: true).frame(width: 90) }
                    field("Username", $user, placeholder: "usually the address")
                }
                .padding(.top, 8)
            } label: {
                Text("Servers").font(theme.ui(12, .medium)).foregroundStyle(p.fg.alpha(0.8).color)
            }
            .tint(p.fg.alpha(0.6).color)
            HStack(spacing: 8) {
                Text(message).font(theme.ui(12)).foregroundStyle((failed ? p.colorError : message == "Connected" ? p.colorSuccess : p.fg.alpha(0.6)).color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if cfg != nil {
                    Button("Disconnect") { confirmDisconnect = true }.buttonStyle(PageButtonStyle(radius: 6, height: 32, fontSize: 13, danger: true))
                }
                Button(cfg != nil ? "Save" : "Connect") { save() }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 32, fontSize: 13, primary: true))
                    .disabled(working)
            }
            if cfg == nil {
                Text("Gmail: myaccount.google.com/apppasswords · iCloud: account.apple.com → App-Specific Passwords")
                    .font(theme.ui(10.5)).foregroundStyle(p.fg.alpha(0.45).color)
            }
        }
        .padding(14)
        .box(p.bg.color, border: p.border.color, radius: 10)
        .confirmationDialog("Disconnect \(cfg?.address ?? "email")? The password is removed from this iPhone.", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Mail.disconnect()
                mail.setUp = false
                mail.folders = []
                mail.rows = []
                mail.loaded = false
                mail.unread = nil
                address = ""; imap = ""; smtp = ""; imapPort = ""; smtpPort = ""; user = ""
                message = ""
            }
        }
    }

    private var secure: some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            Text("Password").font(theme.ui(11.5, .medium)).foregroundStyle(p.fg.alpha(0.7).color)
            SecureField("", text: $password, prompt: Text(Mail.config != nil ? "leave empty to keep the one you gave" : "app password").foregroundColor(p.faint.color))
                .focused($focus, equals: "password")
                .textContentType(.password)
                .font(theme.ui(13)).foregroundStyle(p.fg.color)
                .padding(.horizontal, 10).frame(height: 36)
                .box(p.panel.color, border: p.border.color, radius: 8)
                .contentShape(Rectangle())
                .onTapGesture { focus = "password" }
                .onSubmit(save)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, placeholder: String, email: Bool = false, number: Bool = false) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(theme.ui(11.5, .medium)).foregroundStyle(p.fg.alpha(0.7).color)
            TextField("", text: text, prompt: Text(placeholder).foregroundColor(p.faint.color))
                .focused($focus, equals: label + placeholder)
                .keyboardType(email ? .emailAddress : number ? .numbersAndPunctuation : .URL)
                .textContentType(email ? .username : nil)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .font(theme.ui(13)).foregroundStyle(p.fg.color)
                .padding(.horizontal, 10).frame(height: 36)
                .box(p.panel.color, border: p.border.color, radius: 8)
                .contentShape(Rectangle())
                .onTapGesture { focus = label + placeholder }
        }
    }

    private func save() {
        guard address.contains("@") else { failed = true; message = "Give your email address"; return }
        working = true
        failed = false
        message = "Logging in…"
        Task {
            do {
                _ = try await Mail.setUp(address: address, password: password, imapHost: imap, imapPort: imapPort,
                                         smtpHost: smtp, smtpPort: smtpPort, user: user)
                message = "Connected"
                password = ""
                mail.setUp = true
                mail.showSetup = false
                mail.folders = []
                mail.folder = "INBOX"
                mail.kind = "inbox"
                mail.loaded = false
                if mail.open { mail.openPane() }
                await mail.unreadCheck()
            } catch {
                failed = true
                message = error.localizedDescription
            }
            working = false
        }
    }
}
