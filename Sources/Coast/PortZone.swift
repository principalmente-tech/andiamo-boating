import Foundation

public enum PortZone {
  public static let credit =
    "Timezone Boundary Builder 2026f · © OpenStreetMap contributors · ODbL 1.0 · openstreetmap.org/copyright"

  private static let polygons: [(Bounds, Feature)] = {
    guard let url = Bundle.module.url(forResource: "PortZones.json", withExtension: "gz"),
      let bytes = try? pmExpand(Data(contentsOf: url), limit: 3 << 20),
      let features = try? JSONDecoder().decode([Feature].self, from: Data(bytes))
    else { return [] }
    return features.compactMap { polygon in
      polygon.footprint.map { ($0, polygon) }
    }
  }()

  /// Only a single interior match can set a clock automatically.
  public static func candidates(_ point: Point) -> [String] {
    guard Bounds.basin.contains(point) else { return [] }
    // Allow 500 m for approximate borders, including the extract's 0.001° simplification.
    // Feature.distance returns longitude degrees at the query latitude.
    let radius = 500 / scale(at: point.lat).x
    let window = Bounds(
      west: point.lon - radius, south: point.lat - radius,
      east: point.lon + radius, north: point.lat + radius)
    var nearby = Set<String>()
    var interior = Set<String>()
    for (bounds, polygon) in polygons where bounds.intersects(window) {
      let edges = Feature(id: polygon.id, kind: "boundary", paths: polygon.paths, parts: [])
      if edges.distance(to: point) <= radius {
        nearby.insert(polygon.id)
      } else if polygon.distance(to: point) == 0 {
        interior.insert(polygon.id)
      }
    }
    let matches = nearby.union(interior)
    guard matches.count > 1 || !interior.isEmpty,
      matches.allSatisfy({ TimeZone(identifier: $0) != nil })
    else { return [] }
    return matches.sorted()
  }

  private static let identifiers = Set(TimeZone.knownTimeZoneIdentifiers + ["UTC"]).sorted()

  public static func search(_ text: String) -> [String] {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: " ", with: "_")
    guard !query.isEmpty else { return identifiers }
    return identifiers.filter {
      $0.range(
        of: query, options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX")) != nil
    }
  }
}
