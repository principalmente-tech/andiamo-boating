import Foundation

public enum DepthBand: String, CaseIterable, Sendable {
  case shelf = "Under 50 m"
  case slope = "50 to under 200 m"
  case deep = "200 to under 1,000 m"
  case basin = "1,000 m and deeper"

  init(_ metres: Float) {
    self = metres < 50 ? .shelf : metres < 200 ? .slope : metres < 1000 ? .deep : .basin
  }
}

public struct SeabedTile: Sendable {
  static let bytes = 37_248
  static let coverage = "emodnet__mean_2022"
  static let disposition = "inline; filename=\(coverage).tif"
  public let bounds: Bounds
  private let levels: [Float]
  public let retrieved: Date

  static func url(_ cell: Bounds) throws -> URL {
    guard cell.supported, cell.cells == [cell],
      let url = URL(
        string:
          "https://ows.emodnet-bathymetry.eu/wcs?service=WCS&version=2.0.1&request=GetCoverage&coverageId=\(coverage)&subset=Long(\(cell.west),\(cell.east))&subset=Lat(\(cell.south),\(cell.north))&format=image/tiff"
      )
    else { throw CoastError.invalid }
    return url
  }

  init(_ cell: Bounds, _ packet: WarningPacket, retrieved: Date = Date()) throws {
    let data = packet.data
    // Pin the entire non-geographic directory and GeoKeys of the qualified WCS
    // profile. Even an innocuous new tag requires a new decoder qualification.
    guard packet.status == 200, packet.media == "image/tiff",
      packet.disposition == Self.disposition,
      data.count == Self.bytes, cell.supported, cell.cells == [cell],
      digest(data.prefix(224) + data[352..<384]) == "X6+KZGVvDUUWkg9k8OlAEdI7SbRXuRSJQwbSpxV5gAQ="
    else { throw CoastError.invalid }
    let step = 1.0 / 960
    let transform = [step, 0, 0, cell.west, 0, -step, 0, cell.north, 0, 0, 0, 0, 0, 0, 0, 1]
    levels = try data.withUnsafeBytes { raw in
      for (index, expected) in transform.enumerated() {
        let value = Double(
          bitPattern: UInt64(
            bigEndian: raw.loadUnaligned(fromByteOffset: 224 + 8 * index, as: UInt64.self)))
        guard abs(value - expected) < 1e-11 else { throw CoastError.invalid }
      }
      return (0..<9216).map { index in
        Float(
          bitPattern: UInt32(
            bigEndian: raw.loadUnaligned(fromByteOffset: 384 + 4 * index, as: UInt32.self)))
      }
    }
    self.bounds = cell
    self.retrieved = retrieved
  }

  private func depth(_ column: Int, _ row: Int) -> Float? {
    let value = levels[row * 96 + column]
    // This basin profile has no useful values below -6000 m. Suppress
    // sentinels, land, ambiguous zero, non-finite and out-of-region extremes.
    return (-6000..<0).contains(value) ? -value : nil
  }
  var hasDepth: Bool { levels.contains { (-6000..<0).contains($0) } }

  public func depth(at point: Point) -> Float? {
    guard bounds.contains(point) else { return nil }
    let column = min(95, Int(floor((point.lon - bounds.west) * 960 + 1e-9)))
    let row = min(95, Int(floor((bounds.north - point.lat) * 960 + 1e-9)))
    return depth(column, row)
  }

  // Coalesce adjacent cells of the same shade, never interpolate depth.
  public func bands(_ draw: (Bounds, DepthBand) -> Void) {
    for row in 0..<96 {
      var start = 0
      while start < 96 {
        let band = depth(start, row).map(DepthBand.init)
        var end = start + 1
        while end < 96 && depth(end, row).map(DepthBand.init) == band { end += 1 }
        if let band {
          draw(
            Bounds(
              west: bounds.west + Double(start) / 960, south: bounds.north - Double(row + 1) / 960,
              east: bounds.west + Double(end) / 960, north: bounds.north - Double(row) / 960), band)
        }
        start = end
      }
    }
  }
}
