import Foundation

/// Live times depend on the same finite leg match as the helm. The crossing
/// check already accounts for progress in its effective departure instant.
public struct Underway: Sendable {
  public struct Change: Sendable {
    public let point: Point
    public let label: String
  }
  public let arrival, leave, home: Date?
  public let margin: TimeInterval?
  public let status: String?
  public var marginLabel: String { margin.map(Schedule.marginText) ?? "Margin unknown" }
  public private(set) var lines = [String]()
  public private(set) var changes = [Change]()

  init(
    route: FollowRoute, helm: HelmReadings?, check: FollowCheck?, now: Date, areas: [SavedArea],
    blocked: Bool
  ) {
    let outward = route.direction == .out
    let timing = TripTiming(
      homeZone: route.zone, departure: now, knots: route.knots, stay: route.stay,
      deadline: route.deadline, stopZone: route.destinationZone)
    let schedule = Schedule(
      out: route.path, home: route.back, timing: timing, designatedHome: route.returnEndpoint)
    let issues = check?.back?.issues ?? []
    let missing = issues.contains { $0.kind == .gap }
    if !outward {
      status = nil
    } else if let failure = route.returnFailure {
      status = failure
    } else if issues.contains(where: { $0.kind == .stop }) || (blocked && !missing) {
      status = "Return blocked"
    } else if let repair = schedule.repair {
      status = "Return unavailable · " + repair
    } else if missing || check?.back == nil {
      status = "Return unavailable · Missing detail"
    } else {
      status = nil
    }

    func shifted(_ date: Date?, _ seconds: Double?) -> Date? {
      guard let date, let seconds, (Date.distantPast...Date.distantFuture).contains(date + seconds)
      else { return nil }
      return date + seconds
    }
    let seconds = helm?.remainingNM.flatMap { distance in timing.knots.map { distance / $0 * 3600 }
    }
    let destination = check?.active.canReview == true ? shifted(timing.departure, seconds) : nil
    arrival = outward ? destination : nil
    leave = shifted(arrival, timing.stay)
    if outward {
      home =
        schedule.repair == nil && !missing && route.returnFailure == nil && check?.back != nil
        ? shifted(leave, schedule.homeSeconds) : nil
    } else {
      home = destination
    }
    margin = home.flatMap { timing.deadline?.timeIntervalSince($0) }

    func row(
      _ name: String, _ arrival: Date?, _ leave: Date?, _ home: Date?, _ margin: Double?,
      _ clock: TripTiming
    ) -> String {
      var parts = [name]
      func display(_ instant: Date, stop: Bool = false) -> String {
        clock.label(
          Date(timeIntervalSince1970: instant.timeIntervalSince1970.rounded()), atStop: stop)
      }
      if let arrival { parts.append("Arrive " + display(arrival, stop: true)) }
      if let leave { parts.append("Leave " + display(leave, stop: true)) }
      if let home { parts.append("Home " + display(home)) }
      if let margin { parts.append(Schedule.marginText(margin)) }
      return parts.joined(separator: " · ")
    }

    if let status { lines.append(status) }
    if let saved = route.savedSchedule, let original = route.savedVersion?.timing {
      lines.append(row("Saved", saved.arrival, saved.leave, saved.home, saved.margin, original))
    }
    if destination != nil {
      let title =
        status == "Return blocked" && home != nil ? "Projected · Conditional" : "Projected"
      lines.append(row(title, arrival, leave, home, margin, timing))
    }
    if let deadline = timing.deadline { lines.append("Deadline · " + timing.label(deadline)) }
    guard let check else { return }
    for (name, list) in [(route.direction.rawValue, check.active.issues), ("Return", issues)] {
      for issue in list {
        let time = destination == nil || (name == "Return" && leave == nil) ? nil : issue.entry
        let label = name + " · Leg \(issue.leg) · " + issue.kind.rawValue + " · " + issue.reason
        changes.append(Change(point: issue.start, label: label + " · " + timing.crossingTime(time)))
      }
    }
    guard destination != nil else { return }
    do {
      try compare(route, check: check, now: now, areas: areas)
    } catch {
      lines.append("Forecast comparison unavailable")
    }
  }

  private mutating func compare(
    _ route: FollowRoute, check: FollowCheck, now: Date, areas: [SavedArea]
  ) throws {
    let series = areas.flatMap(\.forecasts)
    guard !series.isEmpty || route.savedArchive?.series.isEmpty == false else {
      lines.append("Forecast gap")
      return
    }
    let live = SeaForecast(series: series, areas: areas, now: now)
    let saved = route.savedArchive.map { SeaForecast(archive: $0, now: now) }
    var cache = [Point: WaterMatch]()
    var prior = [Point: WaterMatch]()
    let version = route.savedVersion
    let original = version?.timing
    let timing = check.timing
    func comparePath(_ path: [Point], start: Date?, homeward: Bool) throws -> [Change] {
      guard let start, let speed = timing.knots else { return [] }
      let track = SeaTrack(path, start: start, knots: speed)
      let same = path == (homeward ? version?.back : version?.out)
      let previousStart = homeward ? route.savedSchedule?.leave : original?.departure
      let marks = try track.marks(grids: live.grids.union(saved?.grids ?? []))
      var output = [Change]()
      for mark in marks {
        try Task.checkCancellation()
        guard let instant = mark.time, instant >= now else { continue }
        let sample = live.sample(mark, cache: &cache)
        var old: SeaSample?
        if same, let previousStart, let knots = original?.knots {
          let previous = SeaMark(
            point: mark.point, nm: mark.nm, time: previousStart + mark.nm / knots * 3600,
            courses: mark.courses, singleTime: false)
          old = saved?.sample(previous, cache: &prior)
        }
        let revision =
          !same && version != nil
          ? "Different sample" : sample.revision(from: old, boat: route.boat)
        guard revision != "Unchanged" else { continue }
        let direction = homeward ? "Home" : "Outward"
        var label = direction + String(format: " · %.2f NM · ", mark.nm) + revision
        let fields = ForecastField.allCases.filter {
          sample.readings[$0] != nil || old?.readings[$0] != nil
        }
        func readings(_ sample: SeaSample) -> String {
          let values = fields.map { $0.label + " " + (sample.readings[$0]?.quantity ?? "—") }
          return timing.crossingTime(sample.time) + " · "
            + (values.isEmpty ? "Forecast gap" : values.joined(separator: ", "))
        }
        if let old { label += "\nSaved · " + readings(old) }
        label += "\nLatest · " + readings(sample)
        output.append(Change(point: mark.point, label: label))
      }
      return output
    }
    let active = try comparePath(
      route.path, start: timing.departure, homeward: route.direction == .home)
    let back = try comparePath(route.back, start: home == nil ? nil : leave, homeward: true)
    changes += active + back
  }
}
