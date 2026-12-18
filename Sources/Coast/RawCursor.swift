import Foundation

// Parquet files carry compact Thrift metadata. Decode one row group at a time
// so metadata allocation does not scale with the number of planet features.
enum RawField {
  case integer(Int)
  case binary(Data)
  case record([Int: RawField])
  case list([RawField])
  var number: Int? {
    if case .integer(let x) = self { return x }
    return nil
  }
  var bytes: Data? {
    if case .binary(let x) = self { return x }
    return nil
  }
  var string: String? { bytes.flatMap { String(data: $0, encoding: .utf8) } }
  var array: [RawField]? {
    if case .list(let x) = self { return x }
    return nil
  }
  subscript(_ n: Int) -> RawField? {
    if case .record(let x) = self { return x[n] }
    return nil
  }
}

final class RawCursor {
  let data: Data
  var index: Int
  init(_ data: Data) {
    self.data = data
    index = data.startIndex
  }
  var left: Int { data.endIndex - index }

  func take(_ n: Int) throws -> Data {
    guard n >= 0, n <= left else { throw CoastError.invalid }
    defer { index += n }
    return data[index..<(index + n)]
  }
  func byte() throws -> Int {
    guard left > 0 else { throw CoastError.invalid }
    defer { index += 1 }
    return Int(data[index])
  }
  func word() throws -> Int {
    try take(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
  }
  func double() throws -> Double {
    try take(8).withUnsafeBytes {
      Double(bitPattern: UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)))
    }
  }
  func unsigned() throws -> Int {
    var value = 0
    for shift in stride(from: 0, to: 63, by: 7) {
      let b = try byte()
      value |= (b & 127) << shift
      if b < 128 { return value }
    }
    throw CoastError.invalid
  }
  func signed() throws -> Int {
    let n = try unsigned()
    return n & 1 == 0 ? n >> 1 : ~(n >> 1)
  }

  func listHeader() throws -> (Int, Int) {
    let header = try byte()
    let n = header >> 4 == 15 ? try unsigned() : header >> 4
    guard n <= 32768, n <= left else { throw CoastError.invalid }
    return (n, header & 15)
  }
  func fields(_ depth: Int = 0, group: ((RawField) throws -> Void)? = nil) throws -> [Int: RawField]
  {
    guard depth < 12 else { throw CoastError.invalid }
    var entries = [Int: RawField]()
    var id = 0
    while true {
      let header = try byte()
      if header == 0 { return entries }
      id = header >> 4 == 0 ? try signed() : id + (header >> 4)
      guard (1...32767).contains(id), entries[id] == nil, entries.count < 128 else {
        throw CoastError.invalid
      }
      if id == 4, let group {
        guard header & 15 == 9 else { throw CoastError.invalid }
        let (n, type) = try listHeader()
        guard type == 12, n > 0 else { throw CoastError.invalid }
        for _ in 0..<n { try group(.record(fields(1))) }
        entries[id] = .integer(n)
      } else {
        entries[id] = try field(header & 15, depth + 1)
      }
    }
  }
  private func field(_ type: Int, _ depth: Int) throws -> RawField {
    guard depth <= 12 else { throw CoastError.invalid }
    switch type {
    case 1, 2: return .integer(type == 1 ? 1 : 0)
    case 3: return .integer(try byte())
    case 4...6: return .integer(try signed())
    case 7: return .binary(try take(8))
    case 8: return .binary(try take(unsigned()))
    case 9:
      let (n, t) = try listHeader()
      guard t >= 3 else { throw CoastError.invalid }
      return .list(try (0..<n).map { _ in try field(t, depth + 1) })
    case 12: return .record(try fields(depth))
    default: throw CoastError.invalid
    }
  }

  // Both hybrid run-length encoding and delta miniblocks pack least significant bits first.
  private func unpack(_ count: Int, _ width: Int, into values: inout [Int]) throws {
    guard (0...63).contains(width), count <= 2_000_000, count % 8 == 0 else {
      throw CoastError.invalid
    }
    let bytes = try take(count * width / 8)
    bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      let mask = UInt64.max >> (64 - width)
      var bit = 0
      for _ in 0..<count {
        let offset = bit / 8
        let shift = bit % 8
        var n: UInt64 = 0
        if offset + 8 <= raw.count {
          n =
            UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            >> shift
          if width + shift > 64 { n |= UInt64(raw[offset + 8]) << (64 - shift) }
        } else {
          for j in offset..<raw.count { n |= UInt64(raw[j]) << (8 * (j - offset)) }
          n >>= shift
        }
        values.append(Int(n & mask))
        bit += width
      }
    }
  }
  func hybrid(_ count: Int, width: Int) throws -> [Int] {
    guard (0...32).contains(width), (1...1_000_000).contains(count) else {
      throw CoastError.invalid
    }
    var result = [Int]()
    result.reserveCapacity(count + 255)
    while result.count < count {
      let run = try unsigned()
      let n = run >> 1
      guard n > 0 else { throw CoastError.invalid }
      if run & 1 == 0 {
        guard n <= count - result.count else { throw CoastError.invalid }
        var value = 0
        for shift in stride(from: 0, to: width, by: 8) { value |= try byte() << shift }
        result.append(contentsOf: repeatElement(value, count: n))
      } else {
        // DuckDB pads the final bit-packed run to a 256-value vector.
        guard n <= (count - result.count + 255) / 8 else { throw CoastError.invalid }
        try unpack(n * 8, width, into: &result)
      }
    }
    guard left == 0 else { throw CoastError.invalid }
    result.removeLast(result.count - count)
    return result
  }
  func delta(_ count: Int) throws -> [Int] {
    let block = try unsigned()
    let minis = try unsigned()
    guard (1...1_000_000).contains(count), block > 0, block <= 4096, minis > 0, block % 128 == 0,
      block % minis == 0, block / minis % 32 == 0, try unsigned() == count
    else { throw CoastError.invalid }
    var result = [try signed()]
    result.reserveCapacity(count + block)
    while result.count < count {
      let minimum = try signed()
      let widths = try take(minis)
      for width in widths where result.count < count {
        let start = result.count
        try unpack(block / minis, Int(width), into: &result)
        for k in start..<min(count, result.count) {
          let (step, overflow) = minimum.addingReportingOverflow(result[k])
          let (value, bad) = result[k - 1].addingReportingOverflow(step)
          guard !overflow, !bad else { throw CoastError.invalid }
          result[k] = value
        }
      }
    }
    result.removeLast(result.count - count)
    return result
  }

  private(set) var parts = [Int]()
  func paths() throws -> [[Point]] {
    let paths = try geometry(0)
    guard left == 0 else { throw CoastError.invalid }
    return paths
  }
  private func geometry(_ depth: Int, expected: Int? = nil) throws -> [[Point]] {
    guard depth < 8, try byte() == 1 else { throw CoastError.invalid }
    let kind = try word()
    guard expected == nil || expected == kind else { throw CoastError.invalid }
    func points(_ n: Int) throws -> [Point] {
      guard n <= left / 16, n <= 1_000_000 else { throw CoastError.invalid }
      return try (0..<n).map { _ in
        let p = try Point(double(), double())
        guard p.valid else { throw CoastError.invalid }
        return p
      }
    }
    if kind == 1 {
      parts.append(0)
      return [try points(1)]
    }
    let n = try word()
    guard n > 0 else { throw CoastError.invalid }
    if kind == 2, n >= 2 {
      parts.append(0)
      return [try points(n)]
    }
    guard n <= 100_000, n <= left / 5 else { throw CoastError.invalid }
    if kind == 3 {
      parts.append(n)
      return try (0..<n).map { _ in
        let ring = try points(word())
        guard ring.count >= 4, ring.first == ring.last else { throw CoastError.invalid }
        return ring
      }
    }
    guard (4...7).contains(kind) else { throw CoastError.invalid }
    return try (0..<n).flatMap { _ in try geometry(depth + 1, expected: kind == 7 ? nil : kind - 3)
    }
  }
}
