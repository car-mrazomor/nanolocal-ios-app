import SwiftUI
import WebKit
import QuickLook

/// One message, read (the page's .mail-reader): the subject, who it's from (details: To, Cc, date), the actions
/// (AI reply, Reply, Reply all, Forward, More; for a draft: Send, Edit, Delete), the attachments, and the text with
/// earlier messages and the signature folded away (an HTML-only email in a page that runs nothing and loads nothing).
struct MailReader: View {
    @Environment(ThemeStore.self) private var theme
    let reading: MailHost.Reading
    var mail = MailHost.shared
    @State private var details = false
    @State private var aiOpen = false
    @State private var aiHint = ""
    @State private var confirm: Confirm?
    @State private var opening: Int?
    @State private var preview: URL?

    enum Confirm: Identifiable { case sendDraft, deleteDraft
        var id: Int { self == .sendDraft ? 0 : 1 }
    }

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                let row = mail.rows.first { $0.uid == reading.uid } ?? reading.row
                HStack(alignment: .top, spacing: 8) {
                    Text((reading.message?.subject ?? row?.subject ?? "").nilIfEmpty ?? "(no subject)")
                        .font(theme.ui(16, .semibold)).foregroundStyle(p.fg.color).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let row {
                        Button { Task { await mail.tag([row.uid], add: row.starred ? [] : ["starred"], remove: row.starred ? ["starred"] : []) } } label: {
                            Icon(def: LocalIcons.named(row.starred ? "star-fill" : "star"), size: 16, color: row.starred ? p.red.color : p.fg.alpha(0.3).color)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let m = reading.message {
                    message(m)
                } else if let e = reading.error {
                    Text(e).font(theme.ui(12)).foregroundStyle(p.colorError.color)
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Opening…").font(theme.ui(12)).foregroundStyle(p.fg.alpha(0.6).color) }
                        .padding(.top, 20).frame(maxWidth: .infinity)
                }
            }
            .padding(12)
        }
        .scrollDismissesKeyboard(.interactively)
        .quickLookPreview($preview)
        .confirmationDialog(confirm == .sendDraft ? "Send this email to \(reading.message?.to.map(\.display).joined(separator: ", ") ?? "")?" : "Delete this draft?",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if confirm == .sendDraft { Button("Send") { sendDraft() } }
            if confirm == .deleteDraft { Button("Delete", role: .destructive) { dropDraft() } }
        }
    }

    @ViewBuilder
    private func message(_ m: Mail.Message) -> some View {
        let p = theme.palette
        let draft = m.draft || mail.kind == "drafts"
        let many = m.to.count + m.cc.count > 1
        // who: From (To for a draft), and the details
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(draft ? "To" : "From").font(theme.ui(11.5, .bold)).foregroundStyle(p.fg.alpha(0.6).color)
                ForEach(Array((draft ? m.to : Array(m.from.prefix(1))).enumerated()), id: \.offset) { _, a in chip(a) }
                Button { withAnimation(.easeOut(duration: 0.15)) { details.toggle() } } label: {
                    HStack(spacing: 3) { Text("details"); Image(systemName: details ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold)) }
                }
                .font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.5).color).buttonStyle(.plain)
            }
            if details {
                ForEach(Array((draft ? [("Cc", m.cc), ("From", m.from)] : [("To", m.to), ("Cc", m.cc)]).filter { !$0.1.isEmpty }.enumerated()), id: \.offset) { _, line in
                    FlowRow(spacing: 5) {
                        Text(line.0).font(theme.ui(11.5, .bold)).foregroundStyle(p.fg.alpha(0.6).color)
                        ForEach(Array(line.1.enumerated()), id: \.offset) { _, a in chip(a) }
                    }
                }
                HStack(spacing: 6) {
                    Text("Date").font(theme.ui(11.5, .bold)).foregroundStyle(p.fg.alpha(0.6).color)
                    Text(m.date.map { $0.formatted(date: .complete, time: .shortened) } ?? m.dateText).font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.75).color)
                }
            }
        }
        // the actions
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if draft {
                    Button { confirm = .sendDraft } label: { HStack(spacing: 4) { Icon("send", size: 12, color: .white); Text("Send") } }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 12, primary: true))
                    act("pencil", "Edit") {
                        Task {
                            // its files come along (the old copy goes to Trash when the new one is saved or sent)
                            var files: [URL] = []
                            do {
                                if !m.attachments.isEmpty { files = try await Mail.attachments(folder: m.folder, uid: m.uid) }
                            } catch {
                                mail.toast("Can't get its attachments: " + error.localizedDescription, .error)
                                return
                            }
                            mail.write(.init(title: "Draft", to: m.to.map(\.display).joined(separator: ", "), cc: m.cc.map(\.display).joined(separator: ", "),
                                             subject: m.subject, body: m.text, draft: (m.uid, m.folder), attachments: files))
                        }
                    }
                    act("trash", "Delete") { confirm = .deleteDraft }
                } else {
                    act("spark", "AI reply", on: aiOpen) { withAnimation(.easeOut(duration: 0.15)) { aiOpen.toggle() } }
                    act("reply", "Reply") { mail.write(mail.replyOf(m, "reply")) }
                    if many { act("reply-all", "Reply all") { mail.write(mail.replyOf(m, "all")) } }
                    act("forward", "Forward") {
                        Task {
                            // its files go with it (each can be taken off in the email)
                            var c = mail.replyOf(m, "forward")
                            do {
                                if !m.attachments.isEmpty { c.attachments = try await Mail.attachments(folder: m.folder, uid: m.uid) }
                            } catch {
                                c.note = "Its attachments couldn't be fetched, so they aren't forwarded."
                            }
                            mail.write(c)
                        }
                    }
                    Menu { more(m) } label: { HStack(spacing: 4) { Icon("more", size: 13, color: p.fg.color); Text("More") } }
                        .buttonStyle(PaneButtonStyle(height: 30, fontSize: 12))
                }
            }
        }
        if aiOpen {
            HStack(spacing: 6) {
                TextField("", text: $aiHint, prompt: Text("What should it say? (optional)").foregroundColor(p.faint.color))
                    .font(theme.ui(12)).foregroundStyle(p.fg.color).submitLabel(.go).onSubmit { aiReply(m) }
                    .padding(.horizontal, 10).frame(height: 32).box(p.bg.color, border: p.border.color, radius: 6)
                Button("Write") { aiReply(m) }.buttonStyle(PageButtonStyle(radius: 6, height: 32, fontSize: 12, primary: true))
            }
            Text("The model reads the email and writes the reply; it shows in the chat for you to send.")
                .font(theme.ui(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
        }
        // the attachments
        if !m.attachments.isEmpty {
            FlowRow(spacing: 6) {
                ForEach(m.attachments) { a in
                    Button { open(m, a) } label: {
                        HStack(spacing: 5) {
                            if opening == a.n { ProgressView().controlSize(.mini) } else { Icon("paperclip", size: 12, color: p.red.color) }
                            Text(a.name).lineLimit(1)
                            Text(MailFormat.size(a.size)).foregroundStyle(p.fg.alpha(0.5).color)
                        }
                        .font(theme.ui(11.5))
                    }
                    .buttonStyle(PaneButtonStyle(height: 28, fontSize: 11.5))
                }
            }
        }
        Rectangle().fill(p.border.color).frame(height: 1)
        // the message
        if !m.html.isEmpty {
            MailHTMLView(html: m.html)
        } else {
            MailTextBody(text: m.text)
        }
    }

    @ViewBuilder
    private func more(_ m: Mail.Message) -> some View {
        let row = mail.rows.first { $0.uid == m.uid }
        Button { Task { await mail.tag([m.uid], remove: ["read"]); mail.back() } } label: { Label("Mark as unread", systemImage: "envelope.badge") }
        Button { Task { await mail.tag([m.uid], add: row?.starred == true ? [] : ["starred"], remove: row?.starred == true ? ["starred"] : []) } } label: {
            Label(row?.starred == true ? "Unstar" : "Star", systemImage: "star")
        }
        Button {
            mail.ask("Read the email “\(m.subject.isEmpty ? "(no subject)" : m.subject)” (uid \(m.uid) in \(m.folder)) with email_read and ", false)
            mail.close()
        } label: { Label("Ask the model about it", systemImage: "bubble.left") }
        Divider()
        if mail.kind != "archive" && mail.kind != "all" { Button { move("archive", "Archived") } label: { Label("Archive", systemImage: "archivebox") } }
        if mail.kind != "inbox" { Button { move("inbox", "Moved to Inbox") } label: { Label("Move to Inbox", systemImage: "tray") } }
        if mail.kind != "junk" { Button { move("junk", "Moved to Junk") } label: { Label("Move to Junk", systemImage: "xmark.bin") } }
        if mail.kind != "trash" { Button(role: .destructive) { move("trash", "Moved to Trash") } label: { Label("Move to Trash", systemImage: "trash") } }
    }

    private func move(_ to: String, _ done: String) {
        let uid = reading.uid
        Task { if await mail.tag([uid], moveTo: to) { mail.toast(done, .success); mail.back() } }
    }

    private func chip(_ a: MIME.Address) -> some View {
        let p = theme.palette
        return Menu {
            Text(a.display)
            Button { UIPasteboard.general.string = a.address; mail.toast("Copied", .success) } label: { Label("Copy address", systemImage: "doc.on.doc") }
            Button { mail.write(.init(to: a.display)) } label: { Label("Write to \(a.short)", systemImage: "square.and.pencil") }
        } label: {
            Text(a.short).font(theme.ui(11.5)).foregroundStyle(p.fg.color).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(p.fg.alpha(0.07).color, in: Capsule())
        }
    }

    private func act(_ icon: String, _ label: String, on: Bool = false, _ run: @escaping () -> Void) -> some View {
        let p = theme.palette
        return Button(action: run) { HStack(spacing: 4) { Icon(icon, size: 13, color: (on ? p.red : p.fg).color); Text(label) } }
            .buttonStyle(PaneButtonStyle(height: 30, fontSize: 12, on: on))
    }

    private func aiReply(_ m: Mail.Message) {
        let hint = aiHint.trimmingCharacters(in: .whitespaces)
        let from = m.from.map(\.display).joined(separator: ", ")
        mail.ask("Write a reply to the email “\(m.subject.isEmpty ? "(no subject)" : m.subject)” from \(from) (uid \(m.uid) in \(m.folder)): read it first with email_read"
                 + (hint.isEmpty ? "" : ", and say this: " + hint)
                 + ". Then give it to me with email_send (reply_to_uid \(m.uid), reply_folder \"\(m.folder)\"), so I can read it before it goes.", true)
        aiHint = ""
        aiOpen = false
    }

    private func open(_ m: Mail.Message, _ a: Mail.Attachment) {
        opening = a.n
        Task {
            do { preview = try await Mail.attachment(folder: m.folder, uid: m.uid, n: a.n) }
            catch { mail.toast("Can't open it: " + error.localizedDescription, .error) }
            opening = nil
        }
    }

    private func sendDraft() {
        guard let m = reading.message else { return }
        Task {
            let to = m.to.map(\.display).joined(separator: ", ")
            guard !to.isEmpty else { mail.toast("It has no recipient: Edit it first", .warning); return }
            do {
                // its files go too (else they'd be lost with the draft in Trash)
                let files = m.attachments.isEmpty ? [] : try await Mail.attachments(folder: m.folder, uid: m.uid)
                try await Mail.send(Mail.Draft(to: to, cc: m.cc.map(\.display).joined(separator: ", "), subject: m.subject, body: m.text,
                                               attachments: files))
                mail.toast("Email sent", .success)
                try? await Mail.tag([m.uid], folder: m.folder, moveTo: "trash")
                mail.back()
                await mail.loadFolders()
                await mail.load(keep: true)
            } catch { mail.toast("Not sent: " + error.localizedDescription, .error) }
        }
    }

    private func dropDraft() {
        guard let m = reading.message else { return }
        Task {
            if await mail.tag([m.uid], moveTo: "trash") { mail.toast("Draft deleted", .success); mail.back() }
        }
    }
}

/// .mr-body.text: the text with links; earlier messages in the thread and the signature folded ("Earlier in the
/// thread", "Signature").
struct MailTextBody: View {
    @Environment(ThemeStore.self) private var theme
    let text: String
    @State private var foldOpen = false

    var body: some View {
        let p = theme.palette
        let (main, rest, label) = Self.split(text)
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.linked(main)).font(theme.ui(13.5)).foregroundStyle(p.fg.color).tint(p.red.color)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let rest {
                Button { withAnimation(.easeOut(duration: 0.15)) { foldOpen.toggle() } } label: {
                    HStack(spacing: 4) { Image(systemName: foldOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)); Text(label) }
                }
                .font(theme.ui(11.5)).foregroundStyle(p.fg.alpha(0.55).color).buttonStyle(.plain)
                if foldOpen {
                    Text(Self.linked(rest)).font(theme.ui(12.5)).foregroundStyle(p.fg.alpha(0.65).color).tint(p.red.color)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Where the earlier messages (or the signature) start, as mailTextBody finds it.
    static func split(_ text: String) -> (String, String?, String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var cut: Int?
        for (i, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.range(of: #"^On .{4,200}wrote:\s*$"#, options: .regularExpression) != nil
                || t.range(of: #"^-{2,}\s*(Original|Forwarded) Message"#, options: [.regularExpression, .caseInsensitive]) != nil
                || (i > 0 && t.range(of: #"^(From|Von|De):\s.+"#, options: .regularExpression) != nil
                    && lines[i - 1].range(of: #"^_{5,}|^-{5,}"#, options: .regularExpression) != nil)
                || (l.hasPrefix(">") && lines[i...].allSatisfy { $0.hasPrefix(">") || $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                cut = i
                break
            }
        }
        if let sig = lines.firstIndex(of: "-- "), cut == nil || sig < cut! { cut = sig }
        guard let c = cut, c > 0 else { return (text.trimmingCharacters(in: .whitespacesAndNewlines), nil, "") }
        return (lines[..<c].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                lines[c...].joined(separator: "\n"), lines[c] == "-- " ? "Signature" : "Earlier in the thread")
    }

    static func linked(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        guard let re = try? NSRegularExpression(pattern: #"\bhttps?://[^\s<>"')\]]+"#) else { return a }
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), let ar = Range(r, in: a), let url = URL(string: String(s[r])) else { continue }
            a[ar].link = url
            a[ar].underlineStyle = .single
        }
        return a
    }
}

/// An HTML-only email: nothing in it runs, nothing is loaded from elsewhere (pictures from other sites can tell the
/// sender you opened it), links open in Safari. On white, as mail is written for.
struct MailHTMLView: View {
    let html: String
    @State private var height: CGFloat = 200

    var body: some View {
        WebBox(html: Self.clean(html), height: $height)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    static func clean(_ html: String) -> String {
        var s = html
        for tag in ["script", "iframe", "object", "embed", "form", "style[^>]*>\\s*@import"] {
            s = s.replacingOccurrences(of: "<\(tag)\\b[\\s\\S]*?</\(tag.split(separator: "[").first ?? "")>", with: "", options: [.regularExpression, .caseInsensitive])
        }
        // pictures from other sites: their alt text instead
        s = s.replacingOccurrences(of: #"<img\b[^>]*\bsrc\s*=\s*["']?https?:[^>]*>"#, with: "<span class=\"nl-blocked\">[picture]</span>",
                                   options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"\son\w+\s*=\s*("[^"]*"|'[^']*')"#, with: "", options: [.regularExpression, .caseInsensitive])
        let head = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>body{margin:12px;font:15px -apple-system,sans-serif;color:#222;background:#fff;word-wrap:break-word}img{max-width:100%;height:auto}table{max-width:100%}.nl-blocked{color:#888;font-size:12px;border:1px dashed #ccc;padding:1px 4px;border-radius:4px}</style>"
        return "<!doctype html><html><head>" + head + "</head><body>" + s + "</body></html>"
    }

    struct WebBox: UIViewRepresentable {
        let html: String
        @Binding var height: CGFloat

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.websiteDataStore = .nonPersistent()
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = context.coordinator
            web.scrollView.isScrollEnabled = false
            web.isOpaque = false
            web.backgroundColor = .white
            // nothing from the network: only what's in the email
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "nanolocal.mail.noremote",
                encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#) { list, _ in
                if let list { web.configuration.userContentController.add(list) }
                web.loadHTMLString(html, baseURL: nil)
            }
            return web
        }

        func updateUIView(_ web: WKWebView, context: Context) {}

        final class Coordinator: NSObject, WKNavigationDelegate {
            let parent: WebBox
            init(_ p: WebBox) { parent = p }

            func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
                if action.navigationType == .linkActivated, let url = action.request.url {
                    UIApplication.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(action.request.url?.scheme == "about" || action.navigationType == .other ? .allow : .cancel)
            }

            func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
                web.evaluateJavaScript("document.documentElement.scrollHeight") { h, _ in
                    if let h = h as? CGFloat { DispatchQueue.main.async { self.parent.height = max(60, h) } }
                }
            }
        }
    }
}
