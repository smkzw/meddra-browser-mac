import Foundation
import zlib

extension Data {
  fileprivate mutating func put<T: FixedWidthInteger>(_ n: T) {
    var v = n.littleEndian
    Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
  }
  fileprivate mutating func patch<T: FixedWidthInteger>(_ index: Int, _ value: T) {
    var bytes = Data()
    bytes.put(value)
    replaceSubrange(index..<index + bytes.count, with: bytes)
  }
}

extension ListingZIP {
  func content(_ name: String) throws -> Data {
    let input = try stream(name)
    input.open()
    defer { input.close() }
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var result = Data()
    while input.streamStatus == .open {
      try Task.checkCancellation()
      let n = input.read(&buffer, maxLength: buffer.count)
      if n <= 0 { break }
      result.append(buffer, count: n)
    }
    try input.finishValidation()
    return result
  }
  var records: [(ZipEntry, Range<Int>)] {
    let ordered = entries.values.sorted { $0.offset < $1.offset }
    return ordered.indices.map { i in
      let end = i + 1 == ordered.count ? centralStart : ordered[i + 1].offset
      return (ordered[i], ordered[i].offset..<max(end, ordered[i].offset))
    }
  }
}

struct WorkbookArchive {
  static let invalid = ListingError.invalidFile("原工作簿结构异常或不支持，未生成副本。")
  let output: FileHandle
  private static func deflated(_ data: Data) throws -> Data {
    guard data.count < UInt32.max else { throw invalid }
    var stream = z_stream()
    guard
      deflateInit2_(
        &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
        ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
    else { throw invalid }
    defer { deflateEnd(&stream) }
    var out = Data(count: Int(compressBound(uLong(data.count))) + 64)
    let result = data.withUnsafeBytes { src in
      out.withUnsafeMutableBytes { dst in
        stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress)
        stream.avail_in = uInt(src.count)
        stream.next_out = dst.bindMemory(to: UInt8.self).baseAddress
        stream.avail_out = uInt(dst.count)
        return deflate(&stream, Z_FINISH)
      }
    }
    guard result == Z_STREAM_END else { throw invalid }
    out.count = Int(stream.total_out)
    return out
  }

  // Emit a new local record only for edited parts. Preserve every byte, including
  // descriptors and vendor extras, of all other records. Output fits classic ZIP.
  func write(original: ListingZIP?, changes: [String: Data]) throws {
    var directory = [String: Data]()
    var order = [String]()
    var comment = Data()
    func emit(_ name: String, _ raw: Data) throws {
      let offset = try output.offset()
      guard offset < UInt32.max else { throw Self.invalid }
      let compressed = try Self.deflated(raw)
      let crc = raw.withUnsafeBytes {
        UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(raw.count)))
      }
      var common = Data()
      var local = Data()
      var central = Data()
      for value: UInt16 in [20, 0x800, 8, 0, 33] { common.put(value) }
      common.put(crc)
      common.put(UInt32(compressed.count))
      common.put(UInt32(raw.count))
      common.put(UInt16(name.utf8.count))
      common.put(UInt16(0))
      local.put(UInt32(0x0403_4b50))
      local.append(common)
      local.append(contentsOf: name.utf8)
      try output.write(contentsOf: local)
      try output.write(contentsOf: compressed)
      central.put(UInt32(0x0201_4b50))
      central.put(UInt16(20))
      central.append(common)
      central.append(Data(count: 10))
      central.put(UInt32(offset))
      central.append(contentsOf: name.utf8)
      directory[name] = central
    }
    if let zip = original {
      var at = zip.centralStart
      func u16(_ i: Int) throws -> Int { Int(try ListingZIP.number(zip.data, i, UInt16.self)) }
      for _ in zip.entries {
        let n = try u16(at + 28)
        let extra = try u16(at + 30)
        let m = try u16(at + 32)
        let end = at + 46 + n + extra + m
        let name = try ListingZIP.decodeName(
          zip.data.subdata(in: at + 46..<at + 46 + n), flags: UInt16(u16(at + 8)))
        order.append(name)
        directory[name] = zip.data.subdata(in: at..<end)
        at = end
      }
      for p in stride(from: zip.data.count - 22, through: max(at, zip.data.count - 65557), by: -1) {
        if try ListingZIP.number(zip.data, p, UInt32.self) == 0x0605_4b50,
          try p + 22 + u16(p + 20) == zip.data.count
        {
          comment = zip.data.subdata(in: p + 22..<zip.data.count)
          break
        }
      }
      for (entry, range) in zip.records {
        try Task.checkCancellation()
        guard !range.isEmpty, range.upperBound <= zip.centralStart,
          var central = directory[entry.name], let offset = UInt32(exactly: try output.offset())
        else { throw Self.invalid }
        if let data = changes[entry.name] {
          try emit(entry.name, data)
          continue
        }
        if try ListingZIP.number(central, 42, UInt32.self) == .max {
          // ZIP64 offset is after the optional uncompressed and compressed sizes.
          var p = 46 + Int(try ListingZIP.number(central, 28, UInt16.self))
          let end = p + Int(try ListingZIP.number(central, 30, UInt16.self))
          while try p < end && ListingZIP.number(central, p, UInt16.self) != 1 {
            p += 4 + Int(try ListingZIP.number(central, p + 2, UInt16.self))
          }
          p += 4
          for pos in [24, 20] where try ListingZIP.number(central, pos, UInt32.self) == .max {
            p += 8
          }
          guard p + 8 <= end else { throw Self.invalid }
          central.patch(p, UInt64(offset))
        } else {
          central.patch(42, offset)
        }
        directory[entry.name] = central
        for pos in stride(from: range.lowerBound, to: range.upperBound, by: 1 << 20) {
          try output.write(contentsOf: zip.data[pos..<min(pos + (1 << 20), range.upperBound)])
        }
      }
    } else {
      order = changes.keys.sorted()
      for name in order { try emit(name, changes[name]!) }
    }
    guard let start = UInt32(exactly: try output.offset()) else { throw Self.invalid }
    for name in order { try output.write(contentsOf: directory[name]!) }
    guard let end = UInt32(exactly: try output.offset()) else { throw Self.invalid }
    var footer = Data()
    footer.put(UInt32(0x0605_4b50))
    footer.put(UInt32(0))
    footer.put(UInt16(order.count))
    footer.put(UInt16(order.count))
    footer.put(end - start)
    footer.put(start)
    footer.put(UInt16(comment.count))
    footer.append(comment)
    try output.write(contentsOf: footer)
    try output.synchronize()
  }

  static func verify(
    _ url: URL, original: ListingZIP?, changes: [String: Data],
    checks: [String: [String: ExpectedCell]]
  ) throws {
    let zip = try ListingZIP(
      Data(contentsOf: url, options: .mappedIfSafe), limits: ImportLimits(), verifyAll: true)
    let records = Dictionary(
      uniqueKeysWithValues: (original?.records ?? []).map { ($0.0.name, $0.1) })
    guard Set(zip.entries.keys) == Set(records.keys).union(changes.keys) else { throw invalid }
    for (entry, range) in zip.records {
      try Task.checkCancellation()
      if let expected = changes[entry.name] {
        let actual = try zip.content(entry.name)
        if let cells = checks[entry.name] { try WorksheetCheck(cells).verify(actual) }
        guard actual == expected else { throw invalid }
        let xml = XMLParser(data: expected)
        xml.shouldResolveExternalEntities = false
        guard xml.parse() else { throw invalid }
      } else {
        guard let old = records[entry.name], let original,
          zip.data[range].elementsEqual(original.data[old])
        else { throw invalid }
        if !entry.name.hasSuffix("/") {
          let stream = try zip.stream(entry.name)
          stream.open()
          defer { stream.close() }
          try stream.finishValidation()
        }
      }
    }
  }
}
