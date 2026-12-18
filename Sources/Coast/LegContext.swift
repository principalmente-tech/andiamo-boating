import Foundation

public struct PassageWidth: Codable, Hashable, Sendable {
  public let beam, extra: Double?
  public var radius: Double { (beam ?? 0) / 2 + (extra ?? 0) }

  public init() {
    beam = nil
    extra = nil
  }

  public init(beam: Double?, extra: Double?) throws {
    if let beam, !beam.isFinite || beam <= 0 { throw PlotError.invalid }
    if let extra, !extra.isFinite || extra < 0 { throw PlotError.invalid }
    self.beam = beam
    self.extra = extra
    guard radius.isFinite else { throw PlotError.invalid }
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      beam: values.decodeIfPresent(Double.self, forKey: .beam),
      extra: values.decodeIfPresent(Double.self, forKey: .extra))
  }
}

// ChartEvidence already subtracts higher-ranked regions and damaged cells.
// Sweep the sides of these disjoint rectangles once per request. Only exposed
// sides count as gaps. Internal seams can be crossed even by wide passages.
private func outline(_ regions: [Bounds]) -> [[Point]] {
  var paths = [[Point]]()
  for vertical in [true, false] {
    var events = [Double: [Double: Int]]()
    for box in regions {
      let lower = vertical ? box.south : box.west
      let upper = vertical ? box.north : box.east
      for side in vertical ? [box.west, box.east] : [box.south, box.north] {
        events[side, default: [:]][lower, default: 0] += 1
        events[side, default: [:]][upper, default: 0] -= 1
      }
    }
    for (side, changes) in events {
      var count = 0
      var previous = 0.0
      func point(_ x: Double) -> Point { vertical ? Point(side, x) : Point(x, side) }
      for (x, change) in changes.sorted(by: { $0.key < $1.key }) {
        if count == 1 { paths.append([point(previous), point(x)]) }
        count += change
        previous = x
      }
    }
  }
  return paths
}

// Cache immutable feature bounds and uncertainty groups for every candidate
// edge. A large positional error on one feature cannot enlarge another.
struct LegLayer: Sendable {
  struct Barrier: Sendable {
    let feature: Feature
    let extent: Bounds
    let schedule: CrossingWindow?
  }

  let validity: Range<Date>?
  let vertical: [Feature]
  let footprint: LegFootprint
  let edges: [[Point]]
  let accuracy: Double?
  let coasts: [Feature]
  let shoreRadius: Double
  let groups: [Double: [Barrier]]

  init(_ patch: EvidencePatch, accuracy: Double?, width: PassageWidth, validity: Range<Date>?) {
    self.validity = validity
    vertical = patch.features.filter { $0.clearance != nil || $0.clearanceGap != nil }
    self.accuracy = accuracy
    footprint = LegFootprint(regions: patch.regions, holes: patch.holes)
    edges = outline(patch.regions)
    coasts = patch.features.filter { $0.kind == "coastline" }
    shoreRadius = width.radius + max(accuracy ?? 0, coasts.map(\.uncertaintyMetres).max() ?? 0)
    var grouped = [Double: [Barrier]]()
    for feature in patch.features where feature.kind != "coastline" && feature.restrictive {
      if Task.isCancelled { break }
      guard let extent = feature.footprint else { continue }
      let radius = width.radius + max(accuracy ?? 0, feature.uncertaintyMetres)
      grouped[radius, default: []].append(
        Barrier(feature: feature, extent: extent, schedule: CrossingWindow(feature)))
    }
    groups = grouped
  }
}

struct LegContext: Sendable {
  let boat: TripBoat
  let width: PassageWidth
  let patches: [EvidencePatch]
  let notices: [Notice]
  let footprints: [LegFootprint]
  let edges: [Bounds]
  let gaps: [[Point]]
  let layers: [LegLayer]
  let timed: Bool
  let stalePeriods: [UUID: Date]

  init(
    areas: [SavedArea], notices: [Notice], now: Date, width: PassageWidth = PassageWidth(),
    boat: TripBoat = TripBoat()
  ) {
    self.boat = boat
    stalePeriods = areas.reduce(into: [:]) { periods, source in
      if source.release.stale(at: now) { periods[source.id] = source.release.period }
    }
    self.width = width
    self.notices = notices.filter {
      $0.family == .navigation && $0.action != .cancel && $0.issued <= now
        && ($0.end ?? .distantFuture) > now && ($0.retainUntil ?? .distantFuture) > now
    }
    patches = ChartEvidence(areas: areas, now: now).patches
    footprints = patches.filter { !$0.supplemental }.map {
      LegFootprint(regions: $0.regions, holes: $0.holes)
    }
    edges = patches.flatMap { $0.regions + $0.holes }
    let boundary = outline(footprints.flatMap(\.regions))
    if width.radius == 0 {
      // Four exposed sides at one vertex identify a corner-only connection.
      var degree = [Point: Int]()
      for path in boundary {
        for vertex in path { degree[vertex, default: 0] += 1 }
      }
      gaps = degree.compactMap { $0.value == 4 ? [$0.key] : nil }
    } else {
      gaps = boundary
    }
    var valid = [UUID: Range<Date>]()
    var known = [UUID: Double]()
    for source in areas {
      if source.chart.issue != nil || source.chart.expires != nil, source.chart.current(now) {
        valid[source.id] =
          (source.chart.issue ?? .distantPast)..<(source.chart.expires ?? .distantFuture)
      }
      if let value = source.chart.profile.accuracyMetres, value.isFinite && value >= 0 {
        known[source.id] = value
      }
    }
    layers = patches.map {
      LegLayer($0, accuracy: known[$0.id], width: width, validity: valid[$0.id])
    }
    timed =
      layers.contains {
        ($0.validity != nil && !$0.vertical.isEmpty)
          || $0.vertical.contains { $0.clearance?.adjustments.isEmpty == false }
      }
      || self.notices.contains { $0.kind == .closure && !$0.shapes.isEmpty }
      || layers.contains { $0.groups.values.contains { $0.contains { $0.schedule != nil } } }
  }
}
