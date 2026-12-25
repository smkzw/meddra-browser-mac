import Foundation

/// Immutable mapped snapshot. Strings are decoded only for requested rows.
/// Foundation may fall back to copying for files it considers unsafe to map.
public final class Mdx2Reader: @unchecked Sendable {
    private let data: Data
    private let header: Mdx2Header
    private let columnsStart: Int
    private let poolStart: Int
    let table: MappedTable
    private let pathCacheLock=NSLock()
    private var pathFilterCache=[String:[Int]]()
    func cachedPathOffsets(_ key:String)->[Int]? { pathCacheLock.lock();defer { pathCacheLock.unlock() };return pathFilterCache[key] }
    func cachePathOffsets(_ offsets:[Int],key:String) { pathCacheLock.lock();defer { pathCacheLock.unlock() };if pathFilterCache.count>=8 { pathFilterCache.removeAll() };pathFilterCache[key]=offsets }
    public var count: Int { header.termCount }
    public var dictionaryVersion: String { header.dictionaryVersion }
    public var sourceSignature: String { header.sourceSignature }

    public init(url: URL, expectedSignature: String? = nil) throws {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count >= 20, bytes.prefix(8) == Mdx2Format.magic,
              Mdx2Format.uint(bytes, 8) == Mdx2Format.version,
              Mdx2Format.uint(bytes, 12) == Mdx2Format.endian else {
            throw MedDRAError.invalidIndex("魔数、版本或端序错误")
        }
        let length = Int(Mdx2Format.uint(bytes, 16))
        guard length <= 65_536, length <= bytes.count - 20 else { throw MedDRAError.invalidIndex("头长度错误") }
        let parsed = try JSONDecoder().decode(Mdx2Header.self, from: bytes.subdata(in: 20..<(20 + length)))
        guard parsed.termCount >= 0, parsed.termCount <= 2_000_000, parsed.poolSize >= 0, parsed.extraSize >= 4, parsed.extraSize <= bytes.count,
              parsed.poolSize <= bytes.count,
              20 + length + parsed.termCount * Mdx2Format.columns * 4 + parsed.poolSize + parsed.extraSize == bytes.count else {
            throw MedDRAError.invalidIndex("列长度错误")
        }
        if let expectedSignature, expectedSignature != parsed.sourceSignature { throw MedDRAError.sourceChanged }
        data = bytes; header = parsed; columnsStart = 20 + length
        poolStart = columnsStart + parsed.termCount * Mdx2Format.columns * 4
        table = try MappedTable(data: bytes, start: poolStart + parsed.poolSize, length: parsed.extraSize)
        // Validate all string ranges and sort order once, before exposing unchecked access.
        var previous: (UInt32, UInt32) = (0, 0)
        for i in 0..<count {
            let code = value(0, i), level = value(1, i)
            guard level <= 4, (code, level) > previous else { throw MedDRAError.invalidIndex("术语排序错误") }
            previous = (code, level)
            for col in [2, 4] {
                let offset = Int(value(col, i)), size = Int(value(col + 1, i))
                guard offset <= parsed.poolSize, size <= parsed.poolSize - offset else { throw MedDRAError.invalidIndex("字符串越界") }
            }
        }
    }
    func value(_ column: Int, _ row: Int) -> UInt32 {
        Mdx2Format.uint(data, columnsStart + (column * count + row) * 4)
    }
    private func string(_ col: Int, _ row: Int) -> String {
        let start = poolStart + Int(value(col, row)), length = Int(value(col + 1, row))
        return String(decoding: data[start..<(start + length)], as: UTF8.self)
    }
    public func term(at index: Int) -> MedDRATerm? {
        guard (0..<count).contains(index) else { return nil }
        return MedDRATerm(code: value(0, index), level: TermLevel(rawValue: value(1, index))!,
                          zh: string(2, index), en: string(4, index), parentPT: value(6, index),
                          primarySOC: value(7, index), current: value(8, index) == 1)
    }
    public func terms(code: UInt32) -> [MedDRATerm] {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if value(0, mid) < code { low = mid + 1 } else { high = mid }
        }
        var result = [MedDRATerm]()
        while low < count && value(0, low) == code { result.append(term(at: low)!); low += 1 }
        return result
    }
}
