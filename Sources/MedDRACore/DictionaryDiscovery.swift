import Foundation
import CryptoKit

public struct MedDRARelease: Codable, Equatable, Sendable {
    public let version: String
    public let directories: [String: URL]
    public let synonymFiles: [URL]
    public let sourceSignature: String
    public enum LanguageKind: String, Sendable {
        case chinese = "中文", english = "英文", bilingual = "中英双语", unknown = "语种未知"
    }
    public var languageDisplayLabel: String { languageKind.rawValue }
    public var languageKind: LanguageKind {
        if isBilingual { return .bilingual }
        if directories["zh"] != nil { return .chinese }
        return directories["en"] == nil ? .unknown : .english
    }
    public var isBilingual: Bool { directories["zh"] != nil && directories["en"] != nil }
}

public struct DiscoveryResult: Sendable {
    public let releases: [MedDRARelease]
    public let warnings: [String]
    public let visitedDirectories: Int
    public let limitReached: Bool
}

public enum DictionaryDiscovery {
    public static let sourceNames = ["soc", "hlgt", "hlt", "pt", "llt", "soc_hlgt", "hlgt_hlt", "hlt_pt", "mdhier", "intl_ord", "smq_list", "smq_content", "meddra_release"]

    public static let sharedRoots: [URL] = {
        let root = URL(fileURLWithPath: "/Users/Shared/PersonalAppData/MedDRA", isDirectory: true)
        return [root.appending(path: "dictionaries"), root.appending(path: "data"), root]
    }()

    /// Keep explicit sources authoritative. Never persist a fallback as a user-selected root.
    public static func scanWithFallback(roots: [URL], fallback: [URL] = sharedRoots) throws -> DiscoveryResult {
        let primary = try scan(roots: roots)
        guard primary.releases.isEmpty else { return primary }
        for root in fallback where FileManager.default.isReadableFile(atPath: root.path) {
            let result = try scan(roots: [root])
            if !result.releases.isEmpty {
                return DiscoveryResult(releases: result.releases, warnings: primary.warnings + result.warnings,
                    visitedDirectories: primary.visitedDirectories + result.visitedDirectories,
                    limitReached: primary.limitReached || result.limitReached)
            }
        }
        return primary
    }

    /// Bounded, deterministic, read-only BFS. Symlink directories are not traversed.
    /// Duplicate language/version sources are reported and the first sorted path wins.
    public static func scan(roots: [URL], maxDirectories: Int = 4_000, maxDepth: Int = 6) throws -> DiscoveryResult {
        let fm = FileManager.default
        var queue = roots.map { ($0.standardizedFileURL, 0) }
        var cursor = 0, seen = Set<String>(), warnings = [String]()
        var releases = [String: [String: URL]](), synonyms = [URL]()
        while cursor < queue.count && seen.count < max(0, maxDirectories) {
            let (url, depth) = queue[cursor]; cursor += 1
            guard depth <= maxDepth, seen.insert(url.path).inserted else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
                warnings.append("无法检查路径：\(url.path)"); continue
            }
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]).sorted { $0.path < $1.path }
            } catch { warnings.append("无法读取目录：\(url.path)"); continue }
            let names = Set(children.map(\.lastPathComponent))
            synonyms += children.filter { $0.lastPathComponent.lowercased().contains("synonym") && $0.pathExtension.lowercased() == "asc" }
            if names.contains("soc.asc") && names.contains("llt.asc") {
                let metadata = try? String(contentsOf: url.appendingPathComponent("meddra_release.asc"), encoding: .utf8)
                let declared = metadata?.split(separator: "$", omittingEmptySubsequences: false).first.map(String.init)
                guard let version = declared.flatMap({ inferVersion(URL(fileURLWithPath: "/" + $0)) }) ?? inferVersion(url) else { warnings.append("版本不明确：\(url.path)"); continue }
                guard let source = try? String(contentsOf: url.appendingPathComponent("soc.asc"), encoding: .utf8),
                      !source.isEmpty, fm.isReadableFile(atPath:url.appendingPathComponent("llt.asc").path) else {
                    warnings.append("无法读取词典或 SOC 文件损坏：\(url.path)"); continue
                }
                let language = source.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) } ? "zh" : "en"
                if releases[version]?[language] != nil {
                    warnings.append("同版本同语言存在多个来源：\(version) \(language) \(url.path)")
                } else { releases[version, default: [:]][language] = url }
                continue
            }
            if depth < maxDepth {
                queue += children.filter { !["node_modules", "build", ".build"].contains($0.lastPathComponent) && !fm.fileExists(atPath: $0.appendingPathComponent(".git").path) }.map { ($0, depth + 1) }
            }
        }
        let result = releases.keys.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.compactMap { version -> MedDRARelease? in
            let dirs = releases[version]!
            // Only associate explicit same-version synonym packages; never silently mix versions.
            let files = synonyms.filter { (inferVersion($0) == version || inferVersion($0) == nil) && ($0.lastPathComponent.lowercased().contains("chinese") || $0.lastPathComponent.lowercased().contains("english")) }.sorted { $0.path < $1.path }
            do {
                return MedDRARelease(version:version,directories:dirs,synonymFiles:files,
                                     sourceSignature:try signature(directories:dirs,synonyms:files))
            } catch { warnings.append("无法读取词典文件属性：\(version)"); return nil }
        }
        return DiscoveryResult(releases: result, warnings: warnings, visitedDirectories: seen.count,
                               limitReached: cursor < queue.count)
    }

    public static func inferVersion(_ url: URL) -> String? {
        for part in url.pathComponents.reversed() {
            for pattern in [#"(?i)ascii[-_](\d{2})(\d)"#, #"(?i)^meddra[_ -]*(\d{2})[._-](\d)(?:\D.*)?$"#, #"(?i)^(\d{2})[._-](\d)(?:[_ -](?:eng|chn|english|chinese).*)?$"#] {
                let regex = try! NSRegularExpression(pattern: pattern)
                let text = part as NSString
                if let match = regex.firstMatch(in: part, range: NSRange(location: 0, length: text.length)) {
                    return "\(text.substring(with: match.range(at: 1))).\(text.substring(with: match.range(at: 2)))"
                }
            }
        }
        return nil
    }

    public static func signature(directories: [String: URL], synonyms: [URL] = []) throws -> String {
        var lines = [String]()
        for lang in directories.keys.sorted() {
            for name in sourceNames {
                let url = directories[lang]!.appendingPathComponent(name + ".asc")
                if FileManager.default.fileExists(atPath: url.path) {
                    lines.append(try signatureLine(url, key: lang + "/" + name))
                }
            }
        }
        for url in synonyms.sorted(by: { $0.path < $1.path }) { lines.append(try signatureLine(url, key: url.path)) }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func signatureLine(_ url: URL, key: String) throws -> String {
        let attr = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attr[.size] as? NSNumber, let date = attr[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return "\(key)\t\(size)\t\(String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), date.timeIntervalSince1970))"
    }
}
