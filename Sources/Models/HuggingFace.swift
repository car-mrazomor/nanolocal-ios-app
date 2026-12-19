import Foundation
import SwiftUI

// MARK: - GGUF models on this phone

/// A GGUF model in the app's Documents: downloaded from Hugging Face here, or copied in with a cable (a loose
/// .gguf file, or a folder with one). Run by llama.cpp.
struct GGUFModel: Identifiable, Hashable {
    /// Path inside Documents of the model's (first) file.
    let path: String
    let bytes: Int64
    /// The Hugging Face repo it came from, when the app downloaded it.
    let repo: String?

    var id: String { path }
    var url: URL { GGUFLibrary.documents.appendingPathComponent(path) }
    /// The folder the app downloaded it into (deleting it deletes the model), or nil for a loose file.
    var folder: String? { path.contains("/") ? String(path.split(separator: "/")[0]) : nil }

    /// "Qwen3.5-4B-Q4_K_M" from "Qwen3.5-4B-Q4_K_M-00001-of-00002.gguf".
    var stem: String { GGUFLibrary.stem(of: (path as NSString).lastPathComponent) }
    var quant: String? { GGUFLibrary.quant(of: stem) }
    /// "Qwen3.5-4B": the name without its quantization.
    var displayName: String {
        guard let q = quant, stem.count > q.count + 1 else { return stem }
        return String(stem.dropLast(q.count + 1))
    }
    var subtitle: String { [quant ?? "GGUF", ByteCount.short(bytes), "llama.cpp"].joined(separator: " · ") }
}

enum ByteCount {
    static func short(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1e9
        return gb >= 1 ? String(format: "%.1f GB", gb) : String(format: "%.0f MB", Double(bytes) / 1e6)
    }
}

enum GGUFLibrary {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    /// Every GGUF model in Documents and its folders (not a download in progress, not a vision projector).
    static func installed() -> [GGUFModel] {
        let fm = FileManager.default
        var found: [GGUFModel] = []
        func add(_ url: URL, repo: String?) {
            let name = url.lastPathComponent
            guard name.lowercased().hasSuffix(".gguf"), !GGUFLibrary.notAModel(name) else { return }
            // A model in parts is used from its first part; its size is all the parts.
            if let r = name.range(of: #"-(\d{5})-of-(\d{5})\.gguf$"#, options: [.regularExpression, .caseInsensitive]) {
                guard name[r].hasPrefix("-00001-") else { return }
            }
            guard let rel = relativePath(url) else { return }
            let siblings = (try? fm.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let base = stem(of: name)
            let bytes = siblings.filter { $0.pathExtension.lowercased() == "gguf" && stem(of: $0.lastPathComponent) == base }
                .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            found.append(GGUFModel(path: rel, bytes: bytes, repo: repo))
        }
        let kids = (try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for kid in kids {
            let name = kid.lastPathComponent
            guard !name.hasPrefix("."), !name.hasSuffix(ModelStore.partialSuffix) else { continue }
            if (try? kid.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let repo = receiptRepo(kid)
                let files = fm.enumerator(at: kid, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                    .compactMap { $0 as? URL } ?? []
                files.sorted { $0.path < $1.path }.forEach { add($0, repo: repo) }
            } else {
                add(kid, repo: nil)
            }
        }
        return found.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// GGUF files that aren't a model to chat with: a vision projector (mmproj), or an importance matrix (the
    /// calibration data a maker such as bartowski puts next to the quants).
    static func notAModel(_ fileName: String) -> Bool {
        let n = fileName.lowercased()
        return n.contains("mmproj") || n.contains("imatrix")
    }

    static func model(path: String) -> GGUFModel? { installed().first { $0.path == path } }

    /// The file's path inside Documents. On an iPhone the same folder is both /var/mobile/… and /private/var/mobile/…
    /// (a directory listing gives the second), so both sides are resolved before comparing.
    static func relativePath(_ url: URL) -> String? {
        let base = documents.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let file = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if file.count > base.count, Array(file.prefix(base.count)) == base {
            return file.dropFirst(base.count).joined(separator: "/")
        }
        // Whatever the prefix: the part after the app's Documents folder.
        if let i = file.lastIndex(of: "Documents"), i + 1 < file.count {
            return file[(i + 1)...].joined(separator: "/")
        }
        return nil
    }

    private static func receiptRepo(_ dir: URL) -> String? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(ModelStore.receiptName)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["repo"] as? String
    }

    static func stem(of file: String) -> String {
        var s = (file as NSString).lastPathComponent
        if s.lowercased().hasSuffix(".gguf") { s = String(s.dropLast(5)) }
        if let r = s.range(of: #"-\d{5}-of-\d{5}$"#, options: .regularExpression) { s.removeSubrange(r) }
        return s
    }

    static func quant(of stem: String) -> String? {
        let pattern = #"[-._]((?:UD-)?(?:I?Q\d[A-Za-z0-9_]*|BF16|F16|F32|MXFP4[A-Za-z0-9_]*))$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
              let r = Range(m.range(at: 1), in: stem) else { return nil }
        return String(stem[r])
    }

    static func delete(_ model: GGUFModel) throws {
        let target = model.folder.map { documents.appendingPathComponent($0) } ?? model.url
        try FileManager.default.removeItem(at: target)
    }

    /// How a model of this size sits in the memory the app may use: the weights, plus room for the context.
    enum Fit { case good, tight, tooBig }

    /// The memory the app may use in all: what it uses now plus what's still free to it (the Simulator says
    /// nothing; half the Mac's memory stands in).
    static var appLimitBytes: UInt64 {
        let free = EngineMemory.availableBytes()
        guard free > 0 else { return ProcessInfo.processInfo.physicalMemory / 2 }
        return free + EngineMemory.footprint().now
    }

    static func fit(_ bytes: Int64) -> Fit {
        let limit = Double(appLimitBytes)
        let need = Double(bytes) + 0.6e9
        if need < limit * 0.7 { return .good }
        return need < limit * 0.95 ? .tight : .tooBig
    }
}

// MARK: - Hugging Face

/// huggingface.co's public API: search GGUF repos, list a repo's files (with sizes and sha256) at a fixed commit.
enum HuggingFace {
    struct Repo: Identifiable, Decodable, Hashable {
        let id: String
        let downloads: Int?
        let likes: Int?
        let lastModified: String?
        var owner: String { String(id.split(separator: "/").first ?? "") }
        var name: String { String(id.split(separator: "/").last ?? "") }
    }

    /// One downloadable model in a repo: a .gguf file, or the parts of one.
    struct Quant: Identifiable, Equatable {
        let stem: String
        let files: [ModelManifest.File]
        var id: String { stem }
        var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
        var label: String { GGUFLibrary.quant(of: stem) ?? stem }
    }

    struct Listing {
        let repo: String
        let revision: String
        let license: String?
        let quants: [Quant]
    }

    enum Problem: LocalizedError {
        case http(Int), offline(String)
        var errorDescription: String? {
            switch self {
            case .http(let code): return code == 401 || code == 403
                ? "This repo needs a Hugging Face login or accepting its terms on the website (HTTP \(code))."
                : "Hugging Face answered HTTP \(code)."
            case .offline(let why): return why
            }
        }
    }

    static var base: URL {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["TF_MODEL_BASE_URL"], let url = URL(string: text),
           url.scheme == "https" || url.scheme == "http" {
            return url
        }
        #endif
        return URL(string: "https://huggingface.co")!
    }

    private static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw Problem.http(code) }
            return data
        } catch let p as Problem {
            throw p
        } catch {
            throw Problem.offline(error.localizedDescription)
        }
    }

    /// GGUF repos for `text`, most downloaded first; no text: what's trending on Hugging Face now.
    static func search(_ text: String) async throws -> [Repo] {
        var c = URLComponents(url: base.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
        let q = text.trimmingCharacters(in: .whitespaces)
        c.queryItems = (q.isEmpty ? [] : [URLQueryItem(name: "search", value: q)]) + [
            URLQueryItem(name: "filter", value: "gguf"),
            URLQueryItem(name: "sort", value: q.isEmpty ? "trendingScore" : "downloads"), URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "40")]
        return try JSONDecoder().decode([Repo].self, from: try await get(c.url!))
    }

    /// The repo's GGUF models at its current commit, each with its files' sizes and sha256.
    static func listing(_ repo: String) async throws -> Listing {
        var url = base.appendingPathComponent("api/models")
        repo.split(separator: "/").forEach { url.appendPathComponent(String($0)) }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        guard let obj = try JSONSerialization.jsonObject(with: try await get(c.url!)) as? [String: Any] else {
            throw Problem.offline("Hugging Face sent something unreadable.")
        }
        let sha = obj["sha"] as? String ?? ""
        let card = obj["cardData"] as? [String: Any]
        let license = (card?["license"] as? String) ?? (card?["license"] as? [String])?.first
        var groups: [String: [ModelManifest.File]] = [:]
        for s in obj["siblings"] as? [[String: Any]] ?? [] {
            guard let path = s["rfilename"] as? String, path.lowercased().hasSuffix(".gguf"),
                  !GGUFLibrary.notAModel((path as NSString).lastPathComponent),
                  let lfs = s["lfs"] as? [String: Any], let hash = lfs["sha256"] as? String,
                  let size = (lfs["size"] as? NSNumber)?.int64Value ?? (s["size"] as? NSNumber)?.int64Value else { continue }
            let dir = (path as NSString).deletingLastPathComponent
            let key = (dir.isEmpty ? "" : dir + "/") + GGUFLibrary.stem(of: path)
            groups[key, default: []].append(ModelManifest.File(path: path, size: size, sha256: hash.lowercased()))
        }
        let quants = groups.map { key, files in
            Quant(stem: GGUFLibrary.stem(of: key), files: files.sorted { $0.path < $1.path })
        }
        .sorted { $0.bytes < $1.bytes }
        return Listing(repo: repo, revision: sha, license: license, quants: quants)
    }

    /// What the app's downloader needs for one model: pinned to the commit, every file checked by its sha256.
    static func manifest(_ listing: Listing, _ quant: Quant) throws -> ModelManifest {
        var folder = quant.stem.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "-", options: .regularExpression)
        let fm = FileManager.default
        if fm.fileExists(atPath: GGUFLibrary.documents.appendingPathComponent(folder).path) {
            folder = (listing.repo.split(separator: "/").first.map(String.init) ?? "hf") + "-" + folder
        }
        let license = listing.license ?? "see the model card"
        let m = ModelManifest(
            schema: ModelManifest.supportedSchema, family: "gguf", name: quant.stem, folder: folder, repo: listing.repo,
            revision: listing.revision, revisionSource: "huggingface.co api",
            license: .init(id: license, name: license, url: "https://huggingface.co/\(listing.repo)"),
            attribution: [listing.repo], totalBytes: quant.bytes, hashCheck: nil, files: quant.files,
            copies: nil, notes: nil)
        try m.validate()
        return m
    }
}

// MARK: - Downloads

/// The GGUF downloads: one `ModelDownloader` (resumable, background, every file checked) per model, kept across
/// launches until the model is in place.
@MainActor
final class GGUFDownloads: ObservableObject {
    static let shared = GGUFDownloads()

    @Published private(set) var snapshots: [String: ModelDownloader.Snapshot] = [:]
    @Published private(set) var manifests: [String: ModelManifest] = [:]
    /// Goes up when a model has arrived, so the lists look again.
    @Published private(set) var changes = 0

    private var downloaders: [String: ModelDownloader] = [:]
    private let saved: URL

    static let sessionPrefix = (Bundle.main.bundleIdentifier ?? "nanocode") + ".gguf-download."

    private init() {
        saved = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("gguf-downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: saved, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let m = try? ModelManifest.load(from: file) { attach(m) }
        }
    }

    /// Downloads in progress, paused or stopped (not the finished ones).
    var active: [ModelManifest] {
        manifests.values.filter { snapshots[$0.folder]?.phase != .installed }.sorted { $0.name < $1.name }
    }

    func snapshot(_ folder: String) -> ModelDownloader.Snapshot? { snapshots[folder] }

    /// The download of this repo's model, if one was started.
    func folder(repo: String, stem: String) -> String? {
        manifests.values.first { $0.repo == repo && $0.name == stem }?.folder
    }

    private func attach(_ m: ModelManifest) {
        var options = ModelDownloader.Options()
        options.baseURL = HuggingFace.base
        let identifier = Self.sessionPrefix + m.folder
        options.sessionConfiguration = {
            let config = URLSessionConfiguration.background(withIdentifier: identifier)
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
            config.allowsCellularAccess = true
            config.timeoutIntervalForResource = 14 * 24 * 3600
            return config
        }
        let d = ModelDownloader(manifest: m, documents: GGUFLibrary.documents, options: options)
        let folder = m.folder
        d.onUpdate = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.apply(folder, snapshot) }
        }
        downloaders[folder] = d
        manifests[folder] = m
        snapshots[folder] = d.snapshot
        d.restore()
    }

    private func apply(_ folder: String, _ snapshot: ModelDownloader.Snapshot) {
        let was = snapshots[folder]?.phase
        snapshots[folder] = snapshot
        if snapshot.phase == .installed, was != .installed {
            try? FileManager.default.removeItem(at: saved.appendingPathComponent(folder + ".json"))
            changes += 1
        }
    }

    func start(_ m: ModelManifest, allowCellular: Bool) -> ModelDownloader.StartResult {
        if downloaders[m.folder] == nil {
            if let data = try? JSONEncoder().encode(m) {
                try? data.write(to: saved.appendingPathComponent(m.folder + ".json"))
            }
            attach(m)
        }
        guard let d = downloaders[m.folder] else { return .failed("could not start") }
        if case .tooSmall(let needed, let free) = d.spaceDecision() { return .notEnoughSpace(needed: needed, free: free) }
        return d.start(allowCellular: allowCellular)
    }

    func pause(_ folder: String) { downloaders[folder]?.pause() }
    func resume(_ folder: String) -> ModelDownloader.StartResult { downloaders[folder]?.resume() ?? .failed("no download") }

    func cancel(_ folder: String) {
        guard let d = downloaders[folder] else { return }
        d.cancel()
        d.shutdown()
        downloaders[folder] = nil
        manifests[folder] = nil
        snapshots[folder] = nil
        try? FileManager.default.removeItem(at: saved.appendingPathComponent(folder + ".json"))
    }

    /// From the app delegate: true when the session was one of these.
    func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) -> Bool {
        guard identifier.hasPrefix(Self.sessionPrefix) else { return false }
        let folder = String(identifier.dropFirst(Self.sessionPrefix.count))
        if let d = downloaders[folder] { d.handleBackgroundEvents(completion: completion) } else { completion() }
        return true
    }
}
