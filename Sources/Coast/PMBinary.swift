import CZlib
import Foundation

// Validate gzip trailer, exact member length and expansion before parsing any payload.
func pmExpand(_ compressed: Data, limit: Int) throws -> [UInt8] {
  guard compressed.count >= 18, compressed.count <= 16 << 20, (1...16 << 20).contains(limit) else {
    throw CoastError.invalid
  }
  var stream = z_stream()
  guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
    throw CoastError.invalid
  }
  defer { inflateEnd(&stream) }
  var output = [UInt8]()
  var chunk = [UInt8](repeating: 0, count: min(limit + 1, 65536))
  try compressed.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
    stream.avail_in = uInt(input.count)
    repeat {
      let status = chunk.withUnsafeMutableBufferPointer {
        stream.next_out = $0.baseAddress
        stream.avail_out = uInt($0.count)
        return inflate(&stream, Z_NO_FLUSH)
      }
      guard status == Z_OK || status == Z_STREAM_END, stream.total_out <= limit else {
        throw CoastError.invalid
      }
      output.append(contentsOf: chunk.prefix(chunk.count - Int(stream.avail_out)))
      if status == Z_STREAM_END {
        guard stream.avail_in == 0 else { throw CoastError.invalid }
        break
      }
    } while true
  }
  return output
}

struct PMInput {
  var bytes: ArraySlice<UInt8>

  mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
    guard count <= bytes.count else { throw CoastError.invalid }
    defer { bytes = bytes.dropFirst(count) }
    return bytes.prefix(count)
  }

  mutating func integer() throws -> Int {
    var value = 0
    for shift in stride(from: 0, through: 56, by: 7) {
      guard let b = bytes.popFirst() else { throw CoastError.invalid }
      value |= Int(b & 127) << shift
      if b < 128 {
        guard shift == 0 || b != 0 else { throw CoastError.invalid }
        return value
      }
    }
    throw CoastError.invalid
  }
}

struct PMEntry {
  let ids: Range<Int>
  let bytes: Range<Int>
  let leaf: Bool
}

func pmDirectory(_ data: [UInt8], ids: Range<Int>, leaves: Range<Int>, tiles: Range<Int>) throws
  -> [PMEntry]
{
  var reader = PMInput(bytes: data[...])
  let n = try reader.integer()
  guard (1...250_000).contains(n), n <= reader.bytes.count / 4 else { throw CoastError.invalid }
  var start = 0
  var starts = [Int]()
  for index in 0..<n {
    let delta = try reader.integer()
    guard delta < ids.upperBound - start, index == 0 || delta > 0 else { throw CoastError.invalid }
    start += delta
    starts.append(start)
  }
  guard starts[0] == ids.lowerBound else { throw CoastError.invalid }
  starts.append(ids.upperBound)
  let runs = try (0..<n).map { _ in try reader.integer() }
  let lengths = try (0..<n).map { _ in try reader.integer() }
  var result = [PMEntry]()
  for index in 0..<n {
    let run = runs[index]
    let leaf = run == 0
    let section = leaf ? leaves : tiles
    let encoded = try reader.integer()
    let offset: Int
    if encoded == 0 {
      guard let previous = result.last, previous.leaf == leaf else { throw CoastError.invalid }
      offset = previous.bytes.upperBound
    } else {
      guard encoded <= section.count else { throw CoastError.invalid }
      offset = section.lowerBound + (encoded - 1)
    }
    let length = lengths[index]
    let first = starts[index]
    let end = starts[index + 1]
    guard run <= end - first, length > 0, length <= section.upperBound - offset, length <= 16 << 20
    else {
      throw CoastError.invalid
    }
    result.append(
      PMEntry(
        ids: first..<(leaf ? end : first + run), bytes: offset..<(offset + length), leaf: leaf))
  }
  guard reader.bytes.isEmpty else { throw CoastError.invalid }
  let sorted = result.sorted { $0.bytes.lowerBound < $1.bytes.lowerBound }
  for (a, b) in zip(sorted, sorted.dropFirst()) where a.bytes.overlaps(b.bytes) {
    guard !a.leaf, !b.leaf, a.bytes == b.bytes else { throw CoastError.invalid }
  }
  return result
}

struct PMHeader {
  let root, metadata, leaves, tiles, ids: Range<Int>

  init(_ header: Data, size: Int) throws {
    let bytes = [UInt8](header)
    guard bytes.count == 127, bytes.prefix(8).elementsEqual("PMTiles\u{03}".utf8),
      bytes[96...99].elementsEqual([1, 2, 2, 1]), bytes[100] == 0, bytes[101] == 15
    else {
      throw CoastError.invalid
    }
    func coordinate(_ index: Int) -> Int32 {
      Int32(
        bitPattern: bytes[index..<(index + 4)].reversed().reduce(UInt32(0)) {
          ($0 << 8) | UInt32($1)
        })
    }
    guard coordinate(102) == -1_800_000_000, coordinate(110) == 1_800_000_000,
      (-900_000_000 ... -850_000_000).contains(coordinate(106)),
      (850_000_000...900_000_000).contains(coordinate(114))
    else {
      throw CoastError.invalid
    }
    func section(_ start: Int) throws -> Range<Int> {
      func word(_ index: Int) -> UInt64 {
        bytes[index..<(index + 8)].reversed().reduce(0) { ($0 << 8) | UInt64($1) }
      }
      guard let offset = Int(exactly: word(start)), let length = Int(exactly: word(start + 8)),
        offset >= 127, offset <= size, length > 0, length <= size - offset
      else {
        throw CoastError.invalid
      }
      return offset..<(offset + length)
    }
    root = try section(8)
    metadata = try section(24)
    leaves = try section(40)
    tiles = try section(56)
    ids = 0..<((1 << 32) - 1) / 3
    let ranges = [root, metadata, leaves, tiles].sorted { $0.lowerBound < $1.lowerBound }
    guard root.upperBound <= 16384, metadata.count <= 1 << 20,
      zip(ranges, ranges.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound })
    else {
      throw CoastError.invalid
    }
  }
}
