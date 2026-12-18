import Foundation

public struct Point: Hashable, Codable, Sendable {
  public let lon, lat: Double
  public init(_ lon: Double, _ lat: Double) {
    self.lon = lon
    self.lat = lat
  }
  var valid: Bool { (-180...180).contains(lon) && (-90...90).contains(lat) }
}

public struct Bounds: Hashable, Codable, Sendable {
  public let west, south, east, north: Double
  public init(west: Double, south: Double, east: Double, north: Double) {
    self.west = west
    self.south = south
    self.east = east
    self.north = north
  }
  public init(_ a: Point, _ b: Point) {
    let x = min(a.lon, b.lon)
    let y = max(a.lon, b.lon)
    self.init(
      west: y - x > 180 ? y : x, south: min(a.lat, b.lat), east: y - x > 180 ? x : y,
      north: max(a.lat, b.lat))
  }
  public static let basin = Bounds(west: -7, south: 29, east: 37, north: 47)
  public var center: Point {
    let mid = (west + east + (west > east ? 360 : 0)) / 2
    return Point(mid > 180 ? mid - 360 : mid, (south + north) / 2)
  }
  public func contains(_ p: Point) -> Bool {
    p.lat >= south && p.lat <= north
      && (west > east ? p.lon >= west || p.lon <= east : p.lon >= west && p.lon <= east)
  }
  public func intersects(_ b: Bounds) -> Bool {
    south <= b.north && north >= b.south
      && (west > east || b.west > b.east
        ? (west > east && b.west > b.east) || west <= b.east || b.west <= east
        : west <= b.east && east >= b.west)
  }
  var valid: Bool {
    Point(west, south).valid && Point(east, north).valid && west != east && south < north
  }
  public var cells: [Bounds] {
    guard valid else { return [] }
    let columns = west > east ? [(west, 180.0), (-180.0, east)] : [(west, east)]
    var blocks = [Bounds]()
    for (start, end) in columns.sorted(by: { $0.0 < $1.0 }) {
      for x in Int(floor(start * 10))..<Int(ceil(end * 10)) {
        for y in Int(floor(south * 10))..<Int(ceil(north * 10)) {
          blocks.append(
            Bounds(
              west: Double(x) / 10, south: Double(y) / 10, east: Double(x + 1) / 10,
              north: Double(y + 1) / 10))
        }
      }
    }
    return blocks
  }
}

public struct Feature: Hashable, Codable, Sendable, Identifiable {
  public let id, kind: String
  public let name: String?
  public let paths: [[Point]]
  public let tags: [String: String]
  /// Path count per WKB component. Positive counts group an exterior with
  /// its holes. Zero denotes a point or line, even when a line is closed.
  public let parts: [Int]?
  private(set) var measurement: ClearanceRecord?
  var sectors: [ShelterSector]?

  init(
    id: String, kind: String, name: String? = nil, paths: [[Point]], tags: [String: String] = [:],
    parts: [Int]? = nil, clearance: ClearanceRecord
  ) {
    self.init(id: id, kind: kind, name: name, paths: paths, tags: tags, parts: parts)
    measurement = clearance
  }

  public init(
    id: String, kind: String, name: String? = nil, paths: [[Point]], tags: [String: String] = [:],
    parts: [Int]? = nil
  ) {
    self.id = id
    self.kind = kind
    self.name = name
    self.paths = paths
    self.tags = tags
    self.parts = parts
  }
  public var position: Point { paths.first?.first ?? .init(.nan, .nan) }
}

public struct Layer: Sendable {
  public let revision: String
  public let features: [Feature]
  public let covered: [Bounds]
  public let gaps: [String]
  public init(revision: String, features: [Feature], covered: [Bounds], gaps: [String] = []) {
    self.revision = revision
    self.features = features
    self.covered = covered
    self.gaps = gaps
  }
}

public enum Overview {
  public static let credit = "© OpenStreetMap contributors"
  public static let resource = Bundle.module.url(forResource: "Basin", withExtension: "json")!
  public static let features: [Feature] =
    (try? JSONDecoder().decode([Feature].self, from: Data(contentsOf: resource))) ?? []
}
