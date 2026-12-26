import Foundation

public enum MedDRAError: Error, Equatable {
    case invalidIndex(String)
    case invalidSource(String)
    case sourceChanged
}
public enum TermLevel: UInt32, Codable, CaseIterable, Sendable {
    case soc, hlgt, hlt, pt, llt
}
public struct MedDRATerm: Codable, Identifiable, Sendable, Equatable {
    public var id: String { "\(level.rawValue):\(code)" }
    public let code: UInt32
    public let level: TermLevel
    public let zh: String
    public let en: String
    public let parentPT: UInt32
    public let primarySOC: UInt32
    public let current: Bool
}
public struct BuildProgress: Sendable {
    public let stage: String
    public let fraction: Double
}
struct Mdx2Header: Codable {
    var dictionaryVersion: String
    var sourceSignature: String
    var termCount: Int
    var poolSize: Int
    var extraSize: Int
}
// Layout: magic(8), format(4), endian sentinel(4), JSON length(4), JSON,
// eleven UInt32 columns, then UTF-8 string pool. All integers little endian.
// Columns: code, level, zh offset, zh length, en offset, en length, PT, SOC,
// current, reserved, reserved. Sorted by code then level.
enum Mdx2Format {
    static let magic = Data("MEDDRAX2".utf8)
    static let version: UInt32 = 3
    static let endian: UInt32 = 0x01020304
    static let columns = 11
    static func append(_ number: UInt32, to data: inout Data) {
        var le = number.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    static func uint(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
