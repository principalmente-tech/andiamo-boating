import Foundation

public struct TideMatch: Identifiable, Hashable, Sendable {
  public let area: UUID
  public let station: TideStation
  public let miles: Double
  public let outside: Bool
  public var id: String { area.uuidString + "/" + station.id }
  public var title: String {
    station.name + String(format: " · %.2f NM", miles) + (outside ? " · Outside area" : "")
  }
}

public struct TideOptions: Sendable {
  public let local, saved: [TideMatch]
  public let reason: String

  public init(point: Point, sources: [(SavedArea, [TideStation])], direct: UUID? = nil) {
    var nearby = [TideMatch]()
    var separate = [TideMatch]()
    var covered = false
    var any = false
    for (area, stations) in sources {
      guard let bounds = area.chart.area, direct.map({ $0 == area.id }) ?? bounds.contains(point)
      else { continue }
      covered = true
      for station in stations {
        guard direct == nil || station.point == point, !Task.isCancelled,
          Harmonics.height(station, at: Harmonics.range.lowerBound) != nil
        else { continue }
        any = true
        let match = TideMatch(
          area: area.id, station: station, miles: station.distance(from: point),
          outside: !bounds.contains(station.point))
        if !match.outside { separate.append(match) }
        guard
          direct != nil
            || !area.chart.holes.contains(where: { $0.interval(point, station.point) != nil }),
          station.connected(to: point, features: area.chart.features)
        else { continue }
        nearby.append(match)
      }
    }
    func nearer(_ a: TideMatch, _ b: TideMatch) -> Bool {
      (a.miles, a.station.id, a.id) < (b.miles, b.station.id, b.id)
    }
    local = nearby.sorted(by: nearer)
    saved = separate.sorted(by: nearer)
    reason =
      !covered
      ? "Point outside saved areas."
      : !any
        ? "No verified stations saved here."
        : "No verified water connection to a station within 2 NM."
  }

  public func match(_ chosen: TideMatch?) -> TideMatch? {
    guard let chosen else { return local.first }
    return local.first { $0 == chosen }
  }
}

public struct TideSample: Sendable {
  public let date: Date
  public let metres: Double?
}

public struct TideDay: Sendable {
  public let station: TideStation
  public let date: Date
  public let day: DateInterval
  public let clock: TideClock
  public let height: Double?
  public let samples: [TideSample]
  public let turns, next: [TideTurn]
  public static let reference = "Relative to harmonic zero · No chart datum"
  public static func reading(_ value: Double, spoken: Bool = false) -> String {
    let cm = (value * 100).rounded()
    let sign = cm == 0 ? "" : cm > 0 ? (spoken ? "plus " : "+") : (spoken ? "minus " : "−")
    return sign + String(format: "%.2f", abs(cm) / 100) + (spoken ? " metres" : " m")
  }

  public func sample(at fraction: Double) -> TideSample? {
    guard (0...1).contains(fraction), !samples.isEmpty else { return nil }
    return samples[Int((fraction * Double(samples.count - 1)).rounded())]
  }

  public init(station: TideStation, date: Date) {
    self.station = station
    self.date = date
    clock = TideClock(station.zone)
    let span = clock.day(date)
    day = span
    height = Harmonics.height(station, at: date)
    samples = stride(from: 0.0, through: span.duration, by: 900).map {
      let instant = span.start + $0
      return TideSample(date: instant, metres: Harmonics.height(station, at: instant))
    }
    let events = Harmonics.turns(station, in: (span.start - 30)..<(span.end + 172800)).map { turn in
      let minute = Date(
        timeIntervalSince1970: (turn.date.timeIntervalSince1970 / 60).rounded() * 60)
      return TideTurn(
        date: turn.reliable ? minute : turn.date, high: turn.high, metres: turn.metres,
        reliable: turn.reliable)
    }.filter { Harmonics.range.contains($0.date) && $0.date >= span.start }
    turns = events.filter { $0.date < span.end }
    next = [true, false].compactMap { high in
      events.first { $0.high == high && $0.date > date }
    }.sorted { $0.date < $1.date }
  }
}
