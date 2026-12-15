import SwiftUI

/// Writing one (the page's #mcWin): To, Cc, Subject, the text; Send, or Save draft; closing asks first when
/// something was written.
struct MailComposeWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State var c: MailHost.Compose
    var mail = MailHost.shared
    @State private var showCc = false
    @State private var working = false
    @State private var confirmClose = false
    @State private var confirmAttach = false
    @State private var shown = false
    private let start: String
    @FocusState private var focus: Field?
    enum Field { case to, cc, subject, body }

    init(_ c: MailHost.Compose) {
        _c = State(initialValue: c)
        start = c.to + c.cc + c.subject + c.body
        _showCc = State(initialValue: !c.cc.isEmpty)
    }

    var body: some View {
        let p = theme.palette
        ZStack(alignment: .top) {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { close() }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Icon("pencil", size: 14, color: p.red.color)
                    Text(c.title).font(theme.ui(14, .semibold)).foregroundStyle(p.red.color)
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                    Button { close() } label: { Icon("x", size: 14, color: p.fg.alpha(0.6).color).frame(width: 28, height: 28) }
                        .buttonStyle(.plain).accessibilityLabel("Close")
                }
                line("To", $c.to, .to, trailing: showCc ? nil : AnyView(Button("Cc") { showCc = true; focus = .cc }
                    .font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.6).color).buttonStyle(.plain)))
                if showCc { line("Cc", $c.cc, .cc) }
                line("Subject", $c.subject, .subject, address: false)
                if !c.note.isEmpty {
                    Text(c.note).font(theme.ui(11)).foregroundStyle(p.colorWarning.color)
                }
                attachments
                TextEditor(text: $c.body)
                    .focused($focus, equals: .body)
                    .font(theme.ui(14)).foregroundStyle(p.fg.color)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 180, maxHeight: .infinity)
                    .box(p.panel.color, border: p.border.color, radius: 8)
                HStack(spacing: 8) {
                    Button("Save draft") { go(send: false) }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 34, fontSize: 13)).disabled(working)
                    Spacer()
                    Button { go(send: true) } label: { HStack(spacing: 5) { Icon("send", size: 13, color: .white); Text("Send") } }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 34, fontSize: 13, primary: true)).disabled(working)
                }
            }
            .padding(12)
            .background { PanelBackground(fill: p.bg, radius: 10) }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.border.color))
            .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 8)
            .scaleEffect(shown ? 1 : 0.97).opacity(shown ? 1 : 0)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) { shown = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focus = c.to.isEmpty ? .to : .body }
        }
        .confirmationDialog("Close this email? What you wrote isn't saved.", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Save draft") { go(send: false) }
            Button("Discard", role: .destructive) { withAnimation(.easeOut(duration: 0.18)) { mail.compose = nil } }
            Button("Keep writing", role: .cancel) {}
        }
        .confirmationDialog("It mentions an attachment, but nothing is attached. Send it anyway?", isPresented: $confirmAttach, titleVisibility: .visible) {
            Button("Send") { go(send: true, checked: true) }
        }
    }

    /// The files that go with it (each can be taken off), and Attach: one of the model's files.
    private var attachments: some View {
        let p = theme.palette
        let others = AgentFiles.all().filter { f in !c.attachments.contains { $0.standardizedFileURL == f.url.standardizedFileURL } }
        return FlowRow(spacing: 6) {
            ForEach(c.attachments, id: \.self) { u in
                HStack(spacing: 5) {
                    Icon("paperclip", size: 11, color: p.red.color)
                    Text(u.lastPathComponent).font(theme.ui(11.5)).foregroundStyle(p.fg.color).lineLimit(1).truncationMode(.middle)
                    Text(AgentFiles.size(FileKind.size(u))).font(theme.ui(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                    Button { c.attachments.removeAll { $0 == u } } label: { Icon("x", size: 10, color: p.fg.alpha(0.6).color).frame(width: 18, height: 18) }
                        .buttonStyle(.plain).accessibilityLabel("Remove \(u.lastPathComponent)")
                }
                .padding(.leading, 8).padding(.trailing, 3).frame(height: 26)
                .box(p.panel.color, border: p.border.color, radius: 6)
            }
            if !others.isEmpty {
                Menu {
                    ForEach(others.prefix(40)) { f in
                        Button { c.attachments.append(f.url) } label: { Text(f.name + "  ·  " + AgentFiles.size(f.size)) }
                    }
                } label: {
                    HStack(spacing: 4) { Icon("paperclip", size: 11, color: p.fg.alpha(0.7).color); Text("Attach a file") }
                        .font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.7).color)
                        .padding(.horizontal, 8).frame(height: 26)
                        .box(.clear, border: p.border.color, radius: 6)
                }
            }
        }
    }

    private func line(_ label: String, _ text: Binding<String>, _ f: Field, address: Bool = true, trailing: AnyView? = nil) -> some View {
        let p = theme.palette
        return HStack(spacing: 8) {
            Text(label).font(theme.ui(12, .medium)).foregroundStyle(p.fg.alpha(0.55).color).frame(width: 52, alignment: .leading)
            TextField("", text: text)
                .focused($focus, equals: f)
                .keyboardType(address ? .emailAddress : .default)
                .textInputAutocapitalization(address ? .never : .sentences)
                .autocorrectionDisabled(address)
                .font(theme.ui(13.5)).foregroundStyle(p.fg.color)
            if let trailing { trailing }
        }
        .padding(.horizontal, 10).frame(height: 36)
        .box(p.panel.color, border: p.border.color, radius: 8)
    }

    private func close() {
        let dirty = c.to + c.cc + c.subject + c.body != start
        if dirty && !c.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { confirmClose = true; return }
        withAnimation(.easeOut(duration: 0.18)) { mail.compose = nil }
    }

    private func go(send: Bool, checked: Bool = false) {
        guard !c.to.trimmingCharacters(in: .whitespaces).isEmpty else { mail.toast("Who is it to?", .warning); focus = .to; return }
        guard !c.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { mail.toast("The email is empty", .warning); focus = .body; return }
        let mine = c.body.components(separatedBy: "\n\nOn ").first?.components(separatedBy: "\n---------- Forwarded").first ?? c.body
        if send, !checked, c.attachments.isEmpty, mine.range(of: #"\battach(ed|ment)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            confirmAttach = true
            return
        }
        working = true
        Task {
            _ = await mail.finish(c, send: send)
            working = false
        }
    }
}

/// The model's email in the chat: email_send waits here for you (Send, Edit, Save as draft, Discard); email_draft
/// is saved already (Edit & send). As the page's .mail-card.
struct MailChatCard: View {
    @Environment(ThemeStore.self) private var theme
    let step: ChatMessage
    let maxWidth: CGFloat
    @State private var state = ""
    @State private var sending = false

    private var args: [String: Any] {
        (step.args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    }
    private var staged: Bool { step.tool == "email_send" }
    private var key: String { MailCardState.key(args) }

    static func wanted(_ s: ChatMessage) -> Bool {
        (s.tool == "email_send" || s.tool == "email_draft") && !s.running && s.summary != "Error" && !s.args.isEmpty
    }

    var body: some View {
        let p = theme.palette
        let a = args
        let to = "\(a["to"] ?? "")", cc = a["cc"] as? String ?? "", subject = a["subject"] as? String ?? ""
        let text = a["body"] as? String ?? ""
        let reply = (a["reply_to_uid"]).flatMap { Int("\($0)") }
        let files = MailTools.attachmentURLs(a)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Icon("mail", size: 14, color: p.red.color)
                Text(!staged ? "Draft saved in Drafts" : state == "sent" ? "Email sent" : state == "discarded" ? "Email discarded" : "Email ready to send")
                    .font(theme.ui(13, .semibold)).foregroundStyle(p.fg.color)
                Spacer()
                Text(state == "sent" ? "✓ sent" : staged && state.isEmpty ? "waiting for you" : "")
                    .font(theme.ui(10.5)).foregroundStyle((state == "sent" ? p.colorSuccess : p.red).color)
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach([("To", to), ("Cc", cc), ("Subject", subject.isEmpty ? (reply != nil ? "(a reply: Re: …)" : "(no subject)") : subject)].filter { !$0.1.isEmpty }, id: \.0) { k, v in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(k).font(theme.ui(11, .semibold)).foregroundStyle(p.fg.alpha(0.5).color).frame(width: 50, alignment: .leading)
                        Text(v).font(theme.ui(12)).foregroundStyle(p.fg.color).lineLimit(2)
                    }
                }
            }
            Text(text).font(theme.ui(12.5)).foregroundStyle(p.fg.alpha(state == "discarded" ? 0.4 : 0.85).color)
                .lineLimit(state.isEmpty ? 14 : 3).fixedSize(horizontal: false, vertical: true)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .box(p.panel.color, border: p.border.alpha(0.7).color, radius: 6)
            if !files.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(files, id: \.self) { u in
                        HStack(spacing: 5) {
                            Icon("paperclip", size: 11, color: p.red.color)
                            Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(AgentFiles.size(FileKind.size(u))).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        .font(theme.ui(11.5)).foregroundStyle(p.fg.color)
                        .padding(.horizontal, 8).frame(height: 26)
                        .box(p.panel.color, border: p.border.color, radius: 6)
                    }
                }
            }
            FlowRow(spacing: 6) { buttons(to: to, cc: cc, subject: subject, text: text, reply: reply, files: files) }
        }
        .padding(10)
        .frame(maxWidth: min(maxWidth, 520), alignment: .leading)
        .box(p.bg.color, border: (state == "sent" ? p.colorSuccess.alpha(0.5) : p.red.alpha(state.isEmpty && staged ? 0.45 : 0.2)).color, radius: 10)
        .opacity(state == "discarded" ? 0.7 : 1)
        .padding(.leading, 16).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { state = MailCardState.get(key) }
        .onReceive(NotificationCenter.default.publisher(for: .mailCardChanged)) { n in
            if n.object as? String == key { state = MailCardState.get(key) }
        }
    }

    @ViewBuilder
    private func buttons(to: String, cc: String, subject: String, text: String, reply: Int?, files: [URL]) -> some View {
        let p = theme.palette
        let replyTo = reply.map { ($0, MailHost.shared.folderNamed(args["reply_folder"] as? String)) }
        let edit = {
            MailHost.shared.write(.init(title: reply != nil ? "Reply" : "New email", to: to, cc: cc, subject: subject, body: text,
                                        replyTo: replyTo, cardKey: staged ? key : nil, attachments: files))
        }
        if !staged {
            Button { edit() } label: { HStack(spacing: 4) { Icon("pencil", size: 12, color: .white); Text("Edit & send") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12, primary: true))
        } else if state == "sent" {
            Button("Open Sent") { MailHost.shared.openPane(folder: MailHost.shared.folders.first { $0.kind == "sent" }?.name) }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
        } else if state == "discarded" {
            Button { MailCardState.set(key, "") } label: { HStack(spacing: 4) { Icon("undo", size: 12, color: p.fg.color); Text("Bring it back") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
        } else {
            Button {
                sending = true
                Task {
                    do {
                        try await Mail.send(Mail.Draft(to: to, cc: cc, subject: subject, body: text, replyTo: replyTo, attachments: files))
                        MailHost.shared.toast("Email sent", .success)
                        MailCardState.set(key, "sent")
                    } catch { MailHost.shared.toast("Not sent: " + error.localizedDescription, .error) }
                    sending = false
                }
            } label: { HStack(spacing: 4) { Icon("send", size: 12, color: .white); Text(sending ? "Sending…" : "Send") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12, primary: true)).disabled(sending)
            Button { edit() } label: { HStack(spacing: 4) { Icon("pencil", size: 12, color: p.fg.color); Text("Edit") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
            Button {
                Task {
                    do {
                        try await Mail.saveDraft(Mail.Draft(to: to, cc: cc, subject: subject, body: text, replyTo: replyTo, attachments: files))
                        MailHost.shared.toast("Draft saved in Drafts", .success)
                        MailCardState.set(key, "discarded")
                    } catch { MailHost.shared.toast("Not saved: " + error.localizedDescription, .error) }
                }
            } label: { HStack(spacing: 4) { Icon("file", size: 12, color: p.fg.color); Text("Save as draft") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
            Button { MailCardState.set(key, "discarded") } label: { HStack(spacing: 4) { Icon("trash", size: 12, color: p.fg.color); Text("Discard") } }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12))
        }
    }
}

/// Under a tool thread: the model's emails as cards, and "Open this email" for one it read.
struct MailStepExtras: View {
    @Environment(ThemeStore.self) private var theme
    let steps: [ChatMessage]
    let maxWidth: CGFloat

    var body: some View {
        let p = theme.palette
        ForEach(steps.filter(MailChatCard.wanted)) { MailChatCard(step: $0, maxWidth: maxWidth) }
        let reads = steps.filter { $0.tool == "email_read" && !$0.running && $0.summary != "Error" }
        ForEach(reads) { s in
            let a = (s.args.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            if let uid = a["uid"].flatMap({ Int("\($0)") }) {
                Button {
                    let mh = MailHost.shared
                    mh.openPane(folder: mh.folderNamed(a["folder"] as? String), uid: uid)
                } label: { HStack(spacing: 5) { Icon("mail", size: 12, color: p.red.color); Text("Open this email") } }
                    .buttonStyle(PaneButtonStyle(height: 28, fontSize: 11.5))
                    .padding(.leading, 16).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
