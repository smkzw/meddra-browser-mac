import XCTest
import Darwin
@testable import MedDRACore

final class Mdx2Tests: XCTestCase {
    private func fixture(_ root: URL) throws -> MedDRARelease {
        let fm = FileManager.default
        for lang in ["English", "Chinese"] {
            let folder = root.appendingPathComponent("MedDRA_29_1_" + lang)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let zh = lang == "Chinese"
            let files = [
                "soc_hlgt":"10000001$10000002$\n",
                "hlgt_hlt":"10000002$10000003$\n",
                "hlt_pt":"10000003$10000004$\n",
                "smq_list":"",
                "soc": "10000001$\(zh ? "各类检查" : "Investigations")$Inv$\n",
                "hlgt": "10000002$Group$\n",
                "hlt": "10000003$High$\n",
                "pt": "10000004$\(zh ? "检查异常" : "Test abnormal")$\n",
                "llt": "10000004$\(zh ? "检查异常" : "Test abnormal")$10000004$$$$$$$Y$$\n10000005$Old$10000004$$$$$$$N$$\n",
                "mdhier": "10000004$10000003$10000002$10000001$Test$High$Group$Inv$Inv$$10000001$Y$\n"
            ]
            for (name, contents) in files {
                try contents.write(to: folder.appendingPathComponent(name + ".asc"), atomically: true, encoding: .utf8)
            }
        }
        return try XCTUnwrap(DictionaryDiscovery.scan(roots: [root]).releases.first)
    }
    func testRoundTripCodesCurrencyAndCorruptHeader() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let release = try fixture(root)
        let cache = root.appendingPathComponent("test.mdx2")
        var values = [Double]()
        try Mdx2Builder.build(release: release, destination: cache) { values.append($0.fraction) }
        let reader = try Mdx2Reader(url: cache, expectedSignature: release.sourceSignature)
        XCTAssertEqual(reader.count, 6)
        XCTAssertEqual(reader.terms(code: 10000004).count, 2)
        XCTAssertEqual(reader.terms(code: 10000004).last?.primarySOC, 10000001)
        XCTAssertEqual(reader.terms(code: 10000004).last?.parentPT, 10000004)
        XCTAssertEqual(reader.terms(code: 10000005).first?.current, false)
        XCTAssertNil(reader.term(at: -1)); XCTAssertNil(reader.term(at: reader.count))
        XCTAssertEqual(values.last, 1)
        XCTAssertEqual(values.sorted(), values)
        XCTAssertThrowsError(try Mdx2Reader(url: cache, expectedSignature: "wrong"))
        var damaged = try Data(contentsOf: cache); damaged[0] = 0
        try damaged.write(to: cache)
        XCTAssertThrowsError(try Mdx2Reader(url: cache))
    }
    func testRejectWritesInsideSourcesAndChangedSignature() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let release = try fixture(root)
        let source = try XCTUnwrap(release.directories["en"])
        XCTAssertThrowsError(try Mdx2Builder.build(release: release, destination: source.appendingPathComponent("bad.mdx2")))
        try "extra".write(to: source.appendingPathComponent("intl_ord.asc"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Mdx2Builder.build(release: release, destination: root.appendingPathComponent("test.mdx2")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("test.mdx2").path))
    }
    func testRealDictionaryReadOnlyBenchmark() throws {
        guard let rootPath = ProcessInfo.processInfo.environment["MEDDRA_BENCHMARK_ROOT"],
              let cachePath = ProcessInfo.processInfo.environment["MEDDRA_BENCHMARK_CACHE"] else {
            throw XCTSkip("Set benchmark root and mktemp cache to run licensed-dictionary benchmark")
        }
        let root = URL(fileURLWithPath: rootPath)
        let release = try XCTUnwrap(DictionaryDiscovery.scan(roots: [root]).releases.first { $0.version == "29.1" && $0.isBilingual })
        let target = URL(fileURLWithPath: cachePath).appendingPathComponent("29.1.mdx2")
        defer { try? FileManager.default.removeItem(at: target) }
        let start = CFAbsoluteTimeGetCurrent()
        try Mdx2Builder.build(release: release, destination: target)
        let built = CFAbsoluteTimeGetCurrent()
        let reader = try Mdx2Reader(url: target)
        let loaded = CFAbsoluteTimeGetCurrent()
        let size = try FileManager.default.attributesOfItem(atPath: target.path)[.size]!
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        print("MDX2_BASELINE version=\(reader.dictionaryVersion) terms=\(reader.count) bytes=\(size) build_s=\(built-start) load_ms=\((loaded-built)*1000) process_peak_rss_bytes=\(usage.ru_maxrss)")
        XCTAssertEqual(try DictionaryDiscovery.signature(directories: release.directories, synonyms: release.synonymFiles), release.sourceSignature)
    }
}
