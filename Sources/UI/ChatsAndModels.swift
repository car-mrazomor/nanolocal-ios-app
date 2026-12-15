import SwiftUI

// MARK: - Chats

/// The saved chats, newest first, as nanocode's sidebar lists them: the title, then the model and when. Tap one to
/// go on with it; the trash deletes it.
struct ChatsList: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject var chat: ChatSession
    @ObservedObject var store = ChatStore.shared
    let close: () -> Void
    @State private var query = ""

    var body: some View {
        let p = theme.palette
        let shown = store.chats.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.messages.contains { $0.text.localizedCaseInsensitiveContains(query) } }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Icon("search", size: 13, color: p.fg.alpha(0.45).color)
                    TextField("", text: $query, prompt: Text("Search chats").foregroundStyle(p.fg.alpha(0.35).color))
                        .font(theme.font(13)).foregroundStyle(p.fg.color).tint(p.red.color)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .box(p.inputBg.color, border: p.inputBorder.color, radius: 8)
                Button { chat.newChat(); close() } label: {
                    HStack(spacing: 5) { Icon("plus", size: 13, color: p.fg.color); Text("New") }
                }
                .buttonStyle(PageButtonStyle(radius: 8, height: 32, fontSize: 13))
                .disabled(chat.phase == .generating)
            }
            if shown.isEmpty {
                Text(store.chats.isEmpty ? "No chats yet. Every chat is saved here, on this iPhone." : "No chat matches.")
                    .font(theme.font(12.5)).foregroundStyle(p.fg.alpha(0.5).color)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { c in row(c) }
                    }
                }
                .frame(height: min(520, CGFloat(shown.count) * 54))
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 6)
    }

    private func row(_ c: SavedChat) -> some View {
        let p = theme.palette
        let current = c.id == chat.chatID
        return HStack(spacing: 8) {
            Button {
                chat.open(c)
                close()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.title).font(theme.font(13.5, current ? .semibold : .regular)).foregroundStyle(p.fg.color).lineLimit(1)
                    Text("\(c.model) · \(c.updated.formatted(.relative(presentation: .named)))")
                        .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chat.phase == .generating || chat.phase == .loading)
            Button {
                store.delete(c.id)
                chat.forget(c.id)
            } label: { Icon("trash", size: 13, color: p.fg.alpha(0.45).color).frame(width: 30, height: 30) }
            .buttonStyle(HoverTint(radius: 6))
        }
        .padding(.leading, 10).padding(.vertical, 6)
        .background(current ? p.red.alpha(0.1).color : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) { if current { Rectangle().fill(p.red.color).frame(width: 2) } }
    }
}

// MARK: - Models from Hugging Face

/// The GGUF part of the Models sheet: the models on this iPhone, the downloads, and the way to find more.
struct GGUFSection: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads = GGUFDownloads.shared
    let done: () -> Void
    @State private var confirmDelete: GGUFModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FROM HUGGING FACE").font(TFTheme.font(11, .semibold)).foregroundStyle(TFTheme.textMuted).padding(.top, 8)
            ForEach(chat.ggufModels) { m in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.displayName).font(TFTheme.font(15, .semibold)).foregroundStyle(TFTheme.text)
                        Text(m.subtitle + (m.repo.map { " · " + $0 } ?? "")).font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted).lineLimit(2)
                    }
                    Spacer()
                    if chat.gguf == m {
                        Text("In use").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.success)
                    } else {
                        Button("Use") { chat.switchModel(to: m); done() }
                            .buttonStyle(.borderedProminent).tint(TFTheme.deepMagenta).controlSize(.small)
                            .disabled(chat.phase == .generating || chat.phase == .loading)
                    }
                    Button { confirmDelete = m } label: { Image(systemName: "trash").foregroundStyle(TFTheme.textDim) }
                        .buttonStyle(.plain)
                }
                .padding(14)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(chat.gguf == m ? TFTheme.magenta : TFTheme.border, lineWidth: 1))
            }
            ForEach(downloads.active, id: \.folder) { m in
                DownloadRow(manifest: m, downloads: downloads)
            }
            NavigationLink {
                HFSearchView(chat: chat, done: done)
            } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text(chat.ggufModels.isEmpty ? "Find a model on Hugging Face" : "Find more on Hugging Face")
                        .font(TFTheme.font(15, .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.textDim)
                }
                .foregroundStyle(TFTheme.text)
                .padding(14)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Text("Any GGUF model runs here with llama.cpp: Qwen3.5, Gemma, Llama, Phi, abliterated versions… A .gguf file copied into the app's Documents with a cable is found too.")
                .font(TFTheme.font(12)).foregroundStyle(TFTheme.textMuted)
        }
        .confirmationDialog("Delete \(confirmDelete?.displayName ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Delete \(confirmDelete.map { ByteCount.short($0.bytes) } ?? "")", role: .destructive) {
                if let m = confirmDelete {
                    try? GGUFLibrary.delete(m)
                    chat.refreshModels()
                }
                confirmDelete = nil
            }
        }
    }
}

/// One download: what, how far, how fast; pause, go on, or stop and throw it away.
struct DownloadRow: View {
    let manifest: ModelManifest
    @ObservedObject var downloads: GGUFDownloads

    var body: some View {
        let s = downloads.snapshot(manifest.folder) ?? ModelDownloader.Snapshot()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(manifest.name).font(TFTheme.font(14, .semibold)).foregroundStyle(TFTheme.text).lineLimit(1)
                Spacer()
                Text(state(s)).font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
            }
            ProgressView(value: s.fraction).tint(TFTheme.magenta)
            HStack(spacing: 10) {
                Text(progress(s))
                    .font(TFTheme.font(11)).foregroundStyle(TFTheme.textDim)
                Spacer()
                switch s.phase {
                case .downloading, .checking:
                    Button("Pause") { downloads.pause(manifest.folder) }.controlSize(.small)
                case .paused, .failed, .idle:
                    Button("Resume") { _ = downloads.resume(manifest.folder) }.controlSize(.small)
                case .installed:
                    EmptyView()
                }
                Button("Cancel", role: .destructive) { downloads.cancel(manifest.folder) }.controlSize(.small)
            }
            .buttonStyle(.bordered).tint(TFTheme.magenta)
        }
        .padding(14)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }

    private func progress(_ s: ModelDownloader.Snapshot) -> String {
        var line = "\(ByteCount.short(s.doneBytes)) of \(ByteCount.short(manifest.totalBytes))"
        if let rate = s.bytesPerSecond { line += String(format: " · %.1f MB/s", rate / 1e6) }
        if let left = s.secondsLeft { line += " · " + Self.left(left) }
        return line
    }

    private func state(_ s: ModelDownloader.Snapshot) -> String {
        switch s.phase {
        case .downloading: return "\(Int(s.fraction * 100)) %"
        case .checking: return "checking…"
        case .paused: return "paused"
        case .failed(let why): return why
        case .idle: return "waiting"
        case .installed: return "done"
        }
    }

    static func left(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds)) s left" : seconds < 5400 ? "\(Int(seconds / 60)) min left" : String(format: "%.1f h left", seconds / 3600)
    }
}

/// Search Hugging Face for GGUF repos.
struct HFSearchView: View {
    @ObservedObject var chat: ChatSession
    let done: () -> Void
    @State private var query = ""
    @State private var results: [HuggingFace.Repo] = []
    @State private var searching = false
    @State private var problem: String?
    @State private var searched = ""

    /// Families to start from (small ones run on a phone); any name works.
    private let ideas = ["Qwen", "Gemma", "Llama", "Phi", "Mistral", "SmolLM", "DeepSeek", "Granite", "LFM", "coder", "abliterated", "1B", "4B"]

    var body: some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(TFTheme.textMuted)
                        TextField("Search Hugging Face (any model name)", text: $query)
                            .font(TFTheme.font(15)).foregroundStyle(TFTheme.text)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search).onSubmit { run() }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(TFTheme.textDim) }
                                .buttonStyle(.plain)
                        }
                        if searching { ProgressView().controlSize(.small) }
                    }
                    .padding(12)
                    .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(ideas, id: \.self) { idea in
                                Button(idea) { query = idea }
                                    .font(TFTheme.font(12)).foregroundStyle(TFTheme.textSoft)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(TFTheme.surface, in: Capsule())
                                    .overlay(Capsule().stroke(TFTheme.border, lineWidth: 1))
                            }
                        }
                    }
                    Text(searched.isEmpty ? "TRENDING GGUF MODELS" : "\(results.count) RESULTS FOR \u{201C}\(searched)\u{201D}")
                        .font(TFTheme.font(10.5, .semibold)).tracking(0.6).foregroundStyle(TFTheme.textMuted)
                    if let problem {
                        Text(problem).font(TFTheme.font(12.5)).foregroundStyle(TFTheme.error)
                    } else if !searching && results.isEmpty && !searched.isEmpty {
                        Text("No GGUF repos for \u{201C}\(searched)\u{201D}.").font(TFTheme.font(12.5)).foregroundStyle(TFTheme.textMuted)
                    }
                    ForEach(results) { r in
                        NavigationLink {
                            HFRepoView(repo: r.id, chat: chat, done: done)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r.name).font(TFTheme.font(14.5, .semibold)).foregroundStyle(TFTheme.text).multilineTextAlignment(.leading)
                                    Text(r.owner + " · ↓ " + Self.count(r.downloads ?? 0) + " · ♥ " + Self.count(r.likes ?? 0))
                                        .font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.textDim)
                            }
                            .padding(12)
                            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle("Hugging Face")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(TFTheme.scheme, for: .navigationBar)
        .onAppear { if results.isEmpty { run() } }
        // as you type: a moment after you stop
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if !Task.isCancelled, query.trimmingCharacters(in: .whitespaces) != searched { run() }
        }
    }

    private func run() {
        let q = query.trimmingCharacters(in: .whitespaces)
        searching = true
        problem = nil
        Task {
            do {
                let found = try await HuggingFace.search(q)
                // the box changed while this ran: the newer search shows
                guard q == query.trimmingCharacters(in: .whitespaces) else { return }
                results = found
            } catch { problem = error.localizedDescription; results = [] }
            searched = q
            searching = false
        }
    }

    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fK", Double(n) / 1e3) : "\(n)"
    }
}

/// One repo: its GGUF files by size, each with how it fits this iPhone and a Download button.
struct HFRepoView: View {
    let repo: String
    @ObservedObject var chat: ChatSession
    let done: () -> Void
    @ObservedObject var downloads = GGUFDownloads.shared
    @State private var listing: HuggingFace.Listing?
    @State private var problem: String?
    @State private var cellular = false
    @State private var note: String?

    var body: some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(repo).font(TFTheme.font(16, .semibold)).foregroundStyle(TFTheme.text)
                    if let listing {
                        Text("Licence: \(listing.license ?? "see the model card") · this iPhone lets the app use about \(EngineMemory.formatGiB(GGUFLibrary.appLimitBytes))")
                            .font(TFTheme.font(12)).foregroundStyle(TFTheme.textMuted)
                        if let card = URL(string: "https://huggingface.co/" + (repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo)) {
                            Link("Model card ↗", destination: card)
                                .font(TFTheme.font(12.5, .semibold)).tint(TFTheme.magenta)
                        }
                        Toggle("Use mobile data", isOn: $cellular).font(TFTheme.font(13)).tint(TFTheme.magenta).foregroundStyle(TFTheme.text)
                        if let note { Text(note).font(TFTheme.font(12.5)).foregroundStyle(TFTheme.error) }
                        if listing.quants.isEmpty {
                            Text("No GGUF files in this repo.").font(TFTheme.font(13)).foregroundStyle(TFTheme.textMuted)
                        }
                        ForEach(listing.quants) { q in quantRow(listing, q) }
                        Text("Q4_K_M is the usual choice: small and close to the full model. Q8_0 is more exact and twice the size. Every file is checked against its sha256 after the download.")
                            .font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
                    } else if let problem {
                        Text(problem).font(TFTheme.font(12.5)).foregroundStyle(TFTheme.error)
                        Button("Try again") { load() }.tint(TFTheme.magenta)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(String(repo.split(separator: "/").last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(TFTheme.scheme, for: .navigationBar)
        .onAppear { if listing == nil { load() } }
    }

    private func load() {
        problem = nil
        Task {
            do { listing = try await HuggingFace.listing(repo) } catch { problem = error.localizedDescription }
            #if DEBUG
            // NANOCODE_DEV_DOWNLOAD=<quant>: start that file's download (tests the download on the Simulator)
            if let want = ProcessInfo.processInfo.environment["NANOCODE_DEV_DOWNLOAD"], let listing,
               let q = listing.quants.first(where: { $0.label == want }) { start(listing, q) }
            #endif
        }
    }

    @ViewBuilder private func quantRow(_ listing: HuggingFace.Listing, _ q: HuggingFace.Quant) -> some View {
        let installed = chat.ggufModels.first { $0.repo == repo && $0.stem == q.stem }
        let folder = downloads.folder(repo: repo, stem: q.stem)
        let snapshot = folder.flatMap { downloads.snapshot($0) }
        let fit = GGUFLibrary.fit(q.bytes)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(q.label).font(TFTheme.font(14.5, .semibold)).foregroundStyle(TFTheme.text)
                HStack(spacing: 6) {
                    Text(ByteCount.short(q.bytes) + (q.files.count > 1 ? " · \(q.files.count) parts" : ""))
                    Text(fit == .good ? "fits" : fit == .tight ? "tight" : "too big")
                        .foregroundStyle(fit == .good ? TFTheme.success : fit == .tight ? TFTheme.magenta : TFTheme.error)
                }
                .font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
                if let snapshot, snapshot.phase != .installed, installed == nil {
                    ProgressView(value: snapshot.fraction).tint(TFTheme.magenta)
                }
            }
            Spacer()
            if let installed {
                if chat.gguf == installed {
                    Text("In use").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.success)
                } else {
                    Button("Use") { chat.switchModel(to: installed); done() }
                        .buttonStyle(.borderedProminent).tint(TFTheme.deepMagenta).controlSize(.small)
                }
            } else if let snapshot, snapshot.phase != .installed {
                Text(snapshot.isBusy ? "\(Int(snapshot.fraction * 100)) %" : "paused")
                    .font(TFTheme.font(12)).foregroundStyle(TFTheme.textMuted)
            } else {
                Button("Download") { start(listing, q) }
                    .buttonStyle(.borderedProminent).tint(TFTheme.deepMagenta).controlSize(.small)
            }
        }
        .padding(12)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }

    private func start(_ listing: HuggingFace.Listing, _ q: HuggingFace.Quant) {
        note = nil
        do {
            let m = try HuggingFace.manifest(listing, q)
            switch downloads.start(m, allowCellular: cellular) {
            case .started, .alreadyRunning: break
            case .alreadyInstalled: chat.refreshModels()
            case .notPinned: note = "This repo has no fixed revision to download from."
            case .notEnoughSpace(let needed, let free):
                note = "Not enough space: needs \(ByteCount.short(needed)), \(ByteCount.short(free)) free."
                downloads.cancel(m.folder)
            case .failed(let why): note = why
            }
        } catch {
            note = error.localizedDescription
        }
    }
}
