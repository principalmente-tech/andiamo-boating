import Foundation
import libzstd

// Oversized DELTA_LENGTH_BYTE_ARRAY pages have all row sizes at the front.
// Validate the entire frame, retaining only selected WKB slices.
final class GeometryStream {
  static func read(
    column: Range<Int>, rows: Int, selected: Set<Int>,
    fetch: (Int, Int) async throws -> Data
  ) async throws -> [Int: Data] {
    var offset = column.lowerBound
    var row = 0
    var retained = 0
    var pages = 0
    var result = [Int: Data]()
    guard column.count <= limit, rows > 0, rows <= 200_000 else { throw CoastError.unsupported }
    while offset < column.upperBound {
      try Task.checkCancellation()
      pages += 1
      guard pages <= 32 else { throw CoastError.unsupported }
      let prefix = try await fetch(offset, min(64, column.upperBound - offset))
      let cursor = RawCursor(prefix)
      let header = try cursor.fields()
      let head = prefix.count - cursor.left
      guard header[1]?.number == 0, let n = header[5]?[1]?.number,
        n > 0, n <= rows - row, let size = header[3]?.number,
        size > 0, size <= column.upperBound - offset - head
      else { throw CoastError.invalid }
      let end = offset + head + size
      let indices = selected.filter { (row..<(row + n)).contains($0) }
      if !indices.isEmpty {
        let first = prefix.prefix(end - offset)
        let stream = try GeometryStream(
          first: first, size: head + size, rows: n, selected: Set(indices.map { $0 - row }))
        var next = offset + first.count
        while next < end {
          let count = min(end - next, 16 << 20)
          try stream.consume(await fetch(next, count))
          next += count
        }
        for (index, data) in try stream.finish() {
          retained += data.count
          guard retained <= 16 << 20 else { throw CoastError.unsupported }
          result[row + index] = data
        }
      }
      offset = end
      row += n
    }
    guard row == rows, result.count == selected.count else { throw CoastError.invalid }
    return result
  }

  static let limit = 192 << 20
  private let context: OpaquePointer
  private let length, rows: Int
  private let selected: Set<Int>
  private var prefix = Data()
  private var ranges = [(Int, Range<Int>)]()
  private var shapes = [Int: Data]()
  private var expanded = 0
  private var remaining: Int
  private var complete = false

  init(first: Data, size: Int, rows: Int, selected: Set<Int>) throws {
    let cursor = RawCursor(first)
    let header = try cursor.fields()
    guard size <= Self.limit, (1...200_000).contains(rows),
      !selected.isEmpty, selected.allSatisfy({ (0..<rows).contains($0) }),
      header[1]?.number == 0, let length = header[2]?.number, (1...(320 << 20)).contains(length),
      let compressed = header[3]?.number, compressed == size - (first.count - cursor.left),
      header[4] == nil, let h = header[5], h[1]?.number == rows, h[2]?.number == 6,
      h[3]?.number == 3, h[4]?.number == 3, let context = ZSTD_createDStream()
    else { throw CoastError.invalid }
    self.context = context
    self.length = length
    self.rows = rows
    self.selected = selected
    remaining = compressed
    guard ZSTD_isError(ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax, 24)) == 0 else {
      throw CoastError.invalid
    }
    try consume(cursor.take(cursor.left))
  }

  deinit { ZSTD_freeDStream(context) }

  func consume(_ bytes: Data) throws {
    guard !complete, bytes.count <= remaining else { throw CoastError.invalid }
    remaining -= bytes.count
    var buffer = Data(count: 128 << 10)
    try bytes.withUnsafeBytes { input in
      var source = ZSTD_inBuffer(src: input.baseAddress, size: input.count, pos: 0)
      while source.pos < source.size {
        try Task.checkCancellation()
        let before = source.pos
        let written = try buffer.withUnsafeMutableBytes { output in
          var dest = ZSTD_outBuffer(dst: output.baseAddress, size: output.count, pos: 0)
          let status = ZSTD_decompressStream(context, &dest, &source)
          guard ZSTD_isError(status) == 0, source.pos > before || dest.pos > 0 else {
            throw CoastError.invalid
          }
          complete = status == 0
          return dest.pos
        }
        guard expanded + written <= length,
          !complete || (remaining == 0 && source.pos == source.size)
        else { throw CoastError.invalid }
        if ranges.isEmpty {
          prefix.append(buffer.prefix(written))
          if prefix.count >= 2 << 20 || complete {
            try readLengths()
            collect(prefix, offset: 0)
            prefix = Data()
          }
        } else {
          collect(buffer.prefix(written), offset: expanded)
        }
        expanded += written
      }
    }
  }

  private func readLengths() throws {
    let reader = RawCursor(prefix)
    let levels = try RawCursor(reader.take(reader.word())).hybrid(rows, width: 1)
    guard levels.allSatisfy({ $0 == 1 }) else { throw CoastError.invalid }
    let sizes = try reader.delta(rows)
    var start = reader.index
    var retained = 0
    for (i, size) in sizes.enumerated() {
      guard size > 0, size <= length - start else { throw CoastError.invalid }
      if selected.contains(i) {
        retained += size
        guard retained <= 16 << 20 else { throw CoastError.unsupported }
        ranges.append((i, start..<(start + size)))
      }
      start += size
    }
    guard start == length else { throw CoastError.invalid }
  }

  private func collect(_ bytes: Data, offset: Int) {
    for (row, range) in ranges {
      let part = range.clamped(to: offset..<(offset + bytes.count))
      if !part.isEmpty {
        shapes[row, default: Data()].append(
          bytes[(part.lowerBound - offset)..<(part.upperBound - offset)])
      }
    }
  }

  func finish() throws -> [Int: Data] {
    guard complete, expanded == length, shapes.count == selected.count,
      ranges.allSatisfy({ shapes[$0.0]?.count == $0.1.count })
    else { throw CoastError.invalid }
    return shapes
  }
}

extension GeometryStream {
  // A bounding box across the date line may cover every longitude. Only
  // exclude a record when every component is provably outside the request.
  static func disjoint(_ paths: [[Point]], from regions: [Bounds]) -> Bool {
    !paths.isEmpty
      && paths.allSatisfy { path in
        guard let point = path.first else { return false }
        var minX = point.lon
        var maxX = point.lon
        var minY = point.lat
        var maxY = point.lat
        for p in path {
          minX = min(minX, p.lon)
          maxX = max(maxX, p.lon)
          minY = min(minY, p.lat)
          maxY = max(maxY, p.lat)
        }
        let box = Bounds(west: minX, south: minY, east: maxX, north: maxY)
        return maxX - minX < 180 && !regions.contains(where: box.intersects)
      }
  }
}
