import Foundation

/// The Cookbook's arithmetic, as nanocode's (nanokit/cookbook.py, an adaptation of llmfit), for this iPhone or iPad:
/// the memory a model needs, how that sits in the memory the app may use, the speed to expect, and a score to rank
/// models by. Everything is an estimate. No phone needed: `swift test` runs it on a Mac.
public enum Cookbook {
    public enum Use: String, CaseIterable, Codable, Sendable {
        case general, coding, reasoning
        public var label: String { rawValue.capitalized }
    }

    /// How a model sits in the memory the app may use, best first.
    public enum Fit: Int, Comparable, Sendable {
        case perfect, good, marginal, tooTight
        public static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .perfect: return "perfect"
            case .good: return "good"
            case .marginal: return "marginal"
            case .tooTight: return "too tight"
            }
        }
        public var fits: Bool { self != .tooTight }
    }

    /// A model to offer: a Hugging Face repo of GGUF files.
    public struct Model: Codable, Hashable, Identifiable, Sendable {
        public let repo: String
        /// Billions of parameters, and the active ones of a mixture of experts.
        public let params: Double
        public let active: Double?
        /// The longest context it was trained for.
        public let context: Int
        public let use: Use
        public var downloads: Int
        /// yyyy-mm-dd
        public var updated: String
        /// "built-in" or "hugging face" (what Update list found)
        public var source: String
        /// The same model from other makers (merged into this one by the catalog), best first.
        public var others: [String] = []

        /// What's saved (others is worked out again each time).
        enum CodingKeys: String, CodingKey { case repo, params, active, context, use, downloads, updated, source }

        public var id: String { repo }
        /// Every repo it can be downloaded from: this one, then the others.
        public var repos: [String] { [repo] + others }
        /// The model itself, whoever packed it: "qwen3.5-4b" for unsloth/Qwen3.5-4B-GGUF, ggml-org/Qwen3.5-4B-GGUF
        /// and bartowski/Qwen_Qwen3.5-4B-GGUF (bartowski puts the original maker in front, with an underscore).
        public var key: String {
            var n = name.lowercased()
            if let r = n.range(of: #"^[a-z-]+_"#, options: .regularExpression), r.upperBound < n.endIndex { n.removeSubrange(r) }
            return n.replacingOccurrences(of: "_", with: "-")
        }
        public var owner: String { String(repo.split(separator: "/").first ?? "") }
        /// "Qwen3-4B-Instruct-2507" from "unsloth/Qwen3-4B-Instruct-2507-GGUF"
        public var name: String {
            var n = String(repo.split(separator: "/").last ?? "")
            for tail in ["-GGUF", "_GGUF", "-gguf", ".gguf"] where n.hasSuffix(tail) { n = String(n.dropLast(tail.count)) }
            return n
        }

        public init(repo: String, params: Double, active: Double? = nil, context: Int, use: Use,
                    downloads: Int = 0, updated: String = "", source: String = "built-in") {
            self.repo = repo; self.params = params; self.active = active; self.context = context; self.use = use
            self.downloads = downloads; self.updated = updated; self.source = source
        }
    }

    /// The machine: what the Cookbook shows as chips, and what it ranks for.
    public struct Device: Equatable, Sendable {
        /// "Apple A17 Pro"
        public var chip: String
        public var ramBytes: UInt64
        /// What the app may use in all (iOS stops an app past it).
        public var budgetBytes: UInt64
        public var cores: Int
        public init(chip: String, ramBytes: UInt64, budgetBytes: UInt64, cores: Int) {
            self.chip = chip; self.ramBytes = ramBytes; self.budgetBytes = budgetBytes; self.cores = cores
        }
        public var bandwidth: Double { Cookbook.bandwidth(chip) }
        public var budgetGB: Double { Double(budgetBytes) / 1e9 }
    }

    /// One model ranked for the device.
    public struct Row: Identifiable, Sendable {
        public let model: Model
        public let quant: String
        /// The context it fits with (the one asked for, or less).
        public let context: Int
        public let neededGB: Double
        public let fit: Fit
        public let tokensPerSecond: Double
        public let score: Double
        public var id: String { model.repo }
    }

    public enum Sort: String, CaseIterable, Sendable {
        case score, speed, size, newest
        public var label: String {
            switch self {
            case .score: return "Score"
            case .speed: return "Speed"
            case .size: return "Memory"
            case .newest: return "Newest"
            }
        }
    }

    // MARK: The numbers (nanocode's, with phone targets)

    /// Bytes a parameter at a quantization, with the file's overhead.
    static let quantBPP: [String: Double] = ["F16": 2.0, "BF16": 2.0, "Q8_0": 1.05, "Q6_K": 0.80, "Q5_K_M": 0.68,
                                            "Q4_K_M": 0.58, "Q4_0": 0.58, "IQ4_XS": 0.55, "Q3_K_M": 0.48, "Q2_K": 0.37]
    /// Bytes a parameter read for each token.
    static let quantBytes: [String: Double] = ["F16": 2.0, "BF16": 2.0, "Q8_0": 1.0, "Q6_K": 0.75, "Q5_K_M": 0.63,
                                              "Q4_K_M": 0.5, "Q4_0": 0.5, "IQ4_XS": 0.48, "Q3_K_M": 0.42, "Q2_K": 0.32]
    static let quantPenalty: [String: Double] = ["Q2_K": -12, "Q3_K_M": -8, "IQ4_XS": -6, "Q4_K_M": -5, "Q4_0": -5,
                                                "Q5_K_M": -2, "Q6_K": -1]
    /// The quants to pick from (smallest first).
    public static let quants = ["Q3_K_M", "Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"]

    /// Memory bandwidth in GB/s of Apple's chips (iPhones' A, iPads' M), matched in the GPU's name.
    static let bandwidths: [String: Double] = [
        "a12": 34, "a13": 34, "a14": 34, "a15": 34, "a16": 51, "a17 pro": 51, "a17": 51, "a18 pro": 60, "a18": 60,
        "a19 pro": 76, "a19": 68, "m1": 68, "m2": 100, "m3": 100, "m4": 120, "m5": 153]
    /// Tokens a second that feel quick, by use (a phone's: half nanocode's).
    static let speedTarget: [Use: Double] = [.general: 20, .coding: 20, .reasoning: 12]
    /// quality, speed, fit, context
    static let weights: [Use: (Double, Double, Double, Double)] = [
        .general: (0.45, 0.30, 0.15, 0.10), .coding: (0.50, 0.20, 0.15, 0.15), .reasoning: (0.55, 0.15, 0.15, 0.15)]
    static let contextTarget: [Use: Int] = [.general: 4096, .coding: 8192, .reasoning: 8192]
    /// The smallest context the app runs a model with.
    public static let minContext = 4096

    public static func bandwidth(_ chip: String) -> Double {
        let low = chip.lowercased()
        for key in bandwidths.keys.sorted(by: { $0.count > $1.count }) {
            if low.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: key) + #"\b"#, options: .regularExpression) != nil {
                return bandwidths[key]!
            }
        }
        return 0
    }

    /// GB for the weights at the quant, the context's KV cache, and the runtime.
    public static func neededGB(params: Double, active: Double?, quant: String, context: Int) -> Double {
        params * (quantBPP[quant] ?? 0.58) + kvGB(params: active ?? params, context: context) + 0.5
    }

    /// GB for a file of a known size: the file, the context's KV cache, and the runtime.
    public static func neededGB(fileBytes: Int64, params: Double?, quant: String?, context: Int) -> Double {
        let gb = Double(fileBytes) / 1e9
        let p = params ?? gb / (quant.flatMap { quantBPP[$0.uppercased()] } ?? 0.58)
        return gb + kvGB(params: p, context: context) + 0.5
    }

    static func kvGB(params: Double, context: Int) -> Double { 0.000008 * params * Double(context) }

    /// The memory is shared by CPU and GPU, and iOS stops an app that goes past its limit: a margin is kept.
    public static func fit(neededGB: Double, budgetGB: Double) -> Fit {
        guard budgetGB > 0 else { return .tooTight }
        let ratio = neededGB / budgetGB
        return ratio <= 0.5 ? .perfect : ratio <= 0.78 ? .good : ratio <= 0.95 ? .marginal : .tooTight
    }

    /// Reading the weights for each token is what limits a phone: bandwidth over the bytes read.
    public static func tokensPerSecond(params: Double, active: Double?, quant: String, bandwidth: Double) -> Double {
        let bw = bandwidth > 0 ? bandwidth : 50
        let gb = (active ?? params) * (quantBytes[quant] ?? 0.5)
        return bw / max(gb, 0.05) * 0.55 * (active != nil ? 0.8 : 1)
    }

    public static func quality(_ m: Model, quant: String) -> Double {
        let p = m.params, name = m.repo.lowercased()
        var base: Double = p < 1 ? 30 : p < 3 ? 45 : p < 7 ? 60 : p < 10 ? 75 : p < 20 ? 82 : p < 40 ? 89 : 95
        base += name.contains("qwen") ? 2 : name.contains("deepseek") ? 3 : name.contains("llama") ? 2
            : (name.contains("mistral") || name.contains("gemma")) ? 1 : 0
        base += (name.contains("qwen3") || name.contains("qwen4")) ? 4 : name.contains("qwen2.5") ? 2 : 0
        base += quantPenalty[quant] ?? 0
        return max(0, min(100, base))
    }

    /// Every model, how it fits the device at the context asked for (halved, down to 4K, until it fits), best first.
    public static func rank(_ models: [Model], device: Device, context: Int, quant: String = "Q4_K_M", use: Use? = nil,
                            search: String = "", fitsOnly: Bool = false, sort: Sort = .score) -> [Row] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let budget = device.budgetGB
        let bandwidth = device.bandwidth          // looked up once, not for every model
        var rows: [Row] = []
        for m in models where m.params > 0 {
            if let use, m.use != use { continue }
            if !words.allSatisfy({ w in (m.repos.joined(separator: " ") + " " + m.use.rawValue).lowercased().contains(w) || numberMatches(w, m) }) { continue }
            let wanted = max(minContext, min(context, m.context))
            var c = wanted
            var need = neededGB(params: m.params, active: m.active, quant: quant, context: c)
            while fit(neededGB: need, budgetGB: budget) == .tooTight, c / 2 >= minContext {
                c /= 2
                need = neededGB(params: m.params, active: m.active, quant: quant, context: c)
            }
            let level = fit(neededGB: need, budgetGB: budget)
            if level == .tooTight {
                if !fitsOnly {
                    rows.append(Row(model: m, quant: quant, context: wanted,
                                    neededGB: neededGB(params: m.params, active: m.active, quant: quant, context: wanted),
                                    fit: .tooTight, tokensPerSecond: 0, score: 0))
                }
                continue
            }
            let tps = tokensPerSecond(params: m.params, active: m.active, quant: quant, bandwidth: bandwidth)
            let qual = quality(m, quant: quant)
            let speed = min(100, tps / (speedTarget[m.use] ?? 20) * 100)
            let ratio = need / budget
            let fitScore = ratio <= 0.5 ? 60 + ratio / 0.5 * 40 : ratio <= 0.78 ? 100 : ratio <= 0.9 ? 70 : 50
            let target = contextTarget[m.use] ?? 4096
            let ctxScore: Double = c >= target ? 100 : c >= target / 2 ? 70 : 30
            let w = weights[m.use] ?? weights[.general]!
            let score = qual * w.0 + speed * w.1 + fitScore * w.2 + ctxScore * w.3
            rows.append(Row(model: m, quant: quant, context: c, neededGB: need, fit: level, tokensPerSecond: tps, score: score))
        }
        switch sort {
        case .score: rows.sort { ($0.fit.fits ? 1 : 0, $0.score, -$0.neededGB) > ($1.fit.fits ? 1 : 0, $1.score, -$1.neededGB) }
        case .speed: rows.sort { ($0.tokensPerSecond, $0.score) > ($1.tokensPerSecond, $1.score) }
        case .size: rows.sort { $0.neededGB < $1.neededGB }
        case .newest: rows.sort { ($0.model.updated, $0.score) > ($1.model.updated, $1.score) }
        }
        return rows
    }

    /// "4b" finds models of about 4 billion parameters.
    static func numberMatches(_ word: String, _ m: Model) -> Bool {
        guard word.hasSuffix("b"), let n = Double(word.dropLast()) else { return false }
        return abs(n - m.params) <= max(0.6, m.params * 0.15)
    }

    // MARK: Names

    /// (total, active) billions from a name like Qwen3-30B-A3B, gemma-3-270m or SmolLM3-3B.
    public static func params(fromName repo: String) -> (Double?, Double?) {
        let name = String(repo.split(separator: "/").last ?? "")
        func first(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: name).map { String(name[$0]) } ?? "" }
        }
        guard let t = first(#"(?<![\w.])(\d+(?:\.\d+)?)\s*([bm])(?![a-z0-9])"#) ?? first(#"(\d+(?:\.\d+)?)([bm])(?![a-z0-9])"#),
              let n = Double(t[1]) else { return (nil, nil) }
        let total = t[2].lowercased() == "m" ? n / 1000 : n
        let active = first(#"[-_]a(\d+(?:\.\d+)?)b(?![a-z0-9])"#).flatMap { Double($0[1]) }
        return (total, active)
    }

    public static func use(of repo: String) -> Use {
        let low = repo.lowercased()
        if low.contains("coder") || low.contains("devstral") || low.contains("codestral") { return .coding }
        if low.range(of: #"r1|reason|thinking|qwq|gpt-oss"#, options: .regularExpression) != nil { return .reasoning }
        return .general
    }

    /// Repos that aren't a model to chat with.
    public static func skipped(_ repo: String) -> Bool {
        repo.range(of: #"lora|adapter|embed|rerank|guard|reward|-base\b|eagle|draft|mmproj|tts|whisper|ocr|vae|diffusion"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "org/model" from what was typed or pasted: the repo itself, or a link to it (huggingface.co/org/model/…).
    public static func repo(from text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: #"^(https?://)?(www\.)?(huggingface\.co|hf\.co)/"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        let parts = t.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let repo = parts[0] + "/" + parts[1].split(separator: "?").first.map(String.init).orEmpty
        guard repo.range(of: #"^[\w.-]+/[\w.-]+$"#, options: .regularExpression) != nil,
              !["models", "spaces", "datasets"].contains(parts[0]) else { return nil }
        return repo
    }

    // MARK: The built-in list

    /// Good models that run on a phone (and a few for iPads with more memory), each checked on Hugging Face:
    /// parameters and context from the GGUF files themselves. Update list adds what model makers put out since.
    public static let builtIn: [Model] = [
        Model(repo: "unsloth/Qwen3.5-2B-GGUF", params: 1.88, context: 262144, use: .general, updated: "2026-03-02"),
        Model(repo: "unsloth/Qwen3.5-4B-GGUF", params: 4.21, context: 262144, use: .general, updated: "2026-03-02"),
        Model(repo: "unsloth/Qwen3.5-9B-GGUF", params: 8.95, context: 262144, use: .general, updated: "2026-03-02"),
        Model(repo: "unsloth/Qwen3-0.6B-GGUF", params: 0.6, context: 40960, use: .general, updated: "2025-06-23"),
        Model(repo: "unsloth/Qwen3-1.7B-GGUF", params: 1.72, context: 40960, use: .general, updated: "2025-06-08"),
        Model(repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF", params: 4.02, context: 262144, use: .general, updated: "2025-08-20"),
        Model(repo: "unsloth/Qwen3-4B-Thinking-2507-GGUF", params: 4.02, context: 262144, use: .reasoning, updated: "2025-09-11"),
        Model(repo: "unsloth/Qwen3-8B-GGUF", params: 8.19, context: 40960, use: .general, updated: "2025-06-08"),
        Model(repo: "unsloth/Qwen3-14B-GGUF", params: 14.77, context: 40960, use: .general, updated: "2025-06-08"),
        Model(repo: "unsloth/gemma-4-E2B-it-GGUF", params: 4.65, context: 131072, use: .general, updated: "2026-07-17"),
        Model(repo: "unsloth/gemma-4-E4B-it-GGUF", params: 7.52, context: 131072, use: .general, updated: "2026-07-17"),
        Model(repo: "unsloth/gemma-3n-E2B-it-GGUF", params: 4.46, context: 32768, use: .general, updated: "2025-07-17"),
        Model(repo: "unsloth/gemma-3n-E4B-it-GGUF", params: 6.87, context: 32768, use: .general, updated: "2025-06-30"),
        Model(repo: "unsloth/gemma-3-1b-it-GGUF", params: 1.0, context: 32768, use: .general, updated: "2025-05-09"),
        Model(repo: "unsloth/gemma-3-4b-it-GGUF", params: 3.88, context: 131072, use: .general, updated: "2025-08-14"),
        Model(repo: "unsloth/gemma-3-12b-it-GGUF", params: 11.77, context: 131072, use: .general, updated: "2025-08-14"),
        Model(repo: "unsloth/Llama-3.2-1B-Instruct-GGUF", params: 1.24, context: 131072, use: .general, updated: "2025-05-09"),
        Model(repo: "unsloth/Llama-3.2-3B-Instruct-GGUF", params: 3.21, context: 131072, use: .general, updated: "2025-11-08"),
        Model(repo: "unsloth/Phi-4-mini-instruct-GGUF", params: 3.84, context: 131072, use: .general, updated: "2025-03-03"),
        Model(repo: "unsloth/SmolLM3-3B-GGUF", params: 3.08, context: 65536, use: .general, updated: "2025-07-08"),
        Model(repo: "LiquidAI/LFM2-1.2B-GGUF", params: 1.17, context: 128000, use: .general, updated: "2026-03-30"),
        Model(repo: "LiquidAI/LFM2-2.6B-GGUF", params: 2.57, context: 128000, use: .general, updated: "2026-03-30"),
        Model(repo: "ibm-granite/granite-3.3-2b-instruct-GGUF", params: 2.53, context: 131072, use: .general, updated: "2025-04-16"),
        Model(repo: "Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF", params: 1.78, context: 32768, use: .coding, updated: "2024-11-12"),
        Model(repo: "Qwen/Qwen2.5-Coder-3B-Instruct-GGUF", params: 3.4, context: 32768, use: .coding, updated: "2024-11-11"),
        Model(repo: "Qwen/Qwen2.5-Coder-7B-Instruct-GGUF", params: 7.62, context: 131072, use: .coding, updated: "2024-11-12"),
        Model(repo: "unsloth/DeepSeek-R1-Distill-Qwen-1.5B-GGUF", params: 1.78, context: 131072, use: .reasoning, updated: "2025-04-19"),
        Model(repo: "unsloth/DeepSeek-R1-0528-Qwen3-8B-GGUF", params: 8.19, context: 131072, use: .reasoning, updated: "2025-06-16"),
    ]

    /// The built-in list with what Update list found (the built-in entry wins for a repo in both).
    /// The same model from more makers is one entry: the built-in one, else the preferred maker's (see `makerRank`),
    /// else the most downloaded; the rest are its `others`, and its downloads are all of theirs.
    public static func catalog(found: [Model]) -> [Model] {
        let known = Set(builtIn.map { $0.repo.lowercased() })
        let all = builtIn + found.filter { !known.contains($0.repo.lowercased()) && !skipped($0.repo) && $0.params > 0 }
        var order: [String] = []
        var groups: [String: [Model]] = [:]
        for m in all {
            if groups[m.key] == nil { order.append(m.key) }
            groups[m.key, default: []].append(m)
        }
        return order.map { key in
            let group = groups[key]!.sorted { a, b in
                let ra = (a.source == "built-in" ? 0 : 1, makerRank(a.owner), -a.downloads)
                let rb = (b.source == "built-in" ? 0 : 1, makerRank(b.owner), -b.downloads)
                return ra < rb
            }
            var first = group[0]
            first.others = group.dropFirst().map(\.repo)
            if group.count > 1, first.source != "built-in" { first.downloads = group.reduce(0) { $0 + $1.downloads } }
            return first
        }
    }

    /// Whose GGUF files to offer first: unsloth's (most of the built-in list), the model's own maker's, ggml-org's,
    /// then anyone else's, bartowski's last (its names carry the maker in front).
    static func makerRank(_ owner: String) -> Int {
        switch owner.lowercased() {
        case "unsloth": return 0
        case "qwen", "google", "liquidai", "ibm-granite", "huggingfacetb", "microsoft", "meta-llama", "mistralai",
             "deepseek-ai": return 1
        case "ggml-org": return 2
        case "bartowski": return 4
        default: return 3
        }
    }

    /// Hugging Face's pipelines that aren't chat (pictures, speech, embeddings…), as nanocode skips them.
    static let skippedPipelines: Set<String> = [
        "text-to-image", "image-to-image", "image-to-video", "text-to-video", "text-to-speech", "text-to-audio",
        "automatic-speech-recognition", "feature-extraction", "sentence-similarity", "image-classification",
        "zero-shot-image-classification", "image-feature-extraction", "time-series-forecasting", "unconditional-image-generation"]

    /// One model from Hugging Face's API (`api/models?…&expand[]=gguf…`): nil when it can't be sized or isn't chat.
    public static func model(fromAPI it: [String: Any]) -> Model? {
        guard let id = it["id"] as? String, !skipped(id),
              !skippedPipelines.contains(it["pipeline_tag"] as? String ?? "") else { return nil }
        let gguf = it["gguf"] as? [String: Any]
        var (params, active) = Cookbook.params(fromName: id)
        if let total = (gguf?["total"] as? NSNumber)?.doubleValue, total > 0 { params = total / 1e9 }
        guard let p = params, p > 0.1 else { return nil }
        let ctx = (gguf?["context_length"] as? NSNumber)?.intValue ?? 32768
        return Model(repo: id, params: (p * 100).rounded() / 100, active: active, context: ctx, use: use(of: id),
                     downloads: (it["downloads"] as? NSNumber)?.intValue ?? 0,
                     updated: String(((it["lastModified"] as? String) ?? "").prefix(10)), source: "hugging face")
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
