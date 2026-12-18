import Foundation

private let tolerance = 0.00002

struct LegGeometry {
  let leg: Geodesic
  private let extent: Bounds

  init(_ leg: Geodesic) {
    self.leg = leg
    var high = max(leg.start.lat, leg.end.lat)
    if leg.bearing < 90 || leg.bearing > 270 {
      let s = crossing(0...leg.meters) { cos(leg.position($0).heading * .pi / 180) }
      high = max(high, leg.point(at: s).lat)
    }
    extent = Bounds(
      west: min(leg.start.lon, leg.end.lon), south: min(leg.start.lat, leg.end.lat),
      east: max(leg.start.lon, leg.end.lon), north: high)
  }

  private func nearby(_ a: Point, _ b: Point, _ r: Double) -> Bool {
    let d = (r + tolerance) / 60000
    return min(a.lon, b.lon) <= extent.east + d && max(a.lon, b.lon) >= extent.west - d
      && min(a.lat, b.lat) <= extent.north + d && max(a.lat, b.lat) >= extent.south - d
  }

  func nearby(_ box: Bounds, radius: Double) -> Bool {
    nearby(Point(box.west, box.south), Point(box.east, box.north), radius)
  }

  private func circle(_ p: Point, radius: Double) -> [Span] {
    guard nearby(p, p, radius) else { return [] }
    let foot = leg.project(p)
    func residual(_ s: Double) -> Double { (Geodesic(leg.point(at: s), p)?.meters ?? 0) - radius }
    guard residual(foot.along) <= tolerance else { return [] }
    if radius == 0 || residual(foot.along) >= 0 { return [foot.along...foot.along] }
    let lower = residual(0) <= 0 ? 0 : crossing(0...foot.along, residual)
    let upper = residual(leg.meters) <= 0 ? leg.meters : crossing(foot.along...leg.meters, residual)
    return [lower...upper]
  }

  private func edge(_ a: Point, _ b: Point, radius r: Double) -> [Span] {
    guard a != b, nearby(a, b, r) else { return [] }
    // A link within r lies within r of both the leg and the edge. Use the
    // least scale over that intersection so a distant part of a long edge
    // does not close a narrow channel. End caps use exact distances.
    let margin = min(r / 100000, 30)
    let north = min(extent.north, max(a.lat, b.lat))
    let south = max(extent.south, min(a.lat, b.lat))
    let x = scale(at: min(89, north + margin)).x
    let y = scale(at: max(0, south - margin)).y
    let dx = (b.lon - a.lon) * x
    let dy = (b.lat - a.lat) * y
    let length = hypot(dx, dy)
    let u = dx / length
    let v = dy / length
    func inside(_ s: Double) -> Bool {
      let p = leg.point(at: s)
      let east = (p.lon - a.lon) * x
      let north = (p.lat - a.lat) * y
      let along = east * u + north * v
      return along >= -tolerance && along <= length + tolerance
        && abs(east * v - north * u) <= r + tolerance
    }
    var cuts = leg.roots(origin: a, x: x * v, y: -y * u, target: r)
    if r > 0 { cuts += leg.roots(origin: a, x: x * v, y: -y * u, target: -r) }
    if r == 0 && cuts.count < 2 { return cuts.filter(inside).map { $0...$0 } }
    cuts += leg.roots(origin: a, x: x * u, y: y * v)
    cuts += leg.roots(origin: b, x: x * u, y: y * v)
    cuts += [0, leg.meters]
    return partition(cuts, inside: inside)
  }

  func boundary(_ paths: [[Point]], radius: Double) throws -> [Span] {
    var spans = [Span]()
    for path in paths {
      try Task.checkCancellation()
      if path.count == 1 || radius > 0 {
        for (index, point) in path.enumerated() {
          if index.isMultiple(of: 256) { try Task.checkCancellation() }
          spans += circle(point, radius: radius)
        }
      }
      for (i, pair) in zip(path, path.dropFirst()).enumerated() {
        if i.isMultiple(of: 256) { try Task.checkCancellation() }
        spans += edge(pair.0, pair.1, radius: radius)
      }
    }
    return union(spans)
  }

  func intersections(_ feature: Feature, radius: Double) throws -> [Span] {
    var spans = try boundary(feature.paths, radius: radius)
    let polygons = feature.polygons
    if !polygons.isEmpty {
      let cuts = [0.0, leg.meters] + spans.flatMap { [$0.lowerBound, $0.upperBound] }
      spans += partition(cuts) { s in
        let p = leg.point(at: s)
        return polygons.contains { rings in
          var inside = false
          for ring in rings {
            for (a, b) in zip(ring, ring.dropFirst()) where (a.lat > p.lat) != (b.lat > p.lat) {
              let fraction = (p.lat - a.lat) / (b.lat - a.lat)
              if p.lon < a.lon + fraction * (b.lon - a.lon) { inside.toggle() }
            }
          }
          return inside
        }
      }
    }
    let merged = union(spans)
    guard feature.prohibited, !feature.solid, let direction = feature.direction else {
      return merged
    }
    // Heading changes monotonically on a Mediterranean geodesic.
    let initial = leg.bearing
    let final = leg.position(leg.meters).heading
    var cuts = [Double]()
    for limit in [direction.lowerBound, direction.upperBound.truncatingRemainder(dividingBy: 360)]
    where (initial - limit) * (final - limit) < 0 {
      cuts.append(crossing(0...leg.meters) { leg.position($0).heading - limit })
    }
    return merged.flatMap { span in
      partition([span.lowerBound, span.upperBound] + cuts.filter(span.contains)) { s in
        let h = leg.position(s).heading
        return direction.contains(h) || direction.contains(h + 360)
      }
    }
  }

  func land(_ coasts: [Feature], within spans: [Span], accuracy: Double, clearance: Double = 0)
    throws -> [Span]
  {
    guard !coasts.isEmpty else { return [] }
    var hits = [Span]()
    var paths = [[Point]]()
    for feature in coasts {
      // Only directed linework carries the land-left convention. WKB
      // polygon components define their interiors independently of winding.
      paths += feature.lines
      hits += try intersections(
        feature, radius: max(accuracy, feature.uncertaintyMetres) + clearance)
    }
    let edges = union(hits)
    let cuts = edges.flatMap { [$0.lowerBound, $0.upperBound] }
    var result = edges
    for span in spans {
      try Task.checkCancellation()
      let positions = ([span.lowerBound, span.upperBound] + cuts.filter(span.contains)).sorted()
      for (a, b) in zip(positions, positions.dropFirst()) where a < b {
        let mid = (a + b) / 2
        if edges.contains(where: { $0.contains(mid) }) { continue }
        if try leftOfShore(leg.point(at: mid), paths: paths) { result.append(a...b) }
      }
    }
    return union(result)
  }
}

// Original OSM coastlines run with land to the left. Classify each
// connected interval once against the nearest directed shore segment.
// At a shared vertex the outgoing and incoming normals combine.
func leftOfShore(_ p: Point, paths: [[Point]]) throws -> Bool {
  let metric = scale(at: p.lat)
  var nearest = Double.infinity
  var side = 0.0
  for path in paths {
    try Task.checkCancellation()
    for (index, pair) in zip(path, path.dropFirst()).enumerated() {
      if index.isMultiple(of: 256) { try Task.checkCancellation() }
      let (a, b) = pair
      let dx = (b.lon - a.lon) * metric.x
      let dy = (b.lat - a.lat) * metric.y
      let length = hypot(dx, dy)
      guard length > 0 else { continue }
      let x = (p.lon - a.lon) * metric.x
      let y = (p.lat - a.lat) * metric.y
      let t = min(1, max(0, (x * dx + y * dy) / (length * length)))
      let d = hypot(x - t * dx, y - t * dy)
      let normal = (dx * y - dy * x) / length
      if d < nearest - tolerance {
        nearest = d
        side = normal
      } else if abs(d - nearest) < tolerance {
        side += normal
      }
    }
  }
  return side > 0
}
