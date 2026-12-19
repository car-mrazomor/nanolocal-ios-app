import SwiftUI

/// The Cookbook, as nanocode's (its web app's window over the chat), for this iPhone: what the phone has, the
/// models that fit it ranked (memory, speed, quality), and downloading one, by itself or straight into the chat.
/// There's nothing to serve: the model runs in the app, with llama.cpp.
struct CookbookSheet: View {
    @ObservedObject var chat: ChatSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CookbookView(chat: chat, done: { dismiss() })
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                    }
                }
        }
        .preferredColorScheme(TFTheme.scheme)
    }
}

struct CookbookView: View {
    @ObservedObject var chat: ChatSession
    let done: () -> Void
    @ObservedObject var store = CookbookStore.shared
    @ObservedObject var downloads = GGUFDownloads.shared

    enum Tab: String, CaseIterable { case models = "Models", download = "Download", phone = "Installed" }
    @State private var tab: Tab = .models
    @State private var device = CookbookStore.device()
    @State private var use: Cookbook.Use?
    @State private var sort: Cookbook.Sort = .score
    @State private var search = ""
    @State private var context = GGUFSettings.contextTokens
    @AppStorage("nanolocal.cookbook.quant") private var quant = "Q4_K_M"
    @AppStorage("nanolocal.cookbook.fitsOnly") private var fitsOnly = false
    @State private var direct = ""
    @State private var openRepo: String?

    var body: some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    tabs
                    switch tab {
                    case .models: models
                    case .download: download
                    case .phone: GGUFSection(chat: chat, done: done)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .navigationTitle("Cookbook")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(TFTheme.scheme, for: .navigationBar)
        .navigationDestination(item: $openRepo) { repo in
            HFRepoView(repo: repo, chat: chat, done: done, model: store.model(repo))
        }
        .onAppear {
            store.refreshIfOld()
            if !downloads.active.isEmpty && chat.ggufModels.isEmpty { tab = .phone }
        }
    }

    // MARK: Tabs

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { withAnimation(.easeOut(duration: 0.15)) { tab = t } } label: {
                    HStack(spacing: 5) {
                        Text(t.rawValue).font(TFTheme.font(13, tab == t ? .semibold : .regular))
                        // a dot while something downloads (red: one failed), as on nanocode's Cookbook
                        if t == .phone, !downloads.active.isEmpty {
                            Circle().fill(failed ? TFTheme.error : TFTheme.success).frame(width: 6, height: 6)
                        }
                    }
                    .foregroundStyle(tab == t ? TFTheme.text : TFTheme.textMuted)
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .background(tab == t ? TFTheme.surface : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(tab == t ? TFTheme.border : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(TFTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var failed: Bool {
        downloads.active.contains { if case .failed = downloads.snapshot($0.folder)?.phase { return true } else { return false } }
    }

    // MARK: Models: the hardware, the filters, the ranked list

    private var models: some View {
        let rows = Cookbook.rank(store.catalog, device: device, context: context, quant: quant, use: use,
                                 search: search, fitsOnly: fitsOnly, sort: sort)
        return VStack(alignment: .leading, spacing: 10) {
            hardware
            filters
            if rows.isEmpty {
                Text(fitsOnly ? "No model fits with these filters. Try a smaller quant or context, or turn off \u{201C}fits\u{201D}." : "No model matches.")
                    .font(TFTheme.font(12.5)).foregroundStyle(TFTheme.textMuted).padding(.vertical, 20)
            }
            LazyVStack(spacing: 8) {
                ForEach(rows) { r in row(r) }
            }
            HStack(spacing: 10) {
                Button {
                    Task { await store.refresh() }
                } label: {
                    HStack(spacing: 6) {
                        if store.updating { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                        Text("Update list")
                    }
                    .font(TFTheme.font(13, .semibold))
                }
                .buttonStyle(.bordered).tint(TFTheme.magenta).disabled(store.updating)
                Text(store.fetchedAt.map { "\(store.found.count) from Hugging Face's model makers, \($0.formatted(.relative(presentation: .named)))" }
                     ?? "The newest models from Hugging Face's model makers")
                    .font(TFTheme.font(11)).foregroundStyle(TFTheme.textMuted)
            }
            .padding(.top, 4)
            if let problem = store.problem {
                Text(problem).font(TFTheme.font(12)).foregroundStyle(TFTheme.error)
            }
            Text("How it ranks: the memory a model needs is its weights at the quant, plus the context's cache, plus 0.5 GB, against what iOS lets the app use. If it doesn't fit, a smaller context is tried, down to 4K. The speed comes from the chip's memory bandwidth. The score weighs quality (size, family, quant), speed, fit and context. Everything is an estimate.")
                .font(TFTheme.font(11)).foregroundStyle(TFTheme.textMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hardware: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("THIS \(UIDevice.current.userInterfaceIdiom == .pad ? "IPAD" : "IPHONE")")
                    .font(TFTheme.font(10.5, .semibold)).tracking(0.6).foregroundStyle(TFTheme.textMuted)
                Spacer()
                Button { device = CookbookStore.device(rescan: true) } label: {
                    Label("Rescan", systemImage: "arrow.clockwise").font(TFTheme.font(12))
                }
                .buttonStyle(.plain).foregroundStyle(TFTheme.magenta)
            }
            CookbookChips(items: [
                device.chip.replacingOccurrences(of: "Apple ", with: ""),
                String(format: "%.0f GB RAM", (Double(device.ramBytes) / 1073741824).rounded()),
                String(format: "the app may use %.1f GB", device.budgetGB),
                "\(device.cores) cores",
                "Metal",
            ] + (device.bandwidth > 0 ? [String(format: "~%.0f GB/s", device.bandwidth)] : []))
        }
        .padding(12)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(TFTheme.textMuted)
                TextField("Search (qwen coder, 4b…)", text: $search)
                    .font(TFTheme.font(14)).foregroundStyle(TFTheme.text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(TFTheme.textDim) }
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("All", on: use == nil) { use = nil }
                    ForEach(Cookbook.Use.allCases, id: \.self) { u in chip(u.label, on: use == u) { use = use == u ? nil : u } }
                    chip("● fits", on: fitsOnly) { fitsOnly.toggle() }
                    Menu {
                        Picker("Quant", selection: $quant) { ForEach(Cookbook.quants, id: \.self) { Text($0).tag($0) } }
                    } label: { menuChip(quant) }
                    Menu {
                        Picker("Context", selection: $context) {
                            ForEach(GGUFSettings.contextChoices, id: \.self) { Text("\($0 / 1024)K context").tag($0) }
                        }
                    } label: { menuChip("\(context / 1024)K") }
                    Menu {
                        Picker("Sort", selection: $sort) { ForEach(Cookbook.Sort.allCases, id: \.self) { Text($0.label).tag($0) } }
                    } label: { menuChip("↓ " + sort.label) }
                }
            }
        }
    }

    private func chip(_ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(TFTheme.font(12, on ? .semibold : .regular))
                .foregroundStyle(on ? TFTheme.text : TFTheme.textSoft)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(on ? TFTheme.magenta.opacity(0.18) : TFTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(on ? TFTheme.magenta : TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func menuChip(_ label: String) -> some View {
        HStack(spacing: 3) {
            Text(label)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .font(TFTheme.font(12)).foregroundStyle(TFTheme.textSoft)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(TFTheme.surface, in: Capsule())
        .overlay(Capsule().stroke(TFTheme.border, lineWidth: 1))
    }

    private func row(_ r: Cookbook.Row) -> some View {
        // from any of its makers
        let repos = Set(r.model.repos.map { $0.lowercased() })
        let installed = chat.ggufModels.first { $0.repo.map { repos.contains($0.lowercased()) } ?? false }
        let busy = downloads.active.first { repos.contains($0.repo.lowercased()) }
        return NavigationLink {
            HFRepoView(repo: r.model.repo, chat: chat, done: done, model: r.model, context: r.context)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if installed != nil { Circle().fill(TFTheme.success).frame(width: 7, height: 7) }
                        Text(r.model.name).font(TFTheme.font(14.5, .semibold)).foregroundStyle(TFTheme.text)
                            .multilineTextAlignment(.leading)
                    }
                    Text([r.model.owner + (r.model.others.isEmpty ? "" : " +\(r.model.others.count)"), Self.params(r.model), r.model.use.rawValue, r.quant,
                          "\(r.context / 1024)K" + (r.context < min(context, r.model.context) ? " (smaller)" : "")]
                        .joined(separator: " · "))
                        .font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
                    if let busy, let s = downloads.snapshot(busy.folder) {
                        ProgressView(value: s.fraction).tint(TFTheme.magenta)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    CookbookFitPill(fit: r.fit)
                    Text(String(format: "%.1f GB", r.neededGB)).font(TFTheme.font(11.5, .semibold)).foregroundStyle(TFTheme.textSoft)
                    if r.fit.fits {
                        Text(String(format: "~%.0f tok/s · %.0f", r.tokensPerSecond, r.score))
                            .font(TFTheme.font(11)).foregroundStyle(TFTheme.textMuted)
                    }
                }
            }
            .padding(12)
            .opacity(installed != nil ? 0.7 : 1)
            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    static func params(_ m: Cookbook.Model) -> String {
        let total = m.params < 1 ? String(format: "%.0fM", m.params * 1000) : String(format: m.params < 10 ? "%.1fB" : "%.0fB", m.params)
        return m.active.map { total + String(format: "-A%.0fB", $0) } ?? total
    }

    // MARK: Download: a repo or a link, or search

    private var download: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DIRECT DOWNLOAD").font(TFTheme.font(10.5, .semibold)).tracking(0.6).foregroundStyle(TFTheme.textMuted)
            HStack(spacing: 8) {
                TextField("org/model or a Hugging Face link", text: $direct)
                    .font(TFTheme.font(14)).foregroundStyle(TFTheme.text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .submitLabel(.go).onSubmit(openDirect)
                    .padding(10)
                    .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                Button("Open", action: openDirect)
                    .buttonStyle(.borderedProminent).tint(TFTheme.deepMagenta)
                    .disabled(Cookbook.repo(from: direct) == nil)
            }
            Text("A repo of GGUF files, like unsloth/Qwen3-4B-Instruct-2507-GGUF. You pick the quant there: each shows the memory it needs on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone").")
                .font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textMuted)
            NavigationLink {
                HFSearchView(chat: chat, done: done)
            } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Search Hugging Face").font(TFTheme.font(15, .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.textDim)
                }
                .foregroundStyle(TFTheme.text)
                .padding(14)
                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func openDirect() {
        guard let repo = Cookbook.repo(from: direct) else { return }
        openRepo = repo
    }
}

/// How a model fits, in its color.
struct CookbookFitPill: View {
    let fit: Cookbook.Fit

    var body: some View {
        let color: Color = fit == .perfect || fit == .good ? TFTheme.success : fit == .marginal ? TFTheme.magenta : TFTheme.error
        Text(fit.label).font(TFTheme.font(10.5, .semibold)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Chips that wrap onto more lines.
struct CookbookChips: View {
    let items: [String]

    var body: some View {
        CookbookFlow(spacing: 6) {
            ForEach(items, id: \.self) { s in
                Text(s).font(TFTheme.font(11.5)).foregroundStyle(TFTheme.textSoft)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(TFTheme.surfaceRaised, in: Capsule())
                    .overlay(Capsule().stroke(TFTheme.border, lineWidth: 1))
            }
        }
    }
}

struct CookbookFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            line = max(line, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}
