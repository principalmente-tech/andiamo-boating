import Foundation

extension Bounds {
  var supported: Bool {
    valid && west < east && Bounds.basin.contains(Point(west, south))
      && Bounds.basin.contains(Point(east, north))
  }
}

extension Feature {
  var footprint: Bounds? {
    var west = 180.0
    var east = -180.0
    var south = 90.0
    var north = -90.0
    for path in paths {
      for p in path {
        guard p.valid else { return nil }
        west = min(west, p.lon)
        east = max(east, p.lon)
        south = min(south, p.lat)
        north = max(north, p.lat)
      }
    }
    guard west <= east else { return nil }
    return Bounds(west: west, south: south, east: east, north: north)
  }
  // Measure segments as well as vertices. Use even-odd containment for polygon holes.
  func distance(to p: Point) -> Double {
    let scale = cos(p.lat * .pi / 180)
    var nearest = Double.infinity
    for path in paths {
      guard var a = path.first else { continue }
      for b in path {
        let dx = (b.lon - a.lon) * scale
        let dy = b.lat - a.lat
        let x = (p.lon - a.lon) * scale
        let y = p.lat - a.lat
        let norm = dx * dx + dy * dy
        let t = norm > 0 ? max(0, min(1, (x * dx + y * dy) / norm)) : 0
        nearest = min(nearest, hypot(x - t * dx, y - t * dy))
        a = b
      }
    }
    for polygon in polygons {
      var inside = false
      for ring in polygon {
        for (a, b) in zip(ring, ring.dropFirst()) where (a.lat > p.lat) != (b.lat > p.lat) {
          if p.lon < (b.lon - a.lon) * (p.lat - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
        }
      }
      if inside { return 0 }
    }
    return nearest / scale
  }
  var selectable: Bool { kind != "land" && kind != "water" && !id.hasPrefix("pm/") }
}

public struct Snapshot: Sendable, Hashable, Codable {
  public var center = Bounds.basin.center
  public var span = 47.0
  public var first, second: Point?
  public var selectedID: String?
  public var area: Bounds?
  public var holes = [Bounds]()
  public var features = [Feature]()
  public var downloaded: Date?
  public var messages = [String]()
  public var revisions = [String]()
  public var editionProfile: EditionProfile?
  public var issue: Date?
  public var expires: Date?
  public var request: RequestWindow?
  public var layers: [Supplement]?
  public var stretches: [Stretch]?
  public var detail: [DetailPatch]?
  var names: [String: [Int]]?
  public init() {}
  public var selection: Bounds? {
    guard let first, let second else { return nil }
    let b = Bounds(first, second)
    return b.valid ? b : nil
  }
  public var canDownload: Bool { selection?.supported == true }
  public var selected: Feature? {
    guard let id = selectedID else { return nil }
    return detail?.first(where: { $0.contains(center) })?.features.first {
      $0.id == id && $0.selectable
    }
      ?? features.first { $0.id == id && $0.selectable }
      ?? Overview.features.first { $0.id == id && $0.selectable }
  }
  public func matches(_ p: Point, tolerance: Double) -> [Feature] {
    var candidates = Overview.features.filter(\.selectable)
    if hasDetail(at: p) {
      candidates.removeAll { $0.kind == "port" }
      candidates += (detail?.first(where: { $0.contains(p) })?.features ?? features).filter(
        \.selectable)
    }
    return candidates.compactMap { feature -> (Feature, Double)? in
      let d = feature.distance(to: p)
      return d <= tolerance ? (feature, d) : nil
    }.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }.map(\.0)
  }
  mutating func validateView() {
    if !(-12...42).contains(center.lon) || !(24...52).contains(center.lat)
      || !(0.002...47).contains(span)
    {
      center = Bounds.basin.center
      span = 47
    }
    if selectedID != nil && selected == nil && selectedID?.hasPrefix("gem/") != true {
      selectedID = nil
      messages.append("Selected mark unavailable")
    }
  }
}

public enum Meaning: String, Sendable { case display, original }
public enum Operation: Sendable { case retrieve, derive, retain, bundle, share }
public struct Source: Sendable {
  public var meaning: Meaning
  public var extent = Bounds.basin
  public var rights: Set<Operation> = [.retrieve, .derive, .retain]
  public var validity = DateInterval(start: .distantPast, end: .distantFuture)
  public var enabled = true
  public var price = 0
  public var resolution: Double
  public init(_ meaning: Meaning, resolution: Double) {
    self.meaning = meaning
    self.resolution = resolution
  }
  public func eligible(
    _ area: Bounds, meaning: Meaning, interval: DateInterval, maximumStep: Double, budget: Int = 0
  ) -> Bool {
    enabled && price <= budget && self.meaning == meaning && resolution <= maximumStep
      && rights.isSuperset(of: [.retrieve, .derive, .retain]) && validity.start <= interval.start
      && validity.end >= interval.end && extent.contains(Point(area.west, area.south))
      && extent.contains(Point(area.east, area.north))
  }
  public static let registry = [
    Source(.display, resolution: 2.2), Source(.original, resolution: 0),
  ]
}

extension Snapshot {
  // Private pins are restored separately from replaceable chart records.
  public mutating func validateGemSelection(_ gems: [Gem]) {
    guard let id = selectedID, id.hasPrefix("gem/") else { return }
    if !gems.contains(where: { "gem/" + $0.id.uuidString == id }) { selectedID = nil }
  }
}
