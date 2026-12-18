import Foundation

public struct Landmark: Codable, Equatable, Sendable {
  public let point: Point
  public let home: Bool
  public var outPass = 0
  public var homePass = 0

  public init(_ point: Point, home: Bool) {
    self.point = point
    self.home = home
  }
}

extension ChartProjection {
  public func landmark(out: [Point], back: [Point], near target: Point? = nil) -> Landmark? {
    let bounds = Bounds(point(x: 0, y: height), point(x: width, y: 0))
    let aim = target ?? center
    var best: Landmark?
    var distance = Double.infinity
    for (home, path) in [(false, out), (true, back)] {
      for (a, b) in zip(path, path.dropFirst()) {
        guard !Task.isCancelled, let leg = Geodesic(a, b) else { continue }
        let vertices = leg.vertices
        let step = leg.meters / Double(vertices.count - 1)
        let nearest = leg.project(aim).along
        for (index, p) in vertices.dropLast().enumerated() {
          guard let visible = bounds.interval(p, vertices[index + 1]) else { continue }
          let t = min(visible.upperBound, max(visible.lowerBound, nearest / step - Double(index)))
          let candidate = leg.point(at: (Double(index) + t) * step)
          let d = Geodesic(aim, candidate)?.meters ?? 0
          if d < distance - 0.0001 {
            best = Landmark(candidate, home: home)
            distance = d
          }
        }
      }
    }
    return best
  }

  public func direction(to p: Point) -> String? {
    let vertical = y(p) < 0 ? "North" : y(p) > height ? "South" : ""
    let horizontal = x(p) < 0 ? "West" : x(p) > width ? "East" : ""
    if vertical.isEmpty { return horizontal.isEmpty ? nil : horizontal }
    return vertical + horizontal.lowercased()
  }

  public func following(_ p: Point) -> Point? {
    func excess(_ x: Double, _ limit: Double) -> Double {
      let inset = min(26, limit / 4)
      return x - min(limit - inset, max(inset, x))
    }
    let dx = excess(x(p), width)
    let dy = excess(y(p), height)
    return dx == 0 && dy == 0 ? nil : point(x: width / 2 + dx, y: height / 2 + dy)
  }
}

// Preserve the source intervals and water evidence together. This lets a saved
// crossing be inspected at arbitrary distances after the pack is replaced.
struct CrossingArchive: Sendable, Codable {
  let series: [ForecastSeries]
  let water: [UUID: Snapshot]

  init(_ version: PassageVersion, areas: [SavedArea], now: Date) {
    var cells = Set<Point>()
    for path in [version.out, version.back] {
      for (a, b) in zip(path, path.dropFirst()) {
        guard let line = Geodesic(a, b) else { continue }
        for vertex in line.vertices {
          let center = MeteoBatch.cell(vertex)
          for x in -1...1 {
            for y in -1...1 {
              cells.insert(
                MeteoBatch.cell(Point(center.lon + Double(x) / 10, center.lat + Double(y) / 10)))
            }
          }
        }
      }
    }
    series = areas.flatMap(\.forecasts).filter {
      $0.usable(at: now) && cells.contains($0.cell)
    }
    water = series.isEmpty ? [:] : ForecastWater.snapshot(areas, cells: cells)
  }
}

extension SeaLeg {
  public func index(at fraction: Double) -> Int? {
    guard fraction.isFinite, let total = samples.last?.nm else { return nil }
    let distance = max(0, min(fraction, 1)) * total
    let after = lowerBound(distance)
    guard after > 0 else { return 0 }
    if after == samples.count || samples[after].nm - distance > distance - samples[after - 1].nm {
      return after - 1
    }
    return after
  }

  public func step(from distance: Double, forward: Bool) -> Int? {
    // A projected point can differ from its source by a few micrometres.
    let next = forward ? lowerBound(distance + 1e-8) : lowerBound(distance - 1e-8) - 1
    return samples.indices.contains(next) ? next : nil
  }

  private func lowerBound(_ distance: Double) -> Int {
    var low = 0
    var high = samples.count
    while low < high {
      let mid = (low + high) / 2
      if samples[mid].nm < distance { low = mid + 1 } else { high = mid }
    }
    return low
  }
}

extension TripTiming {
  public func crossingTime(_ time: Date?) -> String {
    guard let time, let departure, let homeZone else { return "—" }
    let clock = TideClock(homeZone)
    guard clock.day(departure).start == clock.day(time).start,
      clock.instants(for: clock.wall(time)).count == 1
    else { return label(time) }
    return time.formatted(
      Date.VerbatimFormatStyle(
        format:
          "\(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased)):\(minute:.twoDigits)",
        locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: homeZone) ?? .gmt,
        calendar: Calendar(identifier: .gregorian)))
  }
}

extension SeaSample {
  public func spoken(_ timing: TripTiming) -> String {
    let dates = Set(readings.values.map(\.source.retrieved)).sorted()
    let ages = dates.map { "Downloaded " + timing.label($0) }
    let fields = details(timing).filter { $0.contains("relative") }
    let summary = compact.replacingOccurrences(of: " kn", with: " knots").replacingOccurrences(
      of: " m ", with: " metres ")
    return
      ([timing.label(time), summary, String(format: "%.2f nautical miles", nm)] + fields + ages)
      .joined(separator: ", ")
  }
}
