import Foundation

extension SeaSample {
  public func revision(from saved: SeaSample?, boat: TripBoat) -> String {
    guard let saved else { return "No saved sample" }
    guard point == saved.point, nm == saved.nm, time == saved.time,
      mark.courses.elementsEqual(saved.mark.courses, by: ==)
    else { return "Different sample" }
    let changes = changedReadings(from: saved, boat: boat)
    if changes.isEmpty { return readings.isEmpty ? "No supported readings" : "Unchanged" }
    return "Updated · " + changes.map(\.label).joined(separator: ", ")
  }
}

public struct StayChange: Sendable {
  public let start, end: Double
  public let index: Int
  public let label: String
}

public struct StaySamples: Sendable {
  public let path: [Point]
  public let leave, stay: SeaLeg
  public let limit: SeaLeg?
  public let now: Date
  public let timing: TripTiming
  public let changes: [StayChange]
  public var changedPoints: [Point] { changes.map { leave.samples[$0.index].point } }
  private let originals: [SeaSample]
  private let originalLimit: [SeaSample]
  private let boat: TripBoat
  private let track: SeaTrack
  private let moved: Bool

  public init(
    path: [Point], timing: TripTiming, now: Date, areas: [SavedArea], limit: Date?,
    saved: FollowRoute?, boat: TripBoat, selectedNM: Double? = nil
  ) throws {
    guard let speed = timing.knots, timing.homeZone != nil else { throw PlotError.invalid }
    self.now = now
    self.path = path
    self.timing = timing
    self.boat = boat
    let archive = saved?.savedArchive.map { SeaForecast(archive: $0, now: now) }
    let current = SeaForecast(series: areas.flatMap(\.forecasts), areas: areas, now: now)
    let track = SeaTrack(path, start: now, knots: speed)
    self.track = track
    let marks = try track.marks(
      grids: current.grids.union(archive?.grids ?? []),
      otherStarts: [now + 1800, limit].compactMap { $0 }, selectedNM: selectedNM)
    guard let last = marks.last, last.nm > 0 else { throw PlotError.invalid }
    var cache = [Point: WaterMatch]()
    var previous = [Point: WaterMatch]()
    func samples(
      _ forecast: SeaForecast, at start: Date, knots: Double, cache: inout [Point: WaterMatch]
    ) throws -> [SeaSample] {
      try marks.map { mark in
        try Task.checkCancellation()
        let crossing = SeaMark(
          point: mark.point, nm: mark.nm, time: start + mark.nm / knots * 3600,
          courses: mark.courses, singleTime: false)
        return forecast.sample(crossing, cache: &cache)
      }
    }
    func leg(_ start: Date) throws -> SeaLeg {
      SeaLeg(
        try samples(current, at: start, knots: speed, cache: &cache), timing: timing, boat: boat)
    }
    leave = try leg(now)
    stay = try leg(now + 1800)
    self.limit = try limit.map(leg)
    moved = saved?.savedVersion.map { $0.back != path } ?? false
    if !moved, let archive, let schedule = saved?.savedSchedule,
      let knots = saved?.savedVersion?.timing?.knots
    {
      originals =
        try schedule.leave.map { try samples(archive, at: $0, knots: knots, cache: &previous) }
        ?? []
      originalLimit =
        try schedule.limit.map { try samples(archive, at: $0, knots: knots, cache: &previous) }
        ?? []
    } else {
      originals = []
      originalLimit = []
    }
    changes = try Self.compare(
      leave, stay, limit: self.limit, originals: originals, originalLimit: originalLimit,
      boat: boat, total: last.nm)
  }

  public func index(near center: Point, selectedNM: Double?) -> Int {
    guard let total = leave.samples.last?.nm,
      let distance = selectedNM ?? track.nearest(center).first?.nm
    else { return 0 }
    return leave.index(at: distance / total) ?? 0
  }

  public func passes(at index: Int) -> [Int] {
    guard leave.samples.indices.contains(index), let total = leave.samples.last?.nm else {
      return []
    }
    return track.nearest(leave.samples[index].point).compactMap { leave.index(at: $0.nm / total) }
  }

  public func details(_ leg: SeaLeg, index: Int, atLimit: Bool = false) -> [String] {
    guard leg.samples.indices.contains(index) else { return [] }
    let sample = leg.samples[index]
    let old = atLimit ? originalLimit : originals
    let saved = old.indices.contains(index) ? old[index] : nil
    let status =
      moved ? "Different sample · Return path changed" : sample.revision(from: saved, boat: boat)
    var lines = ["Against Saved · " + status]
    let limits = WeatherLimits(boat)
    func detail(_ s: SeaSample) -> [String] {
      let personal = WeatherLimits.fields.compactMap { field in
        s.readings[field].map { field.label + " · " + limits.detail($0, stop: false) }
      }
      return personal + s.details(timing)
    }
    if let saved { lines += ["Saved"] + detail(saved) }
    return lines + ["Current"] + detail(sample)
  }

  private static func compare(
    _ leave: SeaLeg, _ stay: SeaLeg, limit: SeaLeg?, originals: [SeaSample],
    originalLimit: [SeaSample],
    boat: TripBoat, total: Double
  ) throws -> [StayChange] {
    var result = [StayChange]()
    let limits = WeatherLimits(boat)
    func collect(_ title: String, _ changed: (Int) -> [ForecastField]) throws {
      var start = 0
      var fields = [ForecastField]()
      for i in 0...leave.samples.count {
        try Task.checkCancellation()
        let next = i < leave.samples.count ? changed(i) : []
        if next != fields || (i < leave.samples.count && leave.samples[i].turn) {
          if !fields.isEmpty {
            let first = leave.samples[start - start % 2]
            let end = leave.samples[i - i % 2]
            let range = String(format: " · %.2f–%.2f NM · ", first.nm, end.nm)
            result.append(
              StayChange(
                start: first.nm / total, end: end.nm / total,
                index: start, label: title + range + fields.map(\.label).joined(separator: ", ")))
          }
          start = i
          fields = next
        }
      }
    }
    try collect("Waiting 30 min") { i in
      let left = leave.samples[i]
      let right = stay.samples[i]
      return ForecastField.allCases.filter { field in
        switch (left.readings[field], right.readings[field]) {
        case (nil, nil): return false
        case (let a?, let b?):
          if a.quantity != b.quantity || a.coarse != b.coarse
            || limits.state(a, stop: false) != limits.state(b, stop: false)
          {
            return true
          }
          return field.directional
            && left.mark.courses.contains { course in
              SeaBearing.seas(SeaBearing.relative(a.value, to: course.bearing))
                != SeaBearing.seas(SeaBearing.relative(b.value, to: course.bearing))
            }
        default: return true
        }
      }
    }
    for (name, leg, old) in [
      ("Leave now", leave, originals), ("Stay 30 min", stay, originals),
      ("At limit", limit, originalLimit),
    ] {
      guard let leg, !old.isEmpty else { continue }
      try collect(name + " vs Saved") { leg.samples[$0].changedReadings(from: old[$0], boat: boat) }
    }
    return result
  }
}
