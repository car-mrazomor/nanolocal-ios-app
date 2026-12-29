import Compression
import SwiftUI
import UniformTypeIdentifiers

/// Backups, as nanocode's: everything you made on this iPhone (chats, notes, memory, skills, documents, boards,
/// apps, the model's files, settings) in one zip to keep in Files; put one back later. Not in it: the models
/// (download them again) and server keys (they stay in the Keychain).
enum Backups {
    static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    /// Too big, or not yours to keep: left out.
    static let skipped: Set<String> = ["gguf-downloads"]
    static let settingsFile = "settings.plist"
    /// Settings kept: the app's own (not the server list, not anything else's).
    static func keptSetting(_ key: String) -> Bool {
        (key.hasPrefix("nc.") || key.hasPrefix("nanolocal.") || key.hasPrefix("nanocode.")) && !key.hasPrefix("nanocode.server")
            && !key.hasPrefix("nanolocal.servers")
    }

    /// A zip of it all, in the temporary folder, named for today.
    static func make() throws -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("nanolocal-backup", isDirectory: true)
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: support.path)) ?? [] where !skipped.contains(name) && !name.hasPrefix(".") {
            try fm.copyItem(at: support.appendingPathComponent(name), to: stage.appendingPathComponent(name))
        }
        let settings = UserDefaults.standard.dictionaryRepresentation().filter { keptSetting($0.key) }
        try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
            .write(to: stage.appendingPathComponent(settingsFile))
        var made: URL?, failure: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: stage, options: .forUploading, error: &coordError) { zip in
            let out = fm.temporaryDirectory.appendingPathComponent("nanolocal-backup-" + Date().formatted(.iso8601.year().month().day()) + ".zip")
            try? fm.removeItem(at: out)
            do { try fm.copyItem(at: zip, to: out); made = out } catch { failure = error }
        }
        try? fm.removeItem(at: stage)
        if let e = coordError ?? failure { throw e }
        guard let made else { throw CocoaError(.fileWriteUnknown) }
        return made
    }

    /// Puts a backup back: what's here now is backed up first (Documents/Backups, so it can be undone), then
    /// replaced by the backup's. The app reads it all again when it next starts.
    static func restore(_ zip: URL) throws -> URL {
        let fm = FileManager.default
        let files = try unzip(Data(contentsOf: zip))
        // a zip of the folder has it as the top folder
        let top = Set(files.keys.compactMap { $0.split(separator: "/").first.map(String.init) })
        let strip = top.count == 1 && files.keys.allSatisfy { $0.contains("/") } ? top.first! + "/" : ""
        guard files.keys.contains(where: { $0.hasPrefix(strip + "chats/") || $0 == strip + settingsFile }) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "That isn't a nanolocal backup."])
        }
        let undo = try make()
        let keep = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups", isDirectory: true)
        try fm.createDirectory(at: keep, withIntermediateDirectories: true)
        let kept = keep.appendingPathComponent("before-restore-" + undo.lastPathComponent)
        try? fm.removeItem(at: kept)
        try fm.moveItem(at: undo, to: kept)
        for name in (try? fm.contentsOfDirectory(atPath: support.path)) ?? [] where !skipped.contains(name) {
            try? fm.removeItem(at: support.appendingPathComponent(name))
        }
        for (path, data) in files {
            let rel = String(path.dropFirst(strip.count))
            guard !rel.isEmpty, !rel.hasSuffix("/") else { continue }
            if rel == settingsFile {
                if let s = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    for (k, v) in s where keptSetting(k) { UserDefaults.standard.set(v, forKey: k) }
                }
                continue
            }
            let to = support.appendingPathComponent(rel)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: to, options: .completeFileProtection)
        }
        return kept
    }

    // MARK: A zip's files (stored or deflated), for putting one back

    static func unzip(_ zip: Data) throws -> [String: Data] {
        let bad = CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "That zip can't be read."])
        let b = [UInt8](zip)
        func u16(_ i: Int) -> Int { i + 1 < b.count ? Int(b[i]) | Int(b[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { i + 3 < b.count ? u16(i) | u16(i + 2) << 16 : 0 }
        // the end of the central directory, from the end
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65_557) { if u32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { throw bad }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var out: [String: Data] = [:]
        for _ in 0..<count {
            guard u32(p) == 0x02014b50 else { throw bad }
            let method = u16(p + 10), csize = u32(p + 20), usize = u32(p + 24)
            let nlen = u16(p + 28), elen = u16(p + 30), clen = u16(p + 32), local = u32(p + 42)
            let name = String(decoding: b[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + elen + clen
            guard !name.hasPrefix("/"), !name.split(separator: "/").contains(".."), !name.hasPrefix("__MACOSX") else { continue }
            if name.hasSuffix("/") { continue }
            guard u32(local) == 0x04034b50 else { throw bad }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + csize <= b.count else { throw bad }
            let raw = Data(b[start..<(start + csize)])
            switch method {
            case 0: out[name] = raw
            case 8:
                var dst = [UInt8](repeating: 0, count: max(usize, 1))
                let n = raw.withUnsafeBytes { src in
                    compression_decode_buffer(&dst, dst.count, src.bindMemory(to: UInt8.self).baseAddress!, csize, nil, COMPRESSION_ZLIB)
                }
                guard n == usize else { throw bad }
                out[name] = Data(dst.prefix(n))
            default: throw bad
            }
        }
        return out
    }
}

/// Backups: make one (to Files), put one back; and a server's own backups, for its owner.
struct BackupsWindow: View {
    @Environment(ThemeStore.self) private var theme
    @ObservedObject private var connections = Connections.shared
    @State private var side: StudioSide = .phone
    @State private var made: URL?
    @State private var working = false
    @State private var note: String?
    @State private var picking = false
    @State private var confirm: URL?
    @State private var serverList: [JSON] = []
    @State private var restoreName: String?

    var body: some View {
        let p = theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SidePicker(side: $side)
                if side == .phone { phone(p) } else { server(p) }
                if let note { Text(note).font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.7).color).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 4).padding(.bottom, 6)
        }
        .frame(maxHeight: 560)
        .task(id: side) { await loadServer() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip]) { r in
            if case .success(let u) = r { confirm = u }
        }
        .confirmationDialog("Put this backup back?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button("Put it back", role: .destructive) { if let u = confirm { restore(u) }; confirm = nil }
        } message: { Text("What's on this iPhone now is replaced by the backup's (it's backed up first, in Files → nanolocal → Backups). Then close and open the app again.") }
        .confirmationDialog("Put “\(restoreName ?? "")” back on the server?", isPresented: Binding(get: { restoreName != nil }, set: { if !$0 { restoreName = nil } }), titleVisibility: .visible) {
            Button("Put it back", role: .destructive) { if let n = restoreName { serverPost("/v1/backups/\(n)/restore", done: "Put back. Restart nanocode on the server.") }; restoreName = nil }
        } message: { Text("The server's files are replaced by the backup's (they're backed up first). Restart nanocode there afterwards.") }
    }

    private func phone(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your chats, notes, memory, skills, documents, boards, apps, the model's files and settings, in one zip to keep in Files or send to another iPhone. Not in it: the models (download them again) and server keys.")
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { make() } label: { HStack(spacing: 6) { if working { ProgressView().controlSize(.small) }; Text("Make a backup") } }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true)).disabled(working)
                Button("Put one back…") { picking = true }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13)).disabled(working)
            }
            if let made {
                ShareLink(item: made) {
                    HStack(spacing: 6) { Icon("download", size: 13, color: p.red.color); Text("Save \(made.lastPathComponent)…") }
                        .font(theme.font(12.5)).foregroundStyle(p.red.color)
                }
            }
        }
    }

    private func server(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The server's own backups (its config, memory, notes, chats, and this project's documents, boards and widgets), kept on it.")
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
            Button("Make one now") { serverPost("/v1/backups", done: "Made.") }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true))
            ForEach(serverList.indices, id: \.self) { i in
                let b = serverList[i], name = b.str("name") ?? ""
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(theme.font(12)).foregroundStyle(p.fg.color).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(b.num("size") ?? 0), countStyle: .file) + (b.num("made").map { " · " + Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named)) } ?? ""))
                            .font(theme.font(10.5)).foregroundStyle(p.fg.alpha(0.5).color)
                    }
                    Spacer()
                    Button("Download") { download(name) }.font(theme.font(11.5)).foregroundStyle(p.red.color).buttonStyle(.plain)
                    if case .server(let id) = side, connections.role(id).isOwner {
                        Button("Put back") { restoreName = name }.font(theme.font(11.5)).foregroundStyle(p.fg.alpha(0.6).color).buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            if let made, side != .phone { ShareLink(item: made) { Text("Save \(made.lastPathComponent)…").font(theme.font(12.5)).foregroundStyle(p.red.color) } }
        }
    }

    private func make() {
        working = true
        Task.detached {
            let r = Result { try Backups.make() }
            await MainActor.run {
                working = false
                switch r {
                case .success(let u): made = u; note = "Made: save it to Files (or AirDrop it) below."
                case .failure(let e): note = e.localizedDescription
                }
            }
        }
    }

    private func restore(_ u: URL) {
        working = true
        Task.detached {
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            let r = Result { try Backups.restore(u) }
            await MainActor.run {
                working = false
                switch r {
                case .success: note = "Put back. Close the app (swipe it away) and open it again. What was here before is in Files → nanolocal → Backups."
                case .failure(let e): note = e.localizedDescription
                }
            }
        }
    }

    private func loadServer() async {
        guard case .server(let id) = side, let c = connections.client(id) else { serverList = []; return }
        do { serverList = try await c.get("/v1/backups").arr("data") ?? []; note = nil } catch { note = error.localizedDescription }
    }

    private func serverPost(_ path: String, done: String) {
        guard case .server(let id) = side, let c = connections.client(id) else { return }
        Task {
            do { _ = try await c.post(path); note = done; await loadServer() } catch { note = error.localizedDescription }
        }
    }

    private func download(_ name: String) {
        guard case .server(let id) = side, let auth = connections.authorized(id, "/v1/backups/" + name) else { return }
        let session = auth.0
        var req = auth.1
        req.setValue("application/zip", forHTTPHeaderField: "Accept")
        Task {
            do {
                let (tmp, _) = try await session.download(for: req)
                let out = FileManager.default.temporaryDirectory.appendingPathComponent(name.hasSuffix(".zip") ? name : name + ".zip")
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.moveItem(at: tmp, to: out)
                made = out
                note = "Downloaded: save it below."
            } catch { note = error.localizedDescription }
        }
    }
}

extension Backups {
    /// For trying it in the simulator (NANOCODE_DEV_OPEN=backuptest): a backup, read back; every file the same
    /// bytes as here. The result goes in Documents/backuptest.txt.
    static func devTest() {
        Task.detached {
            var lines: [String] = []
            do {
                let zip = try make()
                let files = try unzip(Data(contentsOf: zip))
                var same = 0, differ = 0
                for (path, data) in files {
                    let rel = path.split(separator: "/").dropFirst().joined(separator: "/")
                    if rel == settingsFile { continue }
                    if (try? Data(contentsOf: support.appendingPathComponent(rel))) == data { same += 1 } else { differ += 1; lines.append("differs: " + rel) }
                }
                let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                lines.insert("zip \(size) bytes, \(files.count) files, same \(same), differ \(differ), settings \(files.keys.contains { $0.hasSuffix(settingsFile) })", at: 0)
            } catch { lines.append("failed: \(error)") }
            let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("backuptest.txt")
            try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        }
    }
}
