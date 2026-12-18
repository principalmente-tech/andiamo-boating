import Foundation

public struct TideWave: Codable, Hashable, Sendable {
  let amplitude, lag: Double
}

enum TideBasis: Hashable, Sendable {
  case greenwichUTCHarmonicZero, unknownClock, unknownReference, surgeAndTide, modelSeaLevel
}

public struct TideStation: Identifiable, Hashable, Sendable {
  public let id, name: String
  public let point: Point
  public let zone: String?
  let waves: [String: TideWave]
  let basis: TideBasis

  private static let reach = 2.0
  public func distance(from p: Point) -> Double {
    let half = Double.pi / 360
    let h =
      pow(sin((point.lat - p.lat) * half), 2)
      + cos(point.lat * 2 * half) * cos(p.lat * 2 * half) * pow(sin((point.lon - p.lon) * half), 2)
    return 2 * 3440.065 * asin(sqrt(min(1, h)))
  }

  func relevant(to bounds: Bounds) -> Bool {
    // Conservative prefilter over the supported latitude envelope. Keep the
    // archive association independent of the requested time and chart mask.
    let padding = Self.reach / 59
    let longitude = padding / cos((bounds.north + padding) * .pi / 180)
    return Bounds(
      west: bounds.west - longitude, south: bounds.south - padding,
      east: bounds.east + longitude, north: bounds.north + padding
    ).contains(point)
  }

  func connected(to p: Point, features: [Feature]) -> Bool {
    guard p.valid, point.valid else { return false }
    if p == point { return true }
    guard distance(from: p) <= Self.reach else { return false }
    let corridor = Bounds(p, point)
    var water = false
    for feature in features {
      if Task.isCancelled { return false }
      guard ["water", "coastline", "land", "breakwater", "groyne", "pier"].contains(feature.kind),
        feature.footprint?.intersects(corridor) == true
      else { continue }
      switch feature.kind {
      case "water":
        guard !water, feature.paths.allSatisfy({ $0.count >= 4 && $0.first == $0.last }),
          feature.distance(to: p) == 0, feature.distance(to: point) == 0,
          !feature.blocks(p, point)
        else { continue }
        water = true
      case "land":
        if feature.distance(to: p) == 0 || feature.distance(to: point) == 0 { return false }
        fallthrough
      default:
        if feature.blocks(p, point) { return false }
      }
    }
    return water
  }
}

extension Feature {
  fileprivate func blocks(_ a: Point, _ b: Point) -> Bool {
    func side(_ x: Point, _ y: Point, _ z: Point) -> Double {
      (y.lon - x.lon) * (z.lat - x.lat) - (y.lat - x.lat) * (z.lon - x.lon)
    }
    let box = Bounds(a, b)
    for path in paths {
      for (c, d) in zip(path, path.dropFirst()) where box.intersects(Bounds(c, d)) {
        if side(a, b, c) * side(a, b, d) <= 0 && side(c, d, a) * side(c, d, b) <= 0 { return true }
      }
    }
    return false
  }
}
