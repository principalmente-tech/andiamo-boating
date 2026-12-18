import Foundation

// Decode only the length-delimited and varint fields used by the MVT container,
// layer and feature messages. Leave attribute values and other layers opaque.
private struct PMMessage {
  var numbers = [Int: Int]()
  var blocks = [Int: [ArraySlice<UInt8>]]()

  init(_ bytes: ArraySlice<UInt8>) throws {
    var reader = PMInput(bytes: bytes)
    var count = 0
    while !reader.bytes.isEmpty {
      let key = try reader.integer()
      let field = key >> 3
      count += 1
      guard field > 0, field < 1 << 29, count <= 100_000 else { throw CoastError.invalid }
      switch key & 7 {
      case 0:
        guard numbers[field] == nil else { throw CoastError.invalid }
        numbers[field] = try reader.integer()
      case 2:
        let length = try reader.integer()
        blocks[field, default: []].append(try reader.take(length))
      default: throw CoastError.invalid
      }
    }
  }

  func one(_ field: Int) throws -> ArraySlice<UInt8> {
    guard let elements = blocks[field], elements.count == 1 else { throw CoastError.invalid }
    return elements[0]
  }
}

private struct GridPoint: Equatable {
  let x: Double
  let y: Double

  // MVT buffers can extend past the associated tile. Clip only display
  // geometry and preserve all rings for the renderer's even-odd fill.
  static func clip(_ input: [Self], extent: Double) -> [Self] {
    var ring = input
    for edge in [0.0, extent] {
      for axis in [\Self.x, \Self.y] {
        guard var last = ring.last else { return [] }
        var output = [Self]()
        for p in ring {
          let a = last[keyPath: axis] - edge
          let b = p[keyPath: axis] - edge
          let outside = edge == 0 ? b < 0 : b > 0
          if outside != (edge == 0 ? a < 0 : a > 0) {
            let t = a / (a - b)
            output.append(Self(x: last.x + (p.x - last.x) * t, y: last.y + (p.y - last.y) * t))
          }
          if !outside { output.append(p) }
          last = p
        }
        ring = output
      }
    }
    return ring
  }
}

struct PMTile: Hashable {
  static let side = 4096
  let x: Int
  let y: Int

  // PMTiles offsets the order-12 Hilbert distance by every previous zoom.
  var id: Int {
    var a = x
    var b = y
    var result = (Self.side * Self.side - 1) / 3
    var scale = Self.side / 2
    while scale > 0 {
      let rx = a & scale == 0 ? 0 : 1
      let ry = b & scale == 0 ? 0 : 1
      result += scale * scale * ((3 * rx) ^ ry)
      if ry == 0 {
        if rx == 1 {
          a = scale - 1 - a
          b = scale - 1 - b
        }
        swap(&a, &b)
      }
      scale /= 2
    }
    return result
  }

  static func covering(_ cell: Bounds) throws -> [Self] {
    let n = Double(side)
    guard cell.west >= -180, cell.east <= 180, cell.south >= -85, cell.north <= 85,
      cell.west < cell.east, cell.south < cell.north,
      cell.east - cell.west <= 0.101, cell.north - cell.south <= 0.101
    else {
      throw CoastError.unsupported
    }
    func column(_ lon: Double) -> Double { n * (lon + 180) / 360 }
    func row(_ lat: Double) -> Double { n * (1 - asinh(tan(lat * .pi / 180)) / .pi) / 2 }
    let columns = Int(column(cell.west))..<Int(ceil(column(cell.east)))
    let rows = Int(row(cell.north))..<Int(ceil(row(cell.south)))
    return columns.flatMap { x in rows.map { Self(x: x, y: $0) } }
  }

  private func decode(_ bytes: ArraySlice<UInt8>, extent: Int) throws -> [[Point]] {
    var reader = PMInput(bytes: bytes)
    var rings = [[Point]]()
    var u = 0
    var v = 0
    func delta() throws -> Int {
      let value = try reader.integer()
      guard value <= 8 * extent else { throw CoastError.invalid }
      return (value >> 1) ^ -(value & 1)
    }
    func vertex() throws -> GridPoint {
      u += try delta()
      v += try delta()
      guard abs(u) <= extent * 2, abs(v) <= extent * 2 else { throw CoastError.invalid }
      return GridPoint(x: Double(u), y: Double(v))
    }
    let n = Double(Self.side)
    let size = Double(extent)
    while !reader.bytes.isEmpty {
      guard try reader.integer() == 9 else { throw CoastError.invalid }
      var ring = [try vertex()]
      let command = try reader.integer()
      let count = command >> 3
      guard command & 7 == 2, count >= 2, count <= 200_000 else { throw CoastError.invalid }
      for _ in 0..<count { ring.append(try vertex()) }
      guard try reader.integer() == 15 else { throw CoastError.invalid }
      let clipped = GridPoint.clip(ring, extent: size)
      guard clipped.count >= 3 else { continue }
      var points = clipped.map {
        let lon = (Double(x) + $0.x / size) * 360 / n - 180
        let lat = atan(sinh(.pi * (1 - 2 * (Double(y) + $0.y / size) / n))) * 180 / .pi
        return Point(lon, lat)
      }
      points.append(points[0])
      rings.append(points)
    }
    return rings
  }

  func polygons(_ bytes: [UInt8]) throws -> [Feature] {
    let tile = try PMMessage(bytes[...])
    var result = [Feature]()
    var seen = Set<String>()
    for layerData in tile.blocks[3] ?? [] {
      let layer = try PMMessage(layerData)
      let name = String(decoding: try layer.one(1), as: UTF8.self)
      guard name == "water" || name == "earth" else { continue }
      let extent = layer.numbers[5] ?? 4096
      guard seen.insert(name).inserted, layer.numbers[15] == 2, extent == 4096 else {
        throw CoastError.invalid
      }
      for (index, data) in (layer.blocks[2] ?? []).enumerated() {
        let feature = try PMMessage(data)
        guard feature.numbers[3] == 3 else { continue }
        let paths = try decode(feature.one(4), extent: extent)
        if !paths.isEmpty {
          result.append(
            Feature(
              id: "pm/\(id)/\(name)/\(index)", kind: name == "earth" ? "land" : "water",
              paths: paths))
        }
      }
    }
    return result
  }
}
