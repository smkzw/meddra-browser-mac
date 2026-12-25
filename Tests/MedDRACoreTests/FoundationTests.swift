import XCTest
@testable import MedDRACore

final class FoundationTests: XCTestCase {
    func testVersionParsing() {
        XCTAssertEqual(DictionaryDiscovery.inferVersion(URL(fileURLWithPath: "/tmp/MedDRA_29_1_English/MedAscii")), "29.1")
        XCTAssertEqual(DictionaryDiscovery.inferVersion(URL(fileURLWithPath: "/tmp/ascii-290")), "29.0")
        XCTAssertNil(DictionaryDiscovery.inferVersion(URL(fileURLWithPath: "/tmp/unknown")))
        XCTAssertNil(DictionaryDiscovery.inferVersion(URL(fileURLWithPath: "/tmp/12345678-29-1abc-def0/MDB4/meddra_synonym_english.asc")))
    }

    func testReadOnlyBilingualDiscoveryAndSignature() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (lang, term) in [("English", "Investigations"), ("Chinese", "各类检查")] {
            let folder = root.appendingPathComponent("MedDRA_29_1_" + lang)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "10022891$\(term)$Inv$\n".write(to: folder.appendingPathComponent("soc.asc"), atomically: true, encoding: .utf8)
            try "10000001$测试$10000001$$$$$$$Y$$\n".write(to: folder.appendingPathComponent("llt.asc"), atomically: true, encoding: .utf8)
        }
        let first = try DictionaryDiscovery.scan(roots: [root])
        XCTAssertEqual(first.releases.count, 1)
        XCTAssertTrue(first.releases[0].isBilingual)
        XCTAssertEqual(first.releases[0].sourceSignature.count, 64)
        XCTAssertEqual(first.releases, try DictionaryDiscovery.scan(roots: [root]).releases)
        XCTAssertTrue(try DictionaryDiscovery.scan(roots: [root], maxDirectories: 1).limitReached)
        XCTAssertTrue(try DictionaryDiscovery.scan(roots: [root], maxDepth: 0).releases.isEmpty)
    }

    func testGeneratedTokensHaveNoDrift() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", root.appendingPathComponent("scripts/sync_tokens.py").path, "--check"]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
