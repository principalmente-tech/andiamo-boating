import Foundation

extension Bounds {
  public var dimensions: String {
    let width = abs(east - west)
    return String(
      format: "%.2f × %.2f NM", min(width, 360 - width) * cos(center.lat * .pi / 180) * 60,
      (north - south) * 60)
  }

  public var suggestedName: String {
    let origin = center
    let nearby = Overview.features.compactMap { feature -> (Double, String)? in
      guard let name = feature.name, !name.isEmpty, feature.selectable else { return nil }
      let distance = origin.miles(to: feature.position)
      return distance <= 30 ? (distance, name) : nil
    }
    return nearby.min(by: { $0 < $1 })?.1
      ?? String(
        format: "%.3f° N · %.3f° %@", origin.lat, abs(origin.lon), origin.lon < 0 ? "W" : "E")
  }

  // Subtraction produces nonoverlapping rectangles. Keep the original holes for
  // conservative containment at a boundary shared with a damaged cell.
  func removing(_ hole: Bounds) -> [Bounds] {
    let left = max(west, hole.west)
    let right = min(east, hole.east)
    let bottom = max(south, hole.south)
    let top = min(north, hole.north)
    guard left < right, bottom < top else { return [self] }
    return [
      Bounds(west: west, south: south, east: left, north: north),
      Bounds(west: right, south: south, east: east, north: north),
      Bounds(west: left, south: south, east: right, north: bottom),
      Bounds(west: left, south: top, east: right, north: north),
    ].filter { $0.west < $0.east && $0.south < $0.north }
  }

  // Parameter interval of a straight chart segment inside this footprint.
  func interval(_ a: Point, _ b: Point) -> ClosedRange<Double>? {
    var low = 0.0
    var high = 1.0
    for (start, delta, lower, upper) in [
      (a.lon, b.lon - a.lon, west, east), (a.lat, b.lat - a.lat, south, north),
    ] {
      if delta == 0 {
        guard (lower...upper).contains(start) else { return nil }
      } else {
        let x = (lower - start) / delta
        let y = (upper - start) / delta
        low = max(low, min(x, y))
        high = min(high, max(x, y))
        if low > high { return nil }
      }
    }
    return low...high
  }
}

extension Point {
  fileprivate func miles(to other: Point) -> Double {
    hypot((lon - other.lon) * cos((lat + other.lat) * .pi / 360), lat - other.lat) * 60
  }

  func toward(_ other: Point, fraction: Double) -> Point {
    Point(lon + (other.lon - lon) * fraction, lat + (other.lat - lat) * fraction)
  }
}

public struct Stretch: Sendable, Codable, Hashable {
  public enum State: String, Sendable, Codable {
    case saved = "Saved"
    case proposed = "Proposed"
    case uncovered = "Uncovered"
  }
  public let leg: Int
  public let start, end: Point
  public let state: State
  public var summary: String {
    let distance = Geodesic(start, end)?.nm ?? 0
    let label = distance < 0.01 ? "<0.01" : String(format: "%.2f", distance)
    return "Leg \(leg) · \(state.rawValue) · \(label) NM"
  }
}

public func coverage(
  path: [Point], areas: [SavedArea], proposal: Bounds?, replacing: UUID?, essential: Bool = false,
  now: Date = Date()
) -> [Stretch] {
  let remaining = areas.filter { $0.id != replacing }
  let saved: [LegFootprint]
  if essential {
    saved = ChartEvidence(areas: remaining, now: now).patches.filter { !$0.supplemental }.map {
      LegFootprint(regions: $0.regions, holes: $0.holes)
    }
  } else {
    saved = remaining.map {
      LegFootprint(regions: [$0.chart.area].compactMap { $0 }, holes: $0.chart.holes)
    }
  }
  let candidate = proposal.flatMap { $0.supported ? $0 : nil }
  let edges = saved.flatMap { $0.regions + $0.holes } + [candidate].compactMap { $0 }
  var result = [Stretch]()
  for (index, pair) in zip(path, path.dropFirst()).enumerated() {
    guard let leg = Geodesic(pair.0, pair.1) else { continue }
    let cuts = LegCuts(leg, boxes: edges)
    func state(_ p: Point) -> Stretch.State {
      if saved.contains(where: { $0.contains(p) }) { return .saved }
      return candidate?.contains(p) == true ? .proposed : .uncovered
    }
    var pieces = [(Span, Stretch)]()
    for label in [Stretch.State.saved, .proposed, .uncovered] {
      for span in cuts.spans({ state($0) == label }) {
        if !essential && span.lowerBound == span.upperBound { continue }
        let piece = Stretch(
          leg: index + 1, start: cuts.point(span.lowerBound), end: cuts.point(span.upperBound),
          state: label)
        pieces.append((span, piece))
      }
    }
    pieces.sort { ($0.0.lowerBound, $0.0.upperBound) < ($1.0.lowerBound, $1.0.upperBound) }
    result += pieces.map(\.1)
  }
  return result
}
