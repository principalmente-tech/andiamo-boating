import Foundation

/// A comparison never stages a draft or changes the reference version.
/// An empty path is a failed or unavailable search, never a direct fallback.
public struct BayRoute: Sendable {
  public let out, back: LegCheck
  public let limit: LegCheck?
  public let outFailure, backFailure: String?
  public let incomplete: Bool
  let endpoint: Bool
  let designatedHome: Point?
  public let returnFailure: String?
  public let turns: [Course: Set<Int>]
  public let timing: TripTiming
  public let schedule: Schedule
  public let stop: StopLink
  public let width: PassageWidth
  public let boat: TripBoat
  public let sea: SeaPassage?
  public var visit: SeaLeg? { sea?.stop }

  public static func checkWater(
    _ point: Point, width: PassageWidth, areas: [SavedArea], board: WarningBoard
  ) throws {
    try Task.checkCancellation()
    try LegContext(areas: areas, notices: board.passageNotices, now: board.now, width: width)
      .checkWater(point)
  }

  public init(
    start: Point, home: Point?, stop: StopLink, original: PassageVersion?, fresh: Bool,
    timing inputs: TripTiming, width: PassageWidth, boat: TripBoat, areas: [SavedArea],
    board: WarningBoard, endpoint: Bool = false
  ) throws {
    self.endpoint = endpoint
    designatedHome = home
    try Task.checkCancellation()
    let context = LegContext(
      areas: areas, notices: board.passageNotices, now: board.now, width: width, boat: boat)
    try context.checkWater(stop.water)
    do {
      try context.checkWater(start)
    } catch let error as StopError {
      throw StopError("Start · " + error.reason, missing: error.missing)
    }
    self.stop = stop
    self.width = width
    self.boat = boat
    let zones = PortZone.candidates(stop.water)
    let chosen =
      inputs.stop == stop.water
      ? inputs.stopZone.flatMap(TimeZone.init(identifier:))?.identifier : nil
    let clock = TripTiming(
      homeZone: inputs.homeZone, departure: inputs.departure, knots: inputs.knots,
      stay: inputs.stay,
      deadline: inputs.deadline, stopZone: chosen ?? (zones.count == 1 ? zones.first : nil),
      origin: start, stop: stop.water)
    timing = clock
    let retain = !fresh && start == original?.out.first
    func check(_ path: [Point], _ at: Date?) throws -> LegCheck {
      try LegCheck(
        path: path, context: context, departure: at, knots: clock.knots,
        checks: board.navigationChecks)
    }
    let empty = try check([], nil)
    var generated = [Course: Set<Int>]()
    var limited = false
    var blocked = false
    func find(_ side: Course, from: Point, to: Point?, at: Date?) throws -> (LegCheck, String?) {
      guard let to else { return (empty, "Choose which port is home") }
      let name = side == .out ? "Outward" : "Return"
      if side == .home {
        do {
          try context.checkWater(to)
        } catch let error as StopError {
          blocked = !error.missing
          return (empty, "Home · " + error.reason)
        }
      }
      var anchors = [from]
      if retain, let original {
        let old = side == .out ? original.out : original.back
        for index in old.indices.dropFirst().dropLast()
        where original.turns[side]?.contains(index) != true {
          anchors.append(old[index])
        }
      }
      anchors.append(to)
      let router = WaterRouter(
        areas: areas, notices: context.notices, now: board.now, width: width,
        departure: at, knots: clock.knots, boat: boat)
      var points = [Point]()
      var bends = Set<Int>()
      do {
        let incomplete = try router.suggest(
          anchors, anchors: Array(anchors.indices), request: .whole, points: &points, turns: &bends)
        limited = limited || incomplete
        let result = try check(points, at)
        guard result.canReview, points.first == from, points.last == to else {
          throw SuggestionFailure(.incomplete, .whole, 0, anchors.count - 1)
        }
        generated[side] = bends
        return (result, nil)
      } catch let failure as SuggestionFailure {
        let diagnosis = try check(anchors, at)
        let obstruction = diagnosis.issues.first { $0.kind == .stop }
        if let obstruction, failure.reason != .detail && failure.reason != .incomplete {
          if side == .home { blocked = true }
          return (
            empty, name + " blocked · " + obstruction.bayLabel(clock) + " · " + failure.message
          )
        }
        return (empty, name + " · " + failure.message)
      }
    }
    let outward = try find(.out, from: start, to: stop.water, at: clock.departure)
    (out, outFailure) = outward
    let leave = Schedule(out: out.path, home: [], timing: clock).leave
    if endpoint {
      back = empty
      backFailure = nil
    } else {
      (back, backFailure) = try find(.home, from: stop.water, to: home, at: leave)
    }
    returnFailure = backFailure == nil ? nil : blocked ? "Return blocked" : "Return unavailable"
    turns = generated
    incomplete = limited
    let times = Schedule(out: out.path, home: back.path, timing: clock, designatedHome: home)
    schedule = times
    let returnPath = back.path
    limit = try times.limit.map { try check(returnPath, $0) }
    // A forecast sampling limit does not erase an independently checked path.
    sea = try? SeaPassage(
      out: out.path, back: back.path, timing: clock, schedule: times, boat: boat, areas: areas,
      now: board.now)
    try Task.checkCancellation()
  }

  public var summary: [String] {
    var lines = [outFailure, backFailure].compactMap { $0 }
    if let issue = limit?.issues.first(where: \.blocking) {
      lines.append(
        (issue.kind == .stop ? "Return blocked at limit" : "Missing detail at limit") + " · "
          + issue.bayLabel(timing))
    }
    if incomplete { lines.append("Detour search incomplete · Checked path shown") }
    for (name, check) in [("Outward", out), ("Return", back), ("At limit", limit)] {
      guard let check, !check.path.isEmpty else { continue }
      if let conflict = check.conflicts.first {
        lines.append(
          name
            + " · Review estimate · Leg \(check.issues[conflict.limiting].leg) · \(conflict.remaining) m"
        )
      }
    }
    func duration(_ seconds: Double?) -> String {
      seconds.map { String(format: "%.0f min", $0 / 60) } ?? "Time unknown"
    }
    if timing.knots == nil { lines.append("Time unknown · Set speed over ground") }
    if !out.path.isEmpty {
      lines.append("Outward · " + duration(schedule.outSeconds))
      if schedule.arrival == nil {
        lines.append("Outward undated · Set departure and speed")
      } else {
        lines.append("Arrive " + timing.label(schedule.arrival, atStop: true))
        if !endpoint {
          lines.append(
            schedule.leave == nil
              ? "Choose a stay" : "Leave " + timing.label(schedule.leave, atStop: true))
        }
      }
    }
    if !back.path.isEmpty {
      lines.append("Return · " + duration(schedule.homeSeconds))
      if schedule.home == nil {
        lines.append("Return undated · Check outward trip and stay")
      } else {
        lines.append("Home " + timing.label(schedule.home) + " · " + schedule.marginLabel)
      }
      if let limit = schedule.limit {
        lines.append("Leave by (travel time only) " + timing.label(limit, atStop: true))
      }
    }
    let legs = [sea?.out, sea?.back, sea?.stop, sea?.limit].compactMap { $0 }
    if sea == nil
      || legs.contains(where: { !$0.gaps.isEmpty || $0.samples.first?.missing.isEmpty == false })
    {
      lines.append("Forecast gaps")
    }
    if let finding = legs.compactMap({ $0.weather.findings.first }).first {
      lines.append("Personal limits · " + finding.label)
    }
    if out.staleDetail || back.staleDetail { lines.append("Stale chart detail") }
    lines.append(
      width.beam == nil
        ? "Notice coverage incomplete · Width unchecked" : "Notice coverage incomplete")
    return lines
  }

  public var details: [String] {
    var lines = [String]()
    for (name, check, leg) in [
      ("Outward", out, sea?.out), ("Return", back, sea?.back), ("At limit", limit, sea?.limit),
    ] {
      guard let check, !check.path.isEmpty else { continue }
      lines.append(name + " · " + check.clearanceSummary)
      if check.staleDetail { lines.append("Stale chart detail") }
      lines += check.issues.map { $0.bayLabel(timing) }
      lines += check.unplaced.map { "Unplaced · " + $0 }
      if let leg { lines += leg.bayDetails }
    }
    if let visit, !visit.samples.isEmpty { lines += ["Visit"] + visit.bayDetails }
    return lines
  }

  public func paired(at point: Point, home: Bool = false, limit: Bool = false) -> [String] {
    guard let pair = sea?.pair(at: point, home: home, limit: limit) else {
      return ["Forecast unavailable"]
    }
    var result = [pair.shared ? "Same position" : "Separate positions"]
    for (name, sample) in [("Outward", pair.out), (limit ? "At limit" : "Return", pair.back)] {
      guard let sample else {
        result.append(name + " path unavailable")
        continue
      }
      result.append(name + " · " + sample.compact)
      result += sample.details(timing)
    }
    return result
  }
}

extension LegIssue {
  fileprivate func bayLabel(_ timing: TripTiming) -> String {
    let prefix = shortfall ? "Review estimate" : isEstimate ? "Estimate" : kind.rawValue
    var stretch = entry.map { timing.label($0) } ?? "Undated"
    if let exit, exit != entry { stretch += " – " + timing.label(exit) }
    stretch += String(format: " · %.5f°, %.5f°", start.lat, start.lon)
    if end != start { stretch += String(format: " → %.5f°, %.5f°", end.lat, end.lon) }
    return "\(prefix) · Leg \(leg) · \(stretch) · " + reason
  }
}

extension SeaLeg {
  fileprivate var bayDetails: [String] {
    ["Personal limits · " + weather.summary] + weather.findings.map(\.label) + coverage
      + jumps.map(\.label)
  }
}
