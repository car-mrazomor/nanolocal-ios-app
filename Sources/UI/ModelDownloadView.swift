import SwiftUI

/// A titled box in the app's dark style.
struct TFCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(TFTheme.font(12, .semibold))
                .foregroundStyle(TFTheme.lavender)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
    }
}

private struct TFRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(TFTheme.textMuted)
            Spacer()
            Text(value).foregroundStyle(TFTheme.textSoft)
        }
        .font(TFTheme.font(13))
    }
}

private struct TFBigButton: View {
    let title: String
    var filled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TFTheme.font(15, .semibold))
                .foregroundStyle(TFTheme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background {
                    if filled {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TFTheme.userBubbleGradient)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TFTheme.surfaceRaised)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// Licence and credits of one model, as its manifest states them.
struct ModelCreditsCard: View {
    let manifest: ModelManifest

    var body: some View {
        TFCard(title: "Licence and credits") {
            Text(manifest.name)
                .font(TFTheme.font(15, .semibold))
                .foregroundStyle(TFTheme.text)
            Text("Licence: \(manifest.license.name)")
                .font(TFTheme.font(13))
                .foregroundStyle(TFTheme.textSoft)
            if let url = URL(string: manifest.license.url) {
                Link(manifest.license.url, destination: url)
                    .font(TFTheme.font(12))
                    .tint(TFTheme.hotpink)
            }
            ForEach(manifest.attribution, id: \.self) { line in
                Text(line)
                    .font(TFTheme.font(13))
                    .foregroundStyle(TFTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Everything about getting, watching and removing one model.
struct ModelDownloadView: View {
    let family: ModelFamily
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    @State private var allowCellular = false
    @State private var space: SpaceDecision?
    @State private var notice: String?
    @State private var confirmCancel = false
    @State private var confirmDelete = false

    var body: some View {
        ZStack {
            TFTheme.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    content
                    if let notice {
                        Text(notice)
                            .font(TFTheme.font(13))
                            .foregroundStyle(TFTheme.hotpink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(family.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(TFTheme.scheme, for: .navigationBar)
        .onAppear {
            space = downloads.space(family)
            allowCellular = downloads.snapshot(family).allowCellular
        }
    }

    @ViewBuilder private var content: some View {
        let snapshot = downloads.snapshot(family)
        if chat.availableModels.contains(family) || snapshot.phase == .installed {
            installed
            if let manifest = downloads.manifest(family) { ModelCreditsCard(manifest: manifest) }
        } else if let manifest = downloads.manifest(family) {
            switch snapshot.phase {
            case .idle, .installed:
                intro(manifest)
            case .downloading, .checking, .paused, .failed:
                progress(manifest, snapshot)
                ModelCreditsCard(manifest: manifest)
            }
        } else {
            TFCard(title: "Not on this iPhone") {
                Text(family.missingModelHint).font(TFTheme.font(13)).foregroundStyle(TFTheme.textSoft)
            }
        }
    }

    // MARK: Before anything is fetched

    @ViewBuilder private func intro(_ manifest: ModelManifest) -> some View {
        TFCard(title: "What will be downloaded") {
            Text(manifest.name)
                .font(TFTheme.font(15, .semibold))
                .foregroundStyle(TFTheme.text)
            TFRow(label: "Size", value: PlainFormat.bytes(manifest.totalBytes))
            TFRow(label: "Files", value: "\(manifest.files.count)")
            TFRow(label: "From", value: "huggingface.co/\(manifest.repo)")
        }
        TFCard(title: "Space on this iPhone") {
            switch space {
            case .fits(let needed, let free):
                TFRow(label: "Free now", value: PlainFormat.bytes(free))
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
            case .tooSmall(let needed, let free):
                TFRow(label: "Free now", value: PlainFormat.bytes(free))
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
                Text("Not enough free space. Free up about \(PlainFormat.bytes(needed - free)) and come back.")
                    .font(TFTheme.font(13, .semibold))
                    .foregroundStyle(TFTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            case .unknown(let needed):
                TFRow(label: "Needed", value: PlainFormat.bytes(needed))
            case nil:
                EmptyView()
            }
            Text("Needed is the model plus 2 GB of working room.")
                .font(TFTheme.font(12))
                .foregroundStyle(TFTheme.textMuted)
        }
        ModelCreditsCard(manifest: manifest)
        TFCard(title: "Before you start") {
            Text("The download needs Wi-Fi and can take a long time, up to several hours on a slow line.")
            Text("It keeps going when you leave the app. If you swipe the app away, it waits until you open it again.")
            Text("Keep the iPhone on its charger if you can.")
        }
        .font(TFTheme.font(13))
        .foregroundStyle(TFTheme.textSoft)
        cellularSwitch
        if manifest.isPinned {
            TFBigButton(title: "Download \(PlainFormat.bytes(manifest.totalBytes))") {
                begin { downloads.start(family, allowCellular: allowCellular) }
            }
            .disabled(space?.allowsStart == false)
            .opacity(space?.allowsStart == false ? 0.45 : 1)
        } else {
            TFCard(title: "Not ready yet") {
                Text("This model can not be downloaded inside the app yet. You can still copy the \(manifest.folder) folder into the app's Documents with a cable.")
                    .font(TFTheme.font(13))
                    .foregroundStyle(TFTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var cellularSwitch: some View {
        TFCard(title: "Mobile data") {
            Toggle("Allow mobile data", isOn: $allowCellular)
                .font(TFTheme.font(13))
                .foregroundStyle(TFTheme.textSoft)
                .tint(TFTheme.hotpink)
                .onChange(of: allowCellular) { _, allowed in downloads.setAllowCellular(family, allowed) }
            Text(allowCellular ? "On: the download may use a lot of your data plan." : "Off: the download waits for Wi-Fi.")
                .font(TFTheme.font(12))
                .foregroundStyle(TFTheme.textMuted)
        }
    }

    private func begin(_ action: () -> ModelDownloader.StartResult) {
        switch action() {
        case .started, .alreadyRunning, .alreadyInstalled:
            notice = nil
        case .notPinned:
            notice = "This model can not be downloaded inside the app yet."
        case .notEnoughSpace(let needed, let free):
            space = .tooSmall(needed: needed, free: free)
            notice = "Not enough free space. Free up about \(PlainFormat.bytes(needed - free)) and try again."
        case .failed(let why):
            notice = why
        }
    }

    // MARK: While it runs

    @ViewBuilder private func progress(_ manifest: ModelManifest, _ s: ModelDownloader.Snapshot) -> some View {
        TFCard(title: progressTitle(s.phase)) {
            ProgressView(value: s.fraction)
                .tint(TFTheme.hotpink)
            HStack {
                Text("\(PlainFormat.bytes(s.doneBytes)) of \(PlainFormat.bytes(s.totalBytes))")
                Spacer()
                Text("\(Int(s.fraction * 100)) %")
            }
            .font(TFTheme.font(13, .semibold))
            .foregroundStyle(TFTheme.text)
            Text(progressLine(s))
                .font(TFTheme.font(13))
                .foregroundStyle(TFTheme.textSoft)
                .fixedSize(horizontal: false, vertical: true)
            if let name = s.currentFile {
                Text("File \(s.currentFileNumber) of \(s.fileCount): \(name)")
                    .font(TFTheme.font(12))
                    .foregroundStyle(TFTheme.textMuted)
                    .lineLimit(2)
                Text("\(PlainFormat.bytes(s.currentFileBytes)) of \(PlainFormat.bytes(s.currentFileSize))")
                    .font(TFTheme.font(12))
                    .foregroundStyle(TFTheme.textMuted)
            }
            if s.phase == .downloading, s.secondsWithoutData > 20 {
                Text(s.allowCellular ? "No data is arriving. Check your connection." : "No data is arriving. The download waits for Wi-Fi.")
                    .font(TFTheme.font(12, .semibold))
                    .foregroundStyle(TFTheme.hotpink)
            }
        }
        switch s.phase {
        case .downloading, .checking:
            TFBigButton(title: "Pause") { downloads.pause(family) }
        case .paused:
            TFBigButton(title: "Resume") { begin { downloads.resume(family) } }
        case .failed:
            TFBigButton(title: "Try again") { begin { downloads.resume(family) } }
        case .idle, .installed:
            EmptyView()
        }
        cellularSwitch
        TFBigButton(title: "Cancel download", filled: false) { confirmCancel = true }
            .confirmationDialog("Cancel the download and delete what was downloaded so far?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Delete the download", role: .destructive) {
                    downloads.cancel(family)
                    space = downloads.space(family)
                }
                Button("Keep it", role: .cancel) {}
            }
        Text("You can leave the app, the download goes on. If you swipe the app away, it waits until you open it again.")
            .font(TFTheme.font(12))
            .foregroundStyle(TFTheme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progressTitle(_ phase: ModelDownloader.Phase) -> String {
        switch phase {
        case .downloading: return "Downloading"
        case .checking: return "Checking the downloaded files"
        case .paused: return "Paused"
        case .failed: return "Stopped"
        case .idle, .installed: return ""
        }
    }

    private func progressLine(_ s: ModelDownloader.Snapshot) -> String {
        switch s.phase {
        case .downloading: return PlainFormat.timeLeft(s.secondsLeft)
        case .checking: return "Every file is checked before the model is used. This can take a few minutes."
        case .paused: return "Nothing is downloaded while paused. What you have so far is kept."
        case .failed(let why): return why + " What you have so far is kept."
        case .idle, .installed: return ""
        }
    }

    // MARK: When it is there

    @ViewBuilder private var installed: some View {
        TFCard(title: "On this iPhone") {
            Text("\(family.displayName) is ready to use.")
                .font(TFTheme.font(15, .semibold))
                .foregroundStyle(TFTheme.text)
            if let dir = ModelDiscovery.directory(for: family) {
                TFRow(label: "Folder", value: dir.lastPathComponent)
            }
            if let manifest = downloads.manifest(family), downloads.snapshot(family).phase == .installed {
                TFRow(label: "Size", value: PlainFormat.bytes(manifest.bytesOnDisk))
            }
        }
        if downloads.canDelete(family) {
            let busy = chat.phase == .generating || chat.phase == .loading
            TFBigButton(title: "Delete model", filled: false) { confirmDelete = true }
                .disabled(busy)
                .opacity(busy ? 0.45 : 1)
                .confirmationDialog("Delete \(family.displayName) from this iPhone? You can download it again later.", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete model", role: .destructive) {
                        do {
                            try downloads.deleteModel(family)
                            notice = nil
                            space = downloads.space(family)
                        } catch {
                            notice = "The model could not be deleted: \(error.localizedDescription)"
                        }
                    }
                    Button("Keep it", role: .cancel) {}
                }
        }
    }
}

/// The list of models, reached from the menu.
struct ModelsSheet: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        Text("TENSORFOLD · STREAMED FROM STORAGE").font(TFTheme.font(11, .semibold)).foregroundStyle(TFTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(ModelFamily.offered) { family in
                            NavigationLink {
                                ModelDownloadView(family: family, chat: chat, downloads: downloads)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(family.displayName)
                                            .font(TFTheme.font(15, .semibold))
                                            .foregroundStyle(TFTheme.text)
                                        Text(chat.availableModels.contains(family) ? "On this iPhone" : "Not on this iPhone: \(downloads.pickerNote(family))")
                                            .font(TFTheme.font(12))
                                            .foregroundStyle(TFTheme.textMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(TFTheme.font(12, .semibold))
                                        .foregroundStyle(TFTheme.textDim)
                                }
                                .padding(14)
                                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        Text("A model folder copied into the app's Documents with a cable is used as it is.")
                            .font(TFTheme.font(12))
                            .foregroundStyle(TFTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        NavigationLink {
                            CookbookView(chat: chat, done: { dismiss() })
                        } label: {
                            HStack {
                                Image(systemName: "book")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Cookbook").font(TFTheme.font(15, .semibold))
                                    Text("The models that fit this iPhone, ranked, to download")
                                        .font(TFTheme.font(12)).foregroundStyle(TFTheme.textMuted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(TFTheme.font(12, .semibold)).foregroundStyle(TFTheme.textDim)
                            }
                            .foregroundStyle(TFTheme.text)
                            .padding(14)
                            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                        GGUFSection(chat: chat, done: { dismiss() })
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(TFTheme.scheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
        }
        .preferredColorScheme(TFTheme.scheme)
    }
}

/// One model's download screen as its own sheet, opened from the model picker.
struct ModelDownloadSheet: View {
    let family: ModelFamily
    @ObservedObject var chat: ChatSession
    @ObservedObject var downloads: ModelDownloadCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ModelDownloadView(family: family, chat: chat, downloads: downloads)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                    }
                }
        }
        .preferredColorScheme(TFTheme.scheme)
    }
}

extension ChatScreen {
    /// A model folder appeared or went away: look again, and load or unload the selected model to match.
    func modelsChanged() {
        chat.refreshModels()
        if chat.gguf != nil { return }
        chat.availableModels = ModelDiscovery.availableFamilies()
        let present = chat.availableModels.contains(chat.selectedModel)
        if chat.phase.isFailure, present {
            chat.load()
        } else if chat.phase == .ready, !present {
            chat.reload()
        }
    }
}
