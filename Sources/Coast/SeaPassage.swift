import Foundation

public struct SeaPair: Sendable {
  public let out, back: SeaSample?
  public let outwardPasses, homePasses: [SeaSample]
  public let displacement: Double
  public var shared: Bool { out != nil && out?.point == back?.point }
}

private struct SeaRoute: Sendable {
  let outward, home, limit: SeaTrack
  let timing: TripTiming
  let visit: Point?
  let arrival, leave: Date?

  init(_ row: DeparturePreview) {
    self.init(
      out: row.version.out, back: row.version.back, timing: row.timing, schedule: row.schedule)
  }

  init(out: [Point], back: [Point], timing: TripTiming, schedule: Schedule) {
    self.timing = timing
    outward = SeaTrack(out, start: timing.departure, knots: timing.knots)
    let connected = schedule.repair == nil
    let planned = timing.knots == nil ? timing.departure : schedule.leave
    home = SeaTrack(back, start: connected ? planned : nil, knots: timing.knots)
    limit = SeaTrack(back, start: schedule.limit, knots: timing.knots)
    visit = out.last
    arrival = schedule.arrival
    leave = schedule.leave
  }

  func stop() throws -> [SeaMark] {
    guard let arrival, let visit else { return [] }
    func mark(_ time: Date) -> SeaMark {
      SeaMark(point: visit, nm: 0, time: time, courses: [], singleTime: false)
    }
    var result = [mark(arrival)]
    guard let leave, leave > arrival else { return result }
    var time = arrival
    while time < leave {
      try Task.checkCancellation()
      guard result.count < 100_000 else { throw PlotError.invalid }
      let next = min(
        leave, Date(timeIntervalSince1970: floor(time.timeIntervalSince1970 / 3600) * 3600 + 3600))
      result.append(mark(time + next.timeIntervalSince(time) / 2))
      result.append(mark(next))
      time = next
    }
    return result
  }
}

struct WaterMatch {
  var wet = [Point: Bool]()
  var near = [MeteoProduct: Bool]()
}

struct SeaForecast: Sendable {
  let water: ForecastWater
  let evaluated: Date
  let cells: [Point: [ForecastSeries]]
  let grids: Set<Point>
  init(series: [ForecastSeries], areas: [SavedArea], now: Date) {
    evaluated = now
    let active = series.filter { $0.usable(at: now) }
    cells = Dictionary(
      grouping: active.sorted(by: ForecastSeries.newest), by: \.cell)
    grids = Set(active.map(\.grid))
    water = ForecastWater(active.isEmpty ? [] : areas, now: now)
  }

  func sample(_ mark: SeaMark, cache: inout [Point: WaterMatch]) -> SeaSample {
    var readings = [ForecastField: SeaReading]()
    if let time = mark.time, let sources = cells[MeteoBatch.cell(mark.point)] {
      var match = cache[mark.point] ?? WaterMatch()
      for series in sources where readings[series.field] == nil {
        if Task.isCancelled { break }
        let grid = series.grid
        if match.wet[grid] == nil { match.wet[grid] = water.matches(series, at: mark.point) }
        guard match.wet[grid] == true else { continue }
        let product = series.field.product
        if match.near[product] == nil && !series.coarse {
          match.near[product] = water.coarse(series, at: mark.point)
        }
        readings[series.field] = series.reading(at: time, nearshore: match.near[product] ?? false)
      }
      cache[mark.point] = match
      // Calm or opposing vectors cannot establish a usable direction.
      for (magnitude, direction) in [
        (ForecastField.wind, ForecastField.windDirection), (.wave, .waveDirection),
        (.swell, .swellDirection), (.current, .currentDirection),
      ] {
        guard let angle = readings[direction] else { continue }
        guard let speed = readings[magnitude] else {
          readings[direction] = nil
          continue
        }
        if speed.source.revision != angle.source.revision || speed.source.grid != angle.source.grid
          || speed.source.issue != angle.source.issue || speed.value == 0
          || (angle.estimated
            && (speed.source.reading(at: angle.from)?.value == 0
              || speed.source.reading(at: angle.through)?.value == 0))
        {
          readings[direction] = nil
        }
      }
    }
    return SeaSample(mark: mark, readings: readings, evaluated: evaluated)
  }

  fileprivate func pair(
    _ route: SeaRoute, _ point: Point, _ home: Bool, _ limit: Bool, _ outPass: Int, _ homePass: Int
  ) -> SeaPair {
    let back = limit ? route.limit : route.home
    let active = home ? back : route.outward
    let other = home ? route.outward : back
    var cache = [Point: WaterMatch]()
    let first = active.nearest(point).map { sample($0, cache: &cache) }
    let second = other.nearest(first.first?.point ?? point).map { sample($0, cache: &cache) }
    let outward = home ? second : first
    let inward = home ? first : second
    let displacement = first.first.flatMap { Geodesic(point, $0.point)?.nm } ?? 0
    return SeaPair(
      out: outward.indices.contains(outPass) ? outward[outPass] : outward.first,
      back: inward.indices.contains(homePass) ? inward[homePass] : inward.first,
      outwardPasses: outward, homePasses: inward, displacement: displacement)
  }
}

public struct SeaPassage: Sendable {
  public let out, back, limit, stop: SeaLeg
  private let route: SeaRoute
  private let data: SeaForecast

  public init(
    _ row: DeparturePreview, series: [ForecastSeries], areas: [SavedArea], now: Date,
    boundaries: Set<Point> = []
  )
    throws
  {
    try self.init(
      SeaRoute(row), boat: row.version.boat, series: series, areas: areas, now: now,
      boundaries: boundaries)
  }

  package init(
    out: [Point], back: [Point], timing: TripTiming, schedule: Schedule, boat: TripBoat,
    areas: [SavedArea], now: Date
  ) throws {
    try self.init(
      SeaRoute(out: out, back: back, timing: timing, schedule: schedule), boat: boat,
      series: areas.flatMap(\.forecasts), areas: areas, now: now, boundaries: [])
  }

  private init(
    _ path: SeaRoute, boat: TripBoat, series: [ForecastSeries], areas: [SavedArea], now: Date,
    boundaries: Set<Point>
  ) throws {
    let forecast = SeaForecast(series: series, areas: areas, now: now)
    route = path
    data = forecast
    var cache = [Point: WaterMatch]()
    func leg(_ marks: [SeaMark]) throws -> SeaLeg {
      let samples = try marks.map { mark in
        try Task.checkCancellation()
        return forecast.sample(mark, cache: &cache)
      }
      return SeaLeg(samples, timing: path.timing, boat: boat)
    }
    let grids = forecast.grids.union(boundaries)
    out = try leg(path.outward.marks(grids: grids))
    back = try leg(path.home.marks(grids: grids))
    limit = try leg(path.limit.marks(grids: grids))
    stop = try leg(path.stop())
  }

  func sample(_ mark: SeaMark) -> SeaSample {
    var cache = [Point: WaterMatch]()
    return data.sample(mark, cache: &cache)
  }

  public func pair(
    at point: Point, home: Bool = false, limit: Bool = false, outPass: Int = 0, homePass: Int = 0
  ) -> SeaPair {
    data.pair(route, point, home, limit, outPass, homePass)
  }

  public static func pair(
    _ row: DeparturePreview, series: [ForecastSeries], areas: [SavedArea], now: Date,
    at point: Point, home: Bool = false, limit: Bool = false, outPass: Int = 0, homePass: Int = 0
  ) -> SeaPair {
    SeaForecast(series: series, areas: areas, now: now).pair(
      SeaRoute(row), point, home, limit, outPass, homePass)
  }
}

extension SeaForecast {
  init(archive: CrossingArchive, now: Date) {
    let areas = archive.water.map { SavedArea(id: $0.key, name: "Saved", chart: $0.value) }
    self.init(series: archive.series, areas: areas, now: now)
  }
}

extension SeaPassage {
  public func summary(_ pair: SeaPair, timing: TripTiming, limit atLimit: Bool)
    -> (home: String, gaps: [String])
  {
    let title = atLimit ? "At limit" : "Home"
    var gaps = [String]()
    for (name, leg, mark) in [
      ("Outward", out, pair.out), (title, atLimit ? limit : back, pair.back),
    ] {
      guard let mark else {
        gaps.append(name + " · Path missing")
        continue
      }
      if mark.time == nil {
        gaps.append(name + " · Time missing")
        continue
      }
      let here = mark.missing
      if !here.isEmpty {
        gaps.append(name + " here · " + here.map(\.label).joined(separator: ", "))
      }
      // A known value here cannot fill an interval elsewhere on this leg.
      let others = leg.missingFields.filter { !here.contains($0) }
      if !others.isEmpty {
        gaps.append(name + " elsewhere · " + others.map(\.label).joined(separator: ", "))
      }
    }
    guard let home = pair.back, home.time != nil else { return (title + " · Seas unknown", gaps) }
    let distance = pair.shared ? "" : String(format: " · %.2f NM along", home.nm)
    let time = (home.singleTime ? "Single time " : "") + timing.crossingTime(home.time)
    let seas = home.local(.wave) == nil ? "Seas unknown" : home.seaState
    return (title + " " + time + distance + " · " + seas, gaps)
  }
}
