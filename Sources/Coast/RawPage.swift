import Foundation
import libzstd

// OpenPlanetData v1 uses one Zstd data page per column chunk, optionally
// preceded by a plain dictionary. Reject other layouts rather than guessing.
struct RawPage {
  let count: Int
  let encoding: Int
  let cursor: RawCursor
  let dictionary: [Data]
  let repetition: [Int]

  init(_ data: Data, column: Int, count: Int) throws {
    let source = RawCursor(data)
    var dict = [Data]()
    var expanded = 0
    while true {
      let header = try source.fields()
      guard let length = header[2]?.number, let compressed = header[3]?.number, length > 0,
        compressed > 0,
        length <= ((column == 8 ? 64 : 16) << 20) - expanded, header[4] == nil
      else { throw CoastError.invalid }
      expanded += length
      let frame = try source.take(compressed)
      var bytes = Data(count: length)
      let n = bytes.withUnsafeMutableBytes { dst in
        frame.withUnsafeBytes { src in
          ZSTD_decompress(dst.baseAddress, length, src.baseAddress, compressed)
        }
      }
      guard n == length else { throw CoastError.invalid }
      let r = RawCursor(bytes)
      if header[1]?.number == 2 {
        guard dict.isEmpty, header[7]?[2]?.number == 0, let entries = header[7]?[1]?.number,
          (1...200_000).contains(entries)
        else { throw CoastError.invalid }
        dict = try (0..<entries).map { _ in try r.take(r.word()) }
        guard r.left == 0 else { throw CoastError.invalid }
        continue
      }
      guard header[1]?.number == 0, source.left == 0, let h = header[5], h[1]?.number == count,
        let codec = h[2]?.number, h[3]?.number == 3, h[4]?.number == 3,
        (codec == 8) == !dict.isEmpty
      else { throw CoastError.invalid }
      let tags = column == 2 || column == 3
      repetition = tags ? try RawCursor(r.take(r.word())).hybrid(count, width: 1) : []
      let maxLevel = column == 3 ? 3 : (2...7).contains(column) ? 2 : 1
      let levels = try RawCursor(r.take(r.word())).hybrid(count, width: maxLevel == 1 ? 1 : 2)
      guard levels.allSatisfy({ $0 == maxLevel }) else { throw CoastError.invalid }
      self.count = count
      cursor = r
      dictionary = dict
      encoding = codec
      break
    }
  }
  func strings() throws -> [Data] {
    if encoding == 8 {
      let indices = try cursor.hybrid(count, width: cursor.byte())
      return try indices.map {
        guard dictionary.indices.contains($0) else { throw CoastError.invalid }
        return dictionary[$0]
      }
    }
    guard encoding == 6 else { throw CoastError.invalid }
    let result = try cursor.delta(count).map { try cursor.take($0) }
    guard cursor.left == 0 else { throw CoastError.invalid }
    return result
  }
  func identifiers() throws -> [Int] {
    guard encoding == 5 else { throw CoastError.invalid }
    let result = try cursor.delta(count)
    guard cursor.left == 0, result.allSatisfy({ $0 > 0 }) else { throw CoastError.invalid }
    return result
  }
  func doubles() throws -> [Double] {
    guard encoding == 9, cursor.left == count * 8 else { throw CoastError.invalid }
    return try cursor.take(cursor.left).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      (0..<count).map { i in
        var bits: UInt64 = 0
        for j in 0..<8 { bits |= UInt64(raw[i + j * count]) << (j * 8) }
        return Double(bitPattern: bits)
      }
    }
  }
}

struct RawColumn {
  let range: Range<Int>
  let count: Int
  init(_ field: RawField, index: Int, end: Int) throws {
    let names = [
      "osm_type", "osm_id", "tags.key_value.key", "tags.key_value.value", "bbox.xmin", "bbox.ymin",
      "bbox.xmax", "bbox.ymax", "geometry",
    ]
    guard field[1] == nil, let c = field[3], c[1]?.number == [6, 2, 6, 6, 5, 5, 5, 5, 6][index],
      c[3]?.array?.compactMap({ $0.string }).joined(separator: ".") == names[index],
      c[4]?.number == 6, let n = c[5]?.number, n > 0, let length = c[7]?.number, length > 0,
      let data = c[9]?.number, let start = c[11]?.number ?? c[9]?.number,
      start >= 4, start <= data, length <= end - start, data < start + length
    else { throw CoastError.invalid }
    range = start..<(start + length)
    count = n
  }
}

struct RawGroup {
  let columns: [RawColumn]
  let extent: Bounds
  let count: Int

  init(_ g: RawField, end: Int) throws {
    guard let fields = g[1]?.array, fields.count == 9, let n = g[3]?.number, n > 0 else {
      throw CoastError.invalid
    }
    let cols = try fields.enumerated().map { try RawColumn($1, index: $0, end: end) }
    guard zip(cols, cols.dropFirst()).allSatisfy({ $0.range.upperBound == $1.range.lowerBound }),
      cols[2].count == cols[3].count, [0, 1, 4, 5, 6, 7, 8].allSatisfy({ cols[$0].count == n })
    else { throw CoastError.invalid }
    count = n
    columns = cols
    func bound(_ i: Int) throws -> Double {
      guard let stats = fields[i][3]?[12], stats[3]?.number == 0,
        let bytes = stats[i < 6 ? 6 : 5]?.bytes, bytes.count == 8
      else { throw CoastError.invalid }
      return try RawCursor(bytes).double()
    }
    extent = try Bounds(west: bound(4), south: bound(5), east: bound(6), north: bound(7))
    guard extent.west <= extent.east, extent.south <= extent.north else { throw CoastError.invalid }
  }

  static func select(_ footer: Data, end: Int, regions: [Bounds]) throws -> [RawGroup] {
    let cursor = RawCursor(footer)
    var result = [RawGroup]()
    var prior = 4
    var total = 0
    let meta = try cursor.fields { field in
      try Task.checkCancellation()
      let group = try RawGroup(field, end: end)
      guard group.columns[0].range.lowerBound >= prior, group.count <= Int.max - total else {
        throw CoastError.invalid
      }
      prior = group.columns[8].range.upperBound
      total += group.count
      if regions.contains(where: group.extent.intersects) { result.append(group) }
    }
    guard cursor.left == 0, total > 0, meta[3]?.number == total,
      let geo = meta[5]?.array?.first(where: { $0[1]?.string == "geo" })?[2]?.bytes,
      let specification = try JSONSerialization.jsonObject(with: geo) as? [String: Any],
      specification["primary_column"] as? String == "geometry",
      let columns = specification["columns"] as? [String: [String: Any]],
      let shape = columns["geometry"], shape["encoding"] as? String == "WKB", shape["crs"] == nil
    else { throw CoastError.invalid }
    return result
  }
}
