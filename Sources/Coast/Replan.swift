import Foundation

extension FollowRoute {
  /// Reconnect only at the reviewed endpoint. Previous turns remain in the
  /// comparison, never as implicit targets on the new approach.
  public func replan(
    from fix: TripFix, via: [Point] = [], areas: [SavedArea], board: WarningBoard,
    departure: Date? = nil
  ) throws -> FollowCheck {
    try Task.checkCancellation()
    guard fix.reliable(at: board.now, precise: true) else {
      throw RejoinFailure(point: fix.point, reason: "Wait for a reliable position.")
    }
    guard path.count >= 2, let end = path.last, end != fix.point else {
      throw RejoinFailure(point: fix.point, reason: "Check the destination at the boat.")
    }
    let margin = try PassageWidth(beam: width.beam, extra: (width.extra ?? 0) + fix.error)
    let notices = board.passageNotices
    do {
      try LegContext(
        areas: areas, notices: notices.filter { $0.start <= board.now }, now: board.now,
        width: margin, boat: boat
      ).checkWater(fix.point, at: board.now)
    } catch let error as StopError {
      throw RejoinFailure(point: fix.point, reason: "At boat · " + error.reason)
    }
    let router = WaterRouter(
      areas: areas, notices: notices, now: board.now, width: width,
      departure: departure ?? board.now, knots: knots, boat: boat)
    let anchors = [fix.point] + via + [end]
    var approach = [Point]()
    var bends = Set<Int>()
    do {
      _ = try router.suggest(
        anchors, anchors: Array(anchors.indices), request: .whole, points: &approach, turns: &bends)
    } catch let failure as SuggestionFailure {
      throw RejoinFailure(point: anchors[failure.last], reason: failure.message)
    }
    guard TurnTracker.matches(path: approach, fix: fix, moving: true),
      let proposal = rejoined(connector: approach, bends: bends, leg: path.count - 2)
    else {
      throw RejoinFailure(
        point: fix.point, reason: "First target uncertain. Check position or edit the approach.")
    }
    let preview = try FollowCheck(
      route: proposal, at: departure ?? board.now, areas: areas, board: board)
    try Task.checkCancellation()
    if let block = preview.active.issues.first(where: \.blocking) {
      throw RejoinFailure(point: block.start, reason: block.reason)
    }
    return preview
  }
}
