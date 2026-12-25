import Foundation

public enum Mdx2Builder {
    /// Writes only to the explicitly supplied cache destination, outside every source directory.
    /// Uses an atomic replacement. Revalidates source metadata after parsing.
    public static func build(release: MedDRARelease, destination: URL,
                             progress: (BuildProgress) -> Void = { _ in }) throws {
        try validateDestination(release: release, destination: destination)
        struct Row {
            var code: UInt32, level: TermLevel, zh = "", en = ""
            var pt: UInt32 = 0, soc: UInt32 = 0
            var current = true
        }
        var rows = [String: Row]()
        var primary = [UInt32: UInt32]()
        let names = ["soc", "hlgt", "hlt", "pt", "llt"]
        for (langIndex, language) in release.directories.keys.sorted().enumerated() {
            let folder = release.directories[language]!
            var seenKeys=Set<String>()
            for (index, name) in names.enumerated() {
                try Task.checkCancellation()
                let level = TermLevel(rawValue: UInt32(index))!
                for fields in try asciiRows(folder.appendingPathComponent(name + ".asc")) {
                    guard fields.count >= 2, let code = UInt32(fields[0]), code >= 10_000_000 else {
                        throw MedDRAError.invalidSource(name + "：无效术语行")
                    }
                    let key = "\(index):\(code)"
                    guard seenKeys.insert(key).inserted else { throw MedDRAError.invalidSource("同语言同层级代码重复") }
                    var row = rows[key] ?? Row(code: code, level: level)
                    if language == "zh" { row.zh = fields[1] } else { row.en = fields[1] }
                    if level == .llt {
                        guard fields.count > 9, let pt = UInt32(fields[2]), ["Y", "N"].contains(fields[9]) else {
                            throw MedDRAError.invalidSource("LLT 父级或当前状态缺失")
                        }
                        if rows[key] != nil && (row.pt != pt || row.current != (fields[9] == "Y")) {
                            throw MedDRAError.invalidSource("中英文 LLT 结构不一致")
                        }
                        row.pt = pt; row.current = fields[9] == "Y"
                    }
                    rows[key] = row
                }
                progress(BuildProgress(stage: "读取 \(language) \(name.uppercased())", fraction: 0.4 * Double(langIndex * 5 + index + 1) / Double(release.directories.count * 5 + 2)))
            }
            for fields in try asciiRows(folder.appendingPathComponent("mdhier.asc")) {
                guard fields.count > 11, let pt = UInt32(fields[0]), let soc = UInt32(fields[3]) else {
                    throw MedDRAError.invalidSource("mdhier 字段缺失")
                }
                if fields[11] == "Y" {
                    if let existing = primary[pt], existing != soc { throw MedDRAError.invalidSource("PT 主 SOC 冲突") }
                    primary[pt] = soc
                }
            }
        }
        var ordered = rows.values.sorted { ($0.code, $0.level.rawValue) < ($1.code, $1.level.rawValue) }
        var columns = Array(repeating: Data(), count: Mdx2Format.columns)
        var pool = Data()
        func string(_ value: String) -> (UInt32, UInt32) {
            let bytes = Data(value.utf8), at = UInt32(pool.count)
            pool.append(bytes)
            return (at, UInt32(bytes.count))
        }
        for row in ordered {
            if row.level == .llt && rows["3:\(row.pt)"] == nil { throw MedDRAError.invalidSource("LLT 父 PT 不存在") }
            let zh = string(row.zh), en = string(row.en)
            let soc = row.level == .soc ? row.code : primary[row.level == .llt ? row.pt : row.code] ?? 0
            let values: [UInt32] = [row.code, row.level.rawValue, zh.0, zh.1, en.0, en.1, row.pt, soc, row.current ? 1 : 0, 0, 0]
            for i in values.indices { Mdx2Format.append(values[i], to: &columns[i]) }
        }
        let signature = try DictionaryDiscovery.signature(directories: release.directories, synonyms: release.synonymFiles)
        guard signature == release.sourceSignature else { throw MedDRAError.sourceChanged }
        let terms = ordered.map { row in
            MedDRATerm(code: row.code, level: row.level, zh: row.zh, en: row.en, parentPT: row.pt,
                        primarySOC: row.level == .soc ? row.code : primary[row.level == .llt ? row.pt : row.code] ?? 0, current: row.current)
        }
        rows.removeAll(keepingCapacity:false); ordered.removeAll(keepingCapacity:false); primary.removeAll(keepingCapacity:false)
        let extras = try IndexBuilder.build(release: release, terms: terms, progress: progress)
        guard try DictionaryDiscovery.signature(directories: release.directories, synonyms: release.synonymFiles) == signature else { throw MedDRAError.sourceChanged }
        let header = Mdx2Header(dictionaryVersion: release.version, sourceSignature: signature, termCount: terms.count, poolSize: pool.count, extraSize: extras.count)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let metadata = try encoder.encode(header)
        var output = Mdx2Format.magic
        Mdx2Format.append(Mdx2Format.version, to: &output)
        Mdx2Format.append(Mdx2Format.endian, to: &output)
        Mdx2Format.append(UInt32(metadata.count), to: &output)
        output.append(metadata)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".mdx2-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw MedDRAError.invalidIndex("无法创建临时索引") }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.write(contentsOf: output)
            for column in columns { try handle.write(contentsOf: column) }
            try handle.write(contentsOf: pool); try handle.write(contentsOf: extras)
            try handle.synchronize(); try handle.close()
        } catch { try? handle.close(); throw error }
        guard rename(temporary.path, destination.path) == 0 else { throw MedDRAError.invalidIndex("无法原子替换索引") }
        progress(BuildProgress(stage: "基础术语快照已保存", fraction: 1))
    }

    static func validateDestination(release: MedDRARelease, destination: URL) throws {
        let target = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents + [destination.lastPathComponent]
        for folder in Array(release.directories.values) + release.synonymFiles.map({ $0.deletingLastPathComponent() }) {
            let package = folder.lastPathComponent.lowercased() == "medascii" || folder.lastPathComponent.lowercased().hasPrefix("ascii-") ? folder.deletingLastPathComponent() : folder
            let source = package.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard !target.starts(with: source) else {
                throw MedDRAError.invalidSource("缓存不得写入词典目录")
            }
        }
    }

    static func asciiRows(_ url: URL) throws -> ASCRows {
        try ASCRows(url: url)
    }
}

/// Mapped UTF-8 byte scanner. Only the current row is decoded; dollar fields remain literal.
struct ASCRows: Sequence {
    let data: Data
    init(url: URL) throws {
        data = try Data(contentsOf:url,options:.mappedIfSafe)
        guard data.withUnsafeBytes({ ListingParser.isUTF8($0.bindMemory(to:UInt8.self)) }) else { throw MedDRAError.invalidSource("ASC 不是有效 UTF-8") }
    }
    func makeIterator() -> Iterator { Iterator(data: data, cursor: data.starts(with: [0xef,0xbb,0xbf]) ? 3 : 0) }
    struct Iterator: IteratorProtocol {
        let data: Data
        var cursor: Int
        mutating func next() -> [String]? {
            let bytes=data
            return bytes.withUnsafeBytes { raw in
                let buffer=raw.bindMemory(to:UInt8.self)
                while cursor<buffer.count && (buffer[cursor]==10 || buffer[cursor]==13) { cursor += 1 }
                guard cursor<buffer.count else { return nil }
                var fields=[String](),start=cursor
                while cursor<buffer.count && buffer[cursor] != 10 && buffer[cursor] != 13 {
                    if buffer[cursor]==36 { fields.append(String(decoding:buffer[start..<cursor],as:UTF8.self));start=cursor+1 }
                    cursor += 1
                }
                fields.append(String(decoding:buffer[start..<cursor],as:UTF8.self))
                return fields
            }
        }
    }
}
