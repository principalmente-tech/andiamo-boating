import Foundation

public struct LegProjection: Sendable {
  public let point: Point
  /// Distance along the finite leg, in metres.
  public let along: Double
  /// Positive to starboard, in metres.
  public let lateral: Double
  /// Signed longitudinal excess in metres. Negative before departure.
  public let beyond: Double
}

private let radians = Double.pi / 180

private func wrap(_ angle: Double) -> Double {
  let remainder = angle.truncatingRemainder(dividingBy: 360)
  return remainder < 0 ? remainder + 360 : remainder
}

// Vincenty's reduced latitude series on WGS84. Near-antipodal pairs
// outside the planning region can fail to converge. Never substitute
// a spherical solution or invent a heading in that case.
public struct Geodesic: Sendable {
  public let start, end: Point
  public let meters, bearing: Double
  public var nm: Double { meters / 1852 }
  private static let a = 6_378_137.0
  private static let f = 1 / 298.257223563
  private static let b = a * (1 - f)

  private struct Series {
    let scale, coefficient: Double

    init(_ cosSquared: Double) {
      let u = cosSquared * (a * a - b * b) / (b * b)
      scale = b * (1 + u / 16384 * (4096 + u * (-768 + u * (320 - 175 * u))))
      coefficient = u / 1024 * (256 + u * (-128 + u * (74 - 47 * u)))
    }

    func correction(_ sigma: Double, midpoint c: Double) -> Double {
      let k = coefficient
      let higher = k / 6 * c * (4 * sin(sigma) * sin(sigma) - 3) * (4 * c * c - 3)
      return k * sin(sigma) * (c + k / 4 * (cos(sigma) * (2 * c * c - 1) - higher))
    }
  }

  private static func longitudeCorrection(_ alphaSin: Double, _ sigma: Double, _ c: Double)
    -> Double
  {
    let q = 1 - alphaSin * alphaSin
    let k = f / 16 * q * (4 + f * (4 - 3 * q))
    let term = c + k * cos(sigma) * (2 * c * c - 1)
    return (1 - k) * f * alphaSin * (sigma + k * sin(sigma) * term)
  }

  public init?(_ start: Point, _ end: Point) {
    guard start.valid, end.valid else { return nil }
    let delta = (end.lon - start.lon).remainder(dividingBy: 360) * radians
    guard start.lat != end.lat || (delta != 0 && abs(start.lat) != 90) else { return nil }
    let u = atan((1 - Self.f) * tan(start.lat * radians))
    let v = atan((1 - Self.f) * tan(end.lat * radians))
    var lambda = delta
    for _ in 0..<64 {
      let east = cos(v) * sin(lambda)
      let north = cos(u) * sin(v) - sin(u) * cos(v) * cos(lambda)
      let s = hypot(east, north)
      guard s > 0 else { return nil }
      let c = sin(u) * sin(v) + cos(u) * cos(v) * cos(lambda)
      let arc = atan2(s, c)
      let alphaSin = cos(u) * east / s
      let q = max(0, 1 - alphaSin * alphaSin)
      let mid = q > 0 ? c - 2 * sin(u) * sin(v) / q : 0
      let next = delta + Self.longitudeCorrection(alphaSin, arc, mid)
      if abs(next - lambda) <= 1e-14 {
        let series = Series(q)
        meters = series.scale * (arc - series.correction(arc, midpoint: mid))
        bearing = wrap(atan2(east, north) / radians)
        self.start = start
        self.end = end
        return
      }
      lambda = next
    }
    return nil
  }

  func position(_ distance: Double) -> (point: Point, heading: Double) {
    let f = Self.f
    let u = atan((1 - f) * tan(start.lat * radians))
    let azimuth = bearing * radians
    let alphaSin = cos(u) * sin(azimuth)
    let sigma1 = atan2(tan(u), cos(azimuth))
    let series = Series(1 - alphaSin * alphaSin)
    let base = distance / series.scale
    var arc = base
    for _ in 0..<10 {
      let next = base + series.correction(arc, midpoint: cos(2 * sigma1 + arc))
      if abs(arc - next) < 1e-14 { break }
      arc = next
    }
    let s = sin(arc)
    let c = cos(arc)
    let north = cos(u) * cos(azimuth) * c - sin(u) * s
    let phi = atan2(sin(u) * c + cos(u) * s * cos(azimuth), (1 - f) * hypot(alphaSin, north))
    let lambda = atan2(s * sin(azimuth), cos(u) * c - sin(u) * s * cos(azimuth))
    let delta = lambda - Self.longitudeCorrection(alphaSin, arc, cos(2 * sigma1 + arc))
    let lon = (start.lon + delta / radians).remainder(dividingBy: 360)
    return (Point(lon, phi / radians), wrap(atan2(alphaSin, north) / radians))
  }

  public func point(at distance: Double) -> Point {
    if distance == 0 { return start }
    if distance == meters { return end }
    return position(distance).point
  }

  public var vertices: [Point] {
    let steps = max(1, Int(ceil(meters / 1000)))
    return (0..<steps).map { point(at: meters * Double($0) / Double(steps)) } + [end]
  }

  public func project(_ p: Point) -> LegProjection {
    // The first variation of distance vanishes at a perpendicular.
    // Beyond an end, resolve the offset against the endpoint tangent.
    func offset(_ s: Double) -> (forward: Double, lateral: Double) {
      guard let link = Geodesic(point(at: s), p) else { return (0, 0) }
      let delta = (link.bearing - position(s).heading) * radians
      return (cos(delta) * link.meters, sin(delta) * link.meters)
    }
    let a = offset(0)
    if a.forward <= 0 {
      return LegProjection(point: start, along: 0, lateral: a.lateral, beyond: a.forward)
    }
    let b = offset(meters)
    if b.forward >= 0 {
      return LegProjection(point: end, along: meters, lateral: b.lateral, beyond: b.forward)
    }
    var lo = 0.0
    var hi = meters
    while hi - lo > 0.00001 {
      let mid = (lo + hi) / 2
      if offset(mid).forward > 0 { lo = mid } else { hi = mid }
    }
    let s = (lo + hi) / 2
    return LegProjection(point: point(at: s), along: s, lateral: offset(s).lateral, beyond: 0)
  }
}

public struct Ruler: Sendable {
  public private(set) var points = [Point]()
  public private(set) var legs = [Geodesic]()
  public var selected: Int?
  public var nm: Double { legs.reduce(0) { $0 + $1.meters } / 1852 }
  public init() {}

  public func project(_ point: Point) -> LegProjection? {
    guard let selected, legs.indices.contains(selected) else { return nil }
    return legs[selected].project(point)
  }

  @discardableResult
  public mutating func add(_ point: Point) -> Bool {
    guard point.valid else { return false }
    if let previous = points.last {
      guard let leg = Geodesic(previous, point) else { return false }
      selected = legs.count
      legs.append(leg)
    }
    points.append(point)
    return true
  }

  public mutating func removeLast() {
    _ = points.popLast()
    _ = legs.popLast()
    if let selected, !legs.indices.contains(selected) { self.selected = legs.indices.last }
  }

  public mutating func clear() { self = Ruler() }
}
