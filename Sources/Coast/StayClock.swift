import Foundation

public struct StayRow: Sendable {
  public let name: String
  public let departure: Date
  public let home: Date?
  public let margin: TimeInterval?
  public let checks: LegCheck
  public var blocked: Bool { checks.issues.contains { $0.kind == .stop } }
  public var missing: Bool { checks.issues.contains { $0.kind == .gap } }
  public var status: String {
    if blocked { return "Return blocked · Conditional times" }
    if missing { return "Return unavailable · Missing detail" }
    return checks.staleDetail ? "Stale detail · Review gaps" : "Checks incomplete"
  }
}

/// All five checks see one set of notices. Past schedules are references,
/// never evidence of what was in force before the current bulletin.
public struct StayClock: Sendable {
  public let now, later: StayRow
  public let planned, adjusted, limit: StayRow?
  public var rows: [StayRow] { [now, later, limit, adjusted, planned].compactMap { $0 } }
  public var headline: String {
    let blocked = rows.filter(\.blocked).map(\.name)
    if !blocked.isEmpty { return "Return blocked · " + blocked.joined(separator: ", ") }
    return now.missing ? "Return unavailable · Missing detail" : "Return crossing"
  }
  init(
    path: [Point], timing: TripTiming, planned: Date?, arrival: Date?, areas: [SavedArea],
    board: WarningBoard, boat: TripBoat, width: PassageWidth
  ) throws {
    let context = LegContext(
      areas: areas, notices: board.passageNotices, now: board.now, width: width, boat: boat)
    let duration = Schedule(out: path, home: [], timing: timing).outSeconds
    func shifted(_ instant: Date?, _ seconds: Double?) -> Date? {
      guard let instant, let seconds,
        (Date.distantPast...Date.distantFuture).contains(instant + seconds)
      else { return nil }
      return instant + seconds
    }
    func row(_ name: String, _ date: Date) throws -> StayRow {
      let check = try LegCheck(
        path: path, context: context, departure: date, knots: timing.knots,
        checks: board.navigationChecks)
      let home = check.issues.contains { $0.kind == .gap } ? nil : shifted(date, duration)
      return StayRow(
        name: name, departure: date, home: home,
        margin: home.flatMap { timing.deadline?.timeIntervalSince($0) }, checks: check)
    }
    now = try row("Leave now", board.now)
    later = try row("Stay 30 min", board.now + 1800)
    self.planned = try planned.map { try row("Saved leave", $0) }
    adjusted = try shifted(arrival, timing.stay).map { try row("Full stay", $0) }
    limit =
      now.missing
      ? nil : try shifted(timing.deadline, duration.map { -$0 }).map { try row("Travel limit", $0) }
  }
}
