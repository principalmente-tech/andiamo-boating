import Foundation

enum SeaBearing {
  static func relative(_ bearing: Double, to course: Double) -> Double {
    (bearing - course).remainder(dividingBy: 360)
  }

  static func interpolate(_ from: Double, _ to: Double, _ fraction: Double) -> Double? {
    let change = relative(to, to: from)
    guard abs(change) < 180 else { return nil }
    return (from + fraction * change + 360).truncatingRemainder(dividingBy: 360)
  }

  // Eight compass sectors, ties toward the stern. Positive angles are starboard.
  static func seas(_ angle: Double) -> String {
    let side = angle > 0 ? "starboard " : "port "
    switch abs(angle) {
    case ..<22.5: return "head"
    case ..<67.5: return side + "bow"
    case ..<112.5: return side + "beam"
    case ..<157.5: return side + "quartering"
    default: return "following"
    }
  }

  static func alignment(_ angle: Double, current: Bool) -> String {
    switch abs(angle) {
    case ..<45: return current ? "with" : "from ahead"
    case ..<135: return "across"
    default: return current ? "against" : "from astern"
    }
  }
}

struct SeaMark: Sendable {
  let point: Point
  let nm: Double
  let time: Date?
  let courses: [(segment: Int, bearing: Double)]
  let singleTime: Bool
}

struct SeaTrack: Sendable {
  let legs: [Geodesic]
  let start: Date?
  let knots: Double?

  init(_ points: [Point], start: Date?, knots: Double?) {
    let lines = zip(points, points.dropFirst()).compactMap { Geodesic($0, $1) }
    self.legs = lines.count + 1 == points.count ? lines : []
    self.start = start
    self.knots = knots.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
  }

  private func instant(_ meters: Double) -> Date? {
    guard let start, let knots else { return start }
    let time = start + meters / 1852 / knots * 3600
    return time <= .distantFuture ? time : nil
  }

  private func mark(_ index: Int, _ offset: Double, _ distance: Double, exact: Point? = nil)
    -> SeaMark
  {
    let leg = legs[index]
    var bearings = [(index + 1, leg.position(distance).heading)]
    if distance == leg.meters && index + 1 < legs.count {
      bearings.append((index + 2, legs[index + 1].bearing))
    }
    return SeaMark(
      point: exact ?? leg.point(at: distance), nm: (offset + distance) / 1852,
      time: instant(offset + distance), courses: bearings, singleTime: start != nil && knots == nil)
  }

  func nearest(_ point: Point) -> [SeaMark] {
    // The finite WGS84 projector bisects to 10 micrometres. Coalesce only
    // numerical residuals inside this tolerance, never a pixel or a grid cell.
    let tolerance = 0.00001
    var offset = 0.0
    var best = Double.infinity
    var result = [SeaMark]()
    for (i, line) in legs.enumerated() {
      defer { offset += line.meters }
      let projection = line.project(point)
      let gap = Geodesic(projection.point, point)?.meters ?? 0
      if gap + tolerance < best { result.removeAll() }
      guard gap <= best + tolerance else { continue }
      best = min(best, gap)
      let along = projection.along
      let distance = along < tolerance ? 0 : line.meters - along < tolerance ? line.meters : along
      if let previous = result.last, abs(previous.nm * 1852 - offset - distance) < tolerance {
        continue
      }
      result.append(mark(i, offset, distance, exact: gap <= tolerance ? point : nil))
    }
    return result
  }

  func marks(grids: Set<Point> = [], otherStarts: [Date] = [], selectedNM: Double? = nil) throws
    -> [SeaMark]
  {
    var result = [SeaMark]()
    var offset = 0.0
    for (i, line) in legs.enumerated() {
      try Task.checkCancellation()
      let stride = min(1852, (knots ?? 4) * 1852 / 4)
      let count = ceil(line.meters / stride)
      guard count.isFinite, count <= 100_000, result.count < 200_000 else {
        throw PlotError.invalid
      }
      var stops = (0..<max(1, Int(count))).map { line.meters * Double($0) / max(count, 1) }
      stops.append(line.meters)
      stops += line.cellBoundaries(grids)
      if let selectedNM { stops.append(selectedNM * 1852 - offset) }
      // Split every option at the union of support boundaries. Keep exactly
      // one interior witness per interval for peaks, gaps and hourly totals.
      for departure in [start].compactMap({ $0 }) + otherStarts {
        guard let knots else { continue }
        let time = departure + offset / 1852 / knots * 3600
        let end = departure + (offset + line.meters) / 1852 / knots * 3600
        guard time >= .distantPast, end <= .distantFuture else { throw PlotError.invalid }
        var boundary = Date(
          timeIntervalSince1970: floor(time.timeIntervalSince1970 / 3600) * 3600 + 3600)
        while boundary < end {
          stops.append(boundary.timeIntervalSince(time) * knots * 1852 / 3600)
          boundary += 3600
        }
      }
      if i == 0 { result.append(mark(i, offset, 0)) }
      var left = 0.0
      // A strictly interior witness owns each half-open interval of support.
      // It is also a selectable destination for gaps narrower than the stride.
      for right in stops.sorted() where right > left && right <= line.meters {
        if right != line.meters && min(right - left, line.meters - right) < 0.001 { continue }
        result.append(mark(i, offset, (left + right) / 2))
        result.append(mark(i, offset, right))
        left = right
      }
      offset += line.meters
    }
    return result
  }
}

extension Geodesic {
  // Latitude may reverse at the vertex, even when both endpoints have the
  // same latitude. Split there before solving for the public 0.1° grid.
  fileprivate func cellBoundaries(_ grids: Set<Point>) -> [Double] {
    func root(_ a: Double, _ b: Double, _ above: (Double) -> Bool) -> Double {
      var lo = a
      var hi = b
      while hi - lo > 1e-7 {
        let mid = (lo + hi) / 2
        if above(mid) { hi = mid } else { lo = mid }
      }
      return hi
    }
    var result = [Double]()
    for axis in [\Point.lon, \Point.lat] {
      var cuts = [0.0, meters]
      if axis == \Point.lat {
        func north(_ d: Double) -> Bool { cos(position(d).heading * .pi / 180) > 0 }
        let up = north(0)
        if north(meters) != up {
          cuts.insert(root(0, meters) { north($0) != up }, at: 1)
        }
      }
      for (lo, hi) in zip(cuts, cuts.dropFirst()) {
        func coordinate(_ value: Double) -> Double { point(at: value)[keyPath: axis] * 10 }
        let a = coordinate(lo)
        let b = coordinate(hi)
        let first = Int(floor(min(a, b))) + 1
        let last = Int(ceil(max(a, b)))
        let edges = Set(
          grids.flatMap { grid in
            [grid[keyPath: axis] * 10 - 0.5, grid[keyPath: axis] * 10 + 0.5]
          })
        for edge in edges where edge > min(a, b) && edge < max(a, b) {
          let d = root(lo, hi) { (coordinate($0) >= edge) == (a < b) }
          let p = point(at: d)
          if grids.contains(where: {
            abs($0.lat - p.lat) <= 0.050000001 && abs($0.lon - p.lon) <= 0.050000001
          }) {
            result.append(d)
          }
        }
        guard first < last else { continue }
        for boundary in first..<last {
          result.append(root(lo, hi) { (coordinate($0) >= Double(boundary)) == (a < b) })
        }
      }
    }
    return result
  }
}
