import XCTest
@testable import ModelDownloadCore

/// The Cookbook's arithmetic: memory, fit, speed, ranking, names and links.
final class CookbookTests: XCTestCase {
    /// An iPhone 15 Pro: 8 GB, about 6 the app may use.
    let phone = Cookbook.Device(chip: "Apple A17 Pro", ramBytes: 8_000_000_000, budgetBytes: 6_000_000_000, cores: 6)

    func testMemoryIsWeightsCacheAndRuntime() {
        // 4B at Q4_K_M, 8K: 4 × 0.58 + 8e-6 × 4 × 8192 + 0.5
        XCTAssertEqual(Cookbook.neededGB(params: 4, active: nil, quant: "Q4_K_M", context: 8192), 3.082, accuracy: 0.001)
        // a mixture of experts: the cache follows the active part
        XCTAssertLessThan(Cookbook.neededGB(params: 30, active: 3, quant: "Q4_K_M", context: 32768),
                          Cookbook.neededGB(params: 30, active: nil, quant: "Q4_K_M", context: 32768))
        // a known file: its size instead of the quant's
        XCTAssertEqual(Cookbook.neededGB(fileBytes: 2_000_000_000, params: 4, quant: "Q4_K_M", context: 4096), 2.631, accuracy: 0.001)
    }

    func testFitKeepsAMarginBelowTheLimit() {
        XCTAssertEqual(Cookbook.fit(neededGB: 3, budgetGB: 6), .perfect)
        XCTAssertEqual(Cookbook.fit(neededGB: 4.5, budgetGB: 6), .good)
        XCTAssertEqual(Cookbook.fit(neededGB: 5.6, budgetGB: 6), .marginal)
        XCTAssertEqual(Cookbook.fit(neededGB: 5.8, budgetGB: 6), .tooTight)
        XCTAssertEqual(Cookbook.fit(neededGB: 1, budgetGB: 0), .tooTight)
    }

    func testBandwidthFromTheChipsName() {
        XCTAssertEqual(Cookbook.bandwidth("Apple A17 Pro GPU"), 51)
        XCTAssertEqual(Cookbook.bandwidth("Apple A18 GPU"), 60)
        XCTAssertEqual(Cookbook.bandwidth("Apple A18 Pro GPU"), 60)
        XCTAssertEqual(Cookbook.bandwidth("Apple M4 GPU"), 120)
        XCTAssertEqual(Cookbook.bandwidth("Apple GPU"), 0)
    }

    func testRankingPutsWhatFitsFirstAndHalvesTheContext() {
        let rows = Cookbook.rank(Cookbook.builtIn, device: phone, context: 8192)
        XCTAssertEqual(rows.count, Cookbook.builtIn.count)
        let firstTight = rows.firstIndex { !$0.fit.fits } ?? rows.count
        XCTAssertTrue(rows[firstTight...].allSatisfy { !$0.fit.fits }, "too tight ones come last")
        XCTAssertTrue(rows.contains { $0.model.repo == "unsloth/Qwen3-14B-GGUF" && $0.fit == .tooTight })
        // an 8B fits only with a smaller context
        let eight = rows.first { $0.model.repo == "unsloth/Qwen3-8B-GGUF" }!
        XCTAssertTrue(eight.fit.fits)
        XCTAssertEqual(eight.context, 4096)
        // never past what the model was trained for
        let big = Cookbook.rank(Cookbook.builtIn, device: phone, context: 1 << 20, search: "gemma-3-1b")
        XCTAssertEqual(big.first?.context, 32768)
        XCTAssertTrue(Cookbook.rank(Cookbook.builtIn, device: phone, context: 8192, fitsOnly: true).allSatisfy { $0.fit.fits })
    }

    func testFiltersAndSearch() {
        let coding = Cookbook.rank(Cookbook.builtIn, device: phone, context: 8192, use: .coding)
        XCTAssertFalse(coding.isEmpty)
        XCTAssertTrue(coding.allSatisfy { $0.model.use == .coding })
        XCTAssertEqual(Cookbook.rank(Cookbook.builtIn, device: phone, context: 8192, search: "coder 3b").map(\.model.repo),
                       ["Qwen/Qwen2.5-Coder-3B-Instruct-GGUF"])
        let bySize = Cookbook.rank(Cookbook.builtIn, device: phone, context: 8192, sort: .size)
        XCTAssertEqual(bySize.map(\.neededGB), bySize.map(\.neededGB).sorted())
    }

    func testNames() {
        XCTAssertEqual(Cookbook.params(fromName: "Qwen/Qwen3-30B-A3B-GGUF").0, 30)
        XCTAssertEqual(Cookbook.params(fromName: "Qwen/Qwen3-30B-A3B-GGUF").1, 3)
        XCTAssertEqual(Cookbook.params(fromName: "unsloth/gemma-3-270m-it-GGUF").0!, 0.27, accuracy: 0.001)
        XCTAssertNil(Cookbook.params(fromName: "org/no-size-GGUF").0)
        XCTAssertEqual(Cookbook.use(of: "Qwen/Qwen2.5-Coder-7B-Instruct-GGUF"), .coding)
        XCTAssertEqual(Cookbook.use(of: "unsloth/Qwen3-4B-Thinking-2507-GGUF"), .reasoning)
        XCTAssertEqual(Cookbook.use(of: "unsloth/gemma-3-4b-it-GGUF"), .general)
        XCTAssertEqual(Cookbook.Model(repo: "unsloth/Qwen3-4B-GGUF", params: 4, context: 1, use: .general).name, "Qwen3-4B")
        XCTAssertTrue(Cookbook.skipped("org/bge-embed-GGUF"))
    }

    func testRepoFromWhatWasPasted() {
        XCTAssertEqual(Cookbook.repo(from: " unsloth/Qwen3-4B-GGUF "), "unsloth/Qwen3-4B-GGUF")
        XCTAssertEqual(Cookbook.repo(from: "https://huggingface.co/unsloth/Qwen3-4B-GGUF/tree/main"), "unsloth/Qwen3-4B-GGUF")
        XCTAssertEqual(Cookbook.repo(from: "hf.co/a/b?x=1"), "a/b")
        XCTAssertNil(Cookbook.repo(from: "https://huggingface.co/models"))
        XCTAssertNil(Cookbook.repo(from: "qwen"))
        XCTAssertNil(Cookbook.repo(from: "a/b c"))
    }

    func testModelsFromHuggingFacesAPI() {
        let m = Cookbook.model(fromAPI: ["id": "unsloth/Qwen3-4B-GGUF", "downloads": 12, "lastModified": "2025-06-08T00:00:00.000Z",
                                         "gguf": ["total": 4_022_468_096, "context_length": 40960]])
        XCTAssertEqual(m?.params, 4.02)
        XCTAssertEqual(m?.context, 40960)
        XCTAssertEqual(m?.updated, "2025-06-08")
        XCTAssertEqual(m?.source, "hugging face")
        XCTAssertNil(Cookbook.model(fromAPI: ["id": "unsloth/Qwen-Image-GGUF", "pipeline_tag": "text-to-image", "gguf": ["total": 7e9]]))
        XCTAssertNil(Cookbook.model(fromAPI: ["id": "org/unsized-GGUF"]))
        // the built-in entry wins over what Update list found for the same repo
        let found = [Cookbook.Model(repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF", params: 99, context: 1, use: .coding),
                     Cookbook.Model(repo: "org/New-2B-GGUF", params: 2, context: 8192, use: .general)]
        let all = Cookbook.catalog(found: found)
        XCTAssertEqual(all.count, Cookbook.builtIn.count + 1)
        XCTAssertEqual(all.first { $0.repo == "unsloth/Qwen3-4B-Instruct-2507-GGUF" }?.params, 4.02)
    }

    func testTheSameModelFromMoreMakersIsOne() {
        let found = [
            Cookbook.Model(repo: "ggml-org/Qwen3.5-4B-GGUF", params: 4.2, context: 8192, use: .general, downloads: 10, source: "hugging face"),
            Cookbook.Model(repo: "bartowski/Qwen_Qwen3.5-4B-GGUF", params: 4.3, context: 8192, use: .general, downloads: 50, source: "hugging face"),
            Cookbook.Model(repo: "bartowski/google_gemma-9-2b-it-GGUF", params: 2, context: 8192, use: .general, downloads: 5, source: "hugging face"),
            Cookbook.Model(repo: "ggml-org/gemma-9-2b-it-GGUF", params: 2, context: 8192, use: .general, downloads: 7, source: "hugging face"),
            Cookbook.Model(repo: "Qwen/Qwen3.5-4B-Instruct-GGUF", params: 4.2, context: 8192, use: .general, source: "hugging face"),
        ]
        let all = Cookbook.catalog(found: found)
        // the built-in unsloth one stays, the others are its sources
        let qwen = all.filter { $0.key == "qwen3.5-4b" }
        XCTAssertEqual(qwen.count, 1)
        XCTAssertEqual(qwen.first?.repo, "unsloth/Qwen3.5-4B-GGUF")
        XCTAssertEqual(qwen.first?.others, ["ggml-org/Qwen3.5-4B-GGUF", "bartowski/Qwen_Qwen3.5-4B-GGUF"])
        // only found ones: ggml-org before bartowski, the downloads of both
        let gemma = all.filter { $0.key == "gemma-9-2b-it" }
        XCTAssertEqual(gemma.map(\.repo), ["ggml-org/gemma-9-2b-it-GGUF"])
        XCTAssertEqual(gemma.first?.others, ["bartowski/google_gemma-9-2b-it-GGUF"])
        XCTAssertEqual(gemma.first?.downloads, 12)
        // a different model stays apart
        XCTAssertTrue(all.contains { $0.repo == "Qwen/Qwen3.5-4B-Instruct-GGUF" })
        XCTAssertEqual(all.count, Cookbook.builtIn.count + 2)
        // searching finds it by any maker
        let phone = Cookbook.Device(chip: "Apple A17 Pro", ramBytes: 8_000_000_000, budgetBytes: 6_000_000_000, cores: 6)
        XCTAssertEqual(Cookbook.rank(all, device: phone, context: 8192, search: "bartowski gemma-9").map(\.model.repo), ["ggml-org/gemma-9-2b-it-GGUF"])
        // the saved list has no others in it, and reads back
        let data = try! JSONEncoder().encode([qwen[0]])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("others"))
        XCTAssertEqual(try! JSONDecoder().decode([Cookbook.Model].self, from: data).first?.repo, "unsloth/Qwen3.5-4B-GGUF")
    }
}
