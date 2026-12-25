import Foundation

// Sorted UTF-8 keys and opaque values; four offset/length UInt32 columns.
// Values contain packed UInt32 posting lists or UTF-8 metadata. No heap index on read.
struct MappedTable {
    let data: Data
    let start: Int
    let length: Int
    let count: Int
    let pool: Int
    init(data: Data, start: Int, length: Int) throws {
        guard start >= 0, length >= 4, start <= data.count - length else { throw MedDRAError.invalidIndex("倒排段越界") }
        self.data = data; self.start = start; self.length = length
        count = Int(Mdx2Format.uint(data, start)); pool = start + 4 + count * 16
        guard count <= 10_000_000, pool <= start + length else { throw MedDRAError.invalidIndex("倒排列长度错误") }
    }
    func range(_ row: Int, _ column: Int) -> Range<Int>? {
        let offset = Int(Mdx2Format.uint(data, start + 4 + (column * count + row) * 4))
        let size = Int(Mdx2Format.uint(data, start + 4 + ((column + 1) * count + row) * 4))
        guard offset <= start + length - pool, size <= start + length - pool - offset else { return nil }
        return (pool + offset)..<(pool + offset + size)
    }
    private func lowerBound(_ key: String) -> Int {
        let bytes = Array(key.utf8)
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            guard let r = range(mid, 0) else { return count }
            let comparison = data.withUnsafeBytes { raw -> Int in
                let p = raw.bindMemory(to: UInt8.self)
                for j in 0..<min(bytes.count, r.count) {
                    if p[r.lowerBound+j] != bytes[j] { return p[r.lowerBound+j] < bytes[j] ? -1 : 1 }
                }
                return r.count == bytes.count ? 0 : r.count < bytes.count ? -1 : 1
            }
            if comparison < 0 { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
    func lookup(_ key: String) -> Range<Int>? {
        let lo=lowerBound(key)
        guard lo < count, let r=range(lo,0), data[r].elementsEqual(key.utf8) else { return nil }
        return range(lo,2)
    }
    func prefixedIDs(_ prefix:String,limit:Int=300)->[UInt32] {
        var at=lowerBound(prefix),result=[UInt32]()
        while at<count && result.count<limit {
            guard let key=range(at,0), data[key].starts(with:prefix.utf8),let value=range(at,2),value.count%4==0 else { break }
            result += stride(from:value.lowerBound,to:value.upperBound,by:4).map{Mdx2Format.uint(data,$0)}
            at+=1
        }
        return Array(Set(result)).sorted()
    }
    func ids(_ key: String) -> [UInt32] {
        guard let r = lookup(key), r.count % 4 == 0 else { return [] }
        return stride(from: r.lowerBound, to: r.upperBound, by: 4).map { Mdx2Format.uint(data, $0) }
    }
    func text(_ key: String) -> String? {
        lookup(key).map { String(decoding: data[$0], as: UTF8.self) }
    }
    static func encode(_ values: [String: Data]) -> Data {
        let keys = values.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var columns = Array(repeating: Data(), count: 4), keyPool = Data(), valuePool = Data()
        let keyBytes=keys.reduce(0){$0+$1.utf8.count}
        keyPool.reserveCapacity(keyBytes)
        // Keep binary-search keys together: probing keys must not page in large postings.
        for key in keys {
            let k = Data(key.utf8), v = values[key]!
            Mdx2Format.append(UInt32(keyPool.count),to:&columns[0])
            Mdx2Format.append(UInt32(k.count),to:&columns[1])
            Mdx2Format.append(UInt32(keyBytes+valuePool.count),to:&columns[2])
            Mdx2Format.append(UInt32(v.count),to:&columns[3])
            keyPool.append(k);valuePool.append(v)
        }
        var out = Data(); Mdx2Format.append(UInt32(keys.count), to: &out)
        columns.forEach { out.append($0) }; out.append(keyPool);out.append(valuePool)
        return out
    }
}
