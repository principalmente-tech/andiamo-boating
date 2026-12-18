import Coast
import Foundation

// Keep the decoded original rows before clipping to the verified chart.
// Fingerprinting the replacement then extends the equality check across
// the separate process with networking denied.
actor VisitComparison {
  private var originals = [String: Feature]()

  func extract(_ cells: [Bounds], _ transport: any RangeTransport) async throws -> Layer {
    let original = try await extractRaw(cells, transport: transport)
    for feature in original.features where Self.relevant(feature) {
      originals[feature.id] = feature
    }
    return original
  }

  private static func relevant(_ feature: Feature) -> Bool {
    feature.id.hasPrefix("osm/")
      && (!feature.stopRoles.isEmpty || feature.kind == "berth"
        || feature.kind == "sounding" || feature.kind == "mooring")
  }

  func verify(_ chart: Snapshot) throws {
    defer { originals.removeAll() }
    let installed = chart.features.filter(Self.relevant)
    guard !originals.isEmpty, !installed.isEmpty,
      installed.allSatisfy({ $0 == originals[$0.id] })
    else { throw CoastError.invalid }
    print(
      "Original and installed stop records", originals.count, installed.count,
      "all retained fields identical")
    Self.report(Array(originals.values), stage: "Original")
    Self.report(installed, stage: "Installed")
  }

  static func report(_ features: [Feature], stage: String) {
    let rows = features.filter(Self.relevant)
    let marinas = rows.filter {
      $0.stopRoles.contains("Marina") || $0.stopRoles.contains("Anchorage")
    }
    func fields(_ items: [Feature], _ terms: [String]) -> [String: Int] {
      let keys = items.flatMap { $0.tags.keys }.filter { key in
        terms.contains { key.localizedCaseInsensitiveContains($0) }
      }
      return Dictionary(grouping: keys, by: { $0 }).mapValues(\.count)
    }
    let direction = [
      "shelter", "protection", "exposure", "exposed", "direction", "sector", "swell", "wind",
      "fetch",
    ]
    print(
      stage, "marinas and anchorages", marinas.count, "directional candidates",
      fields(marinas, direction))
    print(
      stage, "public records", rows.count, "depth",
      fields(rows, ["depth", "sounding", "datum", "drying"]),
      "berth",
      fields(
        rows, ["berth", "capacity", "maxdraft", "maxdraught", "maxwidth", "maxbeam", "maxlength"]),
      "directional candidates", fields(rows, direction))
  }

  static func visit(_ area: SavedArea, cold: Bool) throws {
    let stage = cold ? "Reopened" : "Replacement"
    if cold { report(area.chart.features, stage: stage) }
    let stops = StopIndex(snapshot: area.chart, gems: []).stops.filter { $0.waterCandidate != nil }
    guard let retrieved = area.chart.downloaded else { throw CoastError.invalid }
    print(
      stage, "exact public pins", stops.count, "forecast storage", area.forecastBytes,
      "additional comparison requests and bytes", 0)
    let departure = Date(
      timeIntervalSince1970: ceil(retrieved.timeIntervalSince1970 / 3600) * 3600 + 3600)
    for stop in stops.sorted(by: { $0.id < $1.id }).prefix(4) {
      guard let point = stop.waterCandidate else { continue }
      // Short synthetic timing baseline solely for sampling a three-hour
      // visit at the real pin. No routing, landing or clearance claim.
      let zones = PortZone.candidates(point)
      let timing = TripTiming(
        homeZone: "UTC", departure: departure, knots: 9, stay: 10800,
        stopZone: zones.count == 1 ? zones.first : nil)
      let line = [Point(point.lon, point.lat - 0.001), point]
      let schedule = Schedule(out: line, home: [], timing: timing)
      let sea = try SeaPassage(
        out: line, back: [], timing: timing, schedule: schedule, boat: TripBoat(), areas: [area],
        now: Date())
      let fit = StopFit.lines(
        stop: stop, point: point, areas: [area], boat: TripBoat(), width: PassageWidth(),
        approach: nil)
      let comparison = VisitShelter(stop: stop, point: point, timing: timing, visit: sea.stop)
      print(
        stage, "exact public pin", stop.id, "visit", schedule.arrival as Any, schedule.leave as Any,
        fit, comparison.summary, "detail rows", comparison.details.count)
    }
  }
}
