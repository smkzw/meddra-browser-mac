import Foundation
import zlib

public enum PinyinIndex {
    static let table: [String: [String]] = {
        let url = Bundle.module.url(forResource: "pinyin_core", withExtension: "zlib")!
        let compressed = try! Data(contentsOf: url)
        var output = [UInt8](repeating: 0, count: 400_000), length = uLongf(output.count)
        let status = compressed.withUnsafeBytes { p in uncompress(&output, &length, p.bindMemory(to: UInt8.self).baseAddress!, uLong(compressed.count)) }
        precondition(status == Z_OK, "Invalid bundled pinyin resource")
        return try! JSONDecoder().decode([String: [String]].self, from: Data(output.prefix(Int(length))))
    }()
    public static var coveredCharacterCount: Int { table.count }
    public static func keys(_ text: String) -> (full: [String], initials: [String], fuzzy: [String]) {
        var full = [""], initials = [""]
        for char in text {
            let c = String(char)
            let readings = char.isASCII ? [c.lowercased()] : (table[c] ?? [c.lowercased()])
            full = Array(full.lazy.flatMap { prefix in readings.lazy.map { prefix + $0 } }.prefix(8))
            initials = Array(initials.lazy.flatMap { prefix in readings.lazy.map { prefix + String($0.prefix(1)) } }.prefix(8))
        }
        return (Array(Set(full)).sorted(), Array(Set(initials)).sorted(), Array(Set(full.map(fuzzy))).sorted())
    }
    public static func fuzzy(_ input: String) -> String {
        var s = input
        for (a,b) in [("zh","z"),("ch","c"),("sh","s"),("ang","an"),("eng","en"),("ing","in"),("n","l"),("f","h")] { s = s.replacingOccurrences(of: a, with: b) }
        return s
    }
}
