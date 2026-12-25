import Foundation
// Deterministic on the recorded Apple ICU version; runtime uses only the committed table.
var table = [String: [String]]()
for value in 0x3400...0x9fff {
    let char = String(UnicodeScalar(value)!)
    let latin = char.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false)?.lowercased().replacingOccurrences(of: " ", with: "") ?? ""
    if !latin.isEmpty && latin.utf8.allSatisfy({ (97...122).contains($0) }) { table[char] = [latin] }
}
for (key, value) in ["咳":["ke","hai"],"血":["xue","xie"],"荨":["xun","qian"],"咯":["ka","ge","luo"],"重":["zhong","chong"],"长":["chang","zhang"],"吐":["tu"],"调":["tiao","diao"]] { table[key] = value }
let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
FileHandle.standardOutput.write(try encoder.encode(table))
