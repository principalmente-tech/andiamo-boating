import Foundation

typealias Span = ClosedRange<Double>

func union(_ spans: [Span]) -> [Span] {
  var result = [Span]()
  for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
    if let last = result.last, span.lowerBound <= last.upperBound + 1e-6 {
      result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
    } else {
      result.append(span)
    }
  }
  return result
}

// Include isolated contacts. On each open interval between consecutive
// roots the predicate is constant, even when both endpoints are outside.
func partition(_ cuts: [Double], inside: (Double) -> Bool) -> [Span] {
  let sorted = Set(cuts).sorted()
  var result = sorted.filter(inside).map { $0...$0 }
  for (a, b) in zip(sorted, sorted.dropFirst()) where inside((a + b) / 2) {
    result.append(a...b)
  }
  return union(result)
}

func crossing(_ span: Span, _ signed: (Double) -> Double) -> Double {
  var a = span.lowerBound
  var b = span.upperBound
  let negative = signed(a) < 0
  while b - a > 1e-7 {
    let m = (a + b) / 2
    if (signed(m) < 0) == negative { a = m } else { b = m }
  }
  return (a + b) / 2
}

// East and north metres per degree from the WGS84 radii of curvature.
func scale(at latitude: Double) -> (x: Double, y: Double) {
  let phi = latitude * .pi / 180
  let e2 = 0.0066943799901413165
  let den = 1 - e2 * sin(phi) * sin(phi)
  let n = 6_378_137 * .pi / 180 / sqrt(den)
  return (n * cos(phi), n * (1 - e2) / den)
}

extension Geodesic {
  // In this basin a geodesic is a meridian or strictly concave latitude
  // as a function of longitude. Its tangent crosses any fixed slope at
  // most once. Split there before bracketing roots against an original
  // edge. This includes grazing contacts, without distance sampling.
  func roots(origin: Point, x: Double, y: Double, target: Double = 0) -> [Double] {
    func value(_ s: Double) -> Double {
      let p = point(at: s)
      return (p.lon - origin.lon) * x + (p.lat - origin.lat) * y - target
    }
    func derivative(_ s: Double) -> Double {
      let (point, heading) = position(s)
      let metric = scale(at: point.lat)
      let angle = heading * .pi / 180
      return x * sin(angle) / metric.x + y * cos(angle) / metric.y
    }
    var cuts = [0.0, meters]
    if derivative(0) * derivative(meters) < 0 {
      cuts.insert(crossing(0...meters, derivative), at: 1)
    }
    let epsilon = hypot(x, y) * 1e-11
    var result = cuts.filter { abs(value($0)) <= epsilon }
    for (a, b) in zip(cuts, cuts.dropFirst())
    where value(a) * value(b) < 0 && min(abs(value(a)), abs(value(b))) > epsilon {
      result.append(crossing(a...b, value))
    }
    return result
  }
}

struct LegFootprint {
  let regions, holes: [Bounds]

  func contains(_ p: Point) -> Bool {
    regions.contains { $0.contains(p) } && !holes.contains { $0.contains(p) }
  }
}

struct LegCuts {
  let leg: Geodesic
  let cuts: [Double]
  private let points: [Double: Point]

  init(_ leg: Geodesic, boxes: [Bounds]) {
    self.leg = leg
    var points = [0.0: leg.start, leg.meters: leg.end]
    // Retain the exact chart coordinate at a solved boundary so adjacent
    // districts share the same endpoint, including inclusive damage masks.
    for lon in Set(boxes.flatMap { [$0.west, $0.east] }).sorted() {
      guard min(leg.start.lon, leg.end.lon) <= lon, lon <= max(leg.start.lon, leg.end.lon) else {
        continue
      }
      for s in leg.roots(origin: Point(lon, 0), x: 1, y: 0) {
        points[s] = Point(lon, leg.point(at: s).lat)
      }
    }
    for lat in Set(boxes.flatMap { [$0.south, $0.north] }).sorted() {
      for s in leg.roots(origin: Point(0, lat), x: 0, y: 1) {
        points[s] = Point(points[s]?.lon ?? leg.point(at: s).lon, lat)
      }
    }
    self.points = points
    cuts = points.keys.sorted()
  }

  func point(_ s: Double) -> Point { points[s] ?? leg.point(at: s) }

  func spans(_ contains: (Point) -> Bool) -> [Span] {
    // A puncture (for example, tangency with a damaged cell) must
    // split the saved portions even when its length is exactly zero.
    var result = [Span]()
    var start: Double?
    for (index, cut) in cuts.enumerated() {
      let atCut = contains(point(cut))
      let after = index + 1 < cuts.count && contains(point((cut + cuts[index + 1]) / 2))
      if let lower = start, !atCut || !after {
        result.append(lower...cut)
        start = nil
      } else if atCut && !after {
        result.append(cut...cut)
      }
      if after && start == nil { start = cut }
    }
    return result
  }
}
