import Foundation
import Metal
import SwiftUI

/// The Cookbook's state on this iPhone: the hardware it ranks for, the models Update list found on Hugging Face
/// (kept in Application Support, looked for again once a day when the Cookbook opens), and the downloads to use as
/// soon as they're in (Download & use).
@MainActor
final class CookbookStore: ObservableObject {
    static let shared = CookbookStore()

    @Published private(set) var found: [Cookbook.Model] = []
    @Published private(set) var fetchedAt: Date?
    @Published private(set) var updating = false
    @Published var problem: String?

    /// Download & use: download folder → the context to run it with (0: as it is).
    private static let pendingKey = "nanolocal.cookbook.useWhenReady"
    private let file: URL

    private init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cookbook-catalog.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            found = saved.models
            fetchedAt = saved.fetchedAt
        }
    }

    private struct Saved: Codable {
        let fetchedAt: Date
        let models: [Cookbook.Model]
    }

    var catalog: [Cookbook.Model] { Cookbook.catalog(found: found) }

    /// The model the catalog has for a repo (its size and context), if it has one.
    func model(_ repo: String) -> Cookbook.Model? {
        let r = repo.lowercased()
        return catalog.first { $0.repos.contains { $0.lowercased() == r } }
    }

    // MARK: This device

    /// This device, looked up once (Rescan looks again).
    private static var known: Cookbook.Device?
    static func device(rescan: Bool = false) -> Cookbook.Device {
        if !rescan, let known { return known }
        let d = lookUp()
        known = d
        return d
    }

    /// The chip (from the GPU's name, or the model number), the memory, what the app may use, the cores.
    private static func lookUp() -> Cookbook.Device {
        var chip = (MTLCreateSystemDefaultDevice()?.name ?? "").replacingOccurrences(of: " GPU", with: "")
        if Cookbook.bandwidth(chip) == 0, let guess = chipFromModel() { chip = "Apple " + guess }
        if chip.isEmpty { chip = "Apple GPU" }
        return Cookbook.Device(chip: chip, ramBytes: ProcessInfo.processInfo.physicalMemory,
                               budgetBytes: GGUFLibrary.appLimitBytes, cores: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// "iPhone16,1" → "A17 Pro": by the model number's major part (close enough to pick a bandwidth).
    static func modelIdentifier() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func chipFromModel() -> String? {
        let id = modelIdentifier()
        guard id.hasPrefix("iPhone"), let major = Int(id.dropFirst(6).split(separator: ",").first ?? "") else { return nil }
        let minor = Int(id.split(separator: ",").last ?? "") ?? 0
        switch major {
        case ..<13: return nil
        case 13: return "A14"
        case 14: return "A15"
        case 15: return "A16"
        case 16: return "A17 Pro"
        case 17: return minor <= 2 ? "A18 Pro" : "A18"
        default: return minor <= 2 || minor == 4 ? "A19 Pro" : "A19"
        }
    }

    // MARK: Update list

    /// Model makers whose GGUF repos Update list looks at (their trending ones).
    static let makers = ["unsloth", "ggml-org", "Qwen", "LiquidAI", "google", "ibm-granite", "HuggingFaceTB", "microsoft", "bartowski"]

    /// Once a day, when the Cookbook opens.
    func refreshIfOld() {
        if let fetchedAt, Date().timeIntervalSince(fetchedAt) < 86400 { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !updating else { return }
        updating = true
        problem = nil
        defer { updating = false }
        var models: [String: Cookbook.Model] = [:]
        var errors: [String] = []
        await withTaskGroup(of: (String, Result<[Cookbook.Model], Error>).self) { group in
            for maker in Self.makers {
                group.addTask {
                    do { return (maker, .success(try await Self.trending(maker))) } catch { return (maker, .failure(error)) }
                }
            }
            for await (maker, result) in group {
                switch result {
                case .success(let list): for m in list where models[m.repo] == nil { models[m.repo] = m }
                case .failure(let e): errors.append("\(maker): \(e.localizedDescription)")
                }
            }
        }
        if models.isEmpty, let first = errors.first {
            problem = "Couldn't reach Hugging Face: " + first
            return
        }
        // nothing bigger than an iPad could run
        found = models.values.filter { $0.params <= 40 }.sorted { $0.downloads > $1.downloads }
        fetchedAt = Date()
        if let data = try? JSONEncoder().encode(Saved(fetchedAt: fetchedAt!, models: found)) {
            try? data.write(to: file, options: .atomic)
        }
    }

    private nonisolated static func trending(_ maker: String) async throws -> [Cookbook.Model] {
        var c = URLComponents(url: HuggingFace.base.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "author", value: maker), URLQueryItem(name: "filter", value: "gguf"),
                        URLQueryItem(name: "sort", value: "trendingScore"), URLQueryItem(name: "direction", value: "-1"),
                        URLQueryItem(name: "limit", value: "30")]
            + ["gguf", "downloads", "lastModified", "pipeline_tag"].map { URLQueryItem(name: "expand[]", value: $0) }
        var request = URLRequest(url: c.url!, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw HuggingFace.Problem.http(code) }
        let list = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return list.compactMap(Cookbook.model(fromAPI:))
    }

    // MARK: Download & use

    private var pending: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Self.pendingKey) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.pendingKey) }
    }

    /// Use this download in the chat once it's in, with this context (0: the one set now). Only the last one asked
    /// for: two Download & use in a row would switch the chat twice, so the earlier one stays only a download.
    func useWhenReady(folder: String, context: Int) {
        pending = [folder: context]
        objectWillChange.send()
    }

    func isPending(_ folder: String) -> Bool { pending[folder] != nil }

    func forget(_ folder: String) {
        var p = pending
        guard p[folder] != nil else { return }
        p[folder] = nil
        pending = p
        objectWillChange.send()
    }

    /// A download arrived: if it was Download & use, the chat switches to it (once it's free to).
    func useArrived(_ chat: ChatSession) {
        let p = pending
        guard !p.isEmpty else { return }
        for model in chat.ggufModels {
            guard let folder = model.folder, let context = p[folder] else { continue }
            let setContext = context > 0 && GGUFSettings.contextChoices.contains(context) && context != GGUFSettings.contextTokens
            if chat.gguf == model {
                // the chat took it already (the first model on the phone is used by itself): only the context
                if setContext { chat.setGGUFContext(context) }
                forget(folder)
                continue
            }
            guard chat.phase != .generating, chat.phase != .loading else { return }
            if setContext { UserDefaults.standard.set(context, forKey: GGUFSettings.contextKey) }
            chat.switchModel(to: model)
            forget(folder)
            return
        }
        // pending downloads that were cancelled are let go
        let live = Set(GGUFDownloads.shared.manifests.keys)
        for folder in p.keys where !live.contains(folder) && !chat.ggufModels.contains(where: { $0.folder == folder }) {
            forget(folder)
        }
    }
}
