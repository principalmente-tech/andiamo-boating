import Foundation

public struct RejoinFailure: LocalizedError {
  public let point: Point
  public let reason: String
  public var errorDescription: String? { reason }
}

/// Keep selection tied to one accepted segment. New fixes move only the
/// connector origin, never the chosen meeting point.
public struct Rejoin: Sendable {
  public let line: Geodesic
  public let leg: Int
  public let target: String
  public var via = [Point]()
  public var along: Double {
    didSet { along = along.isFinite ? min(line.meters, max(0, along)) : oldValue }
  }
  public var point: Point { line.point(at: along) }
  private let accepted: Date?
  private let start: TripFix

  public init?(section: GuidedSection, near: Point) {
    let path = section.route.path
    let leg = section.leg
    guard near.valid, path.indices.contains(leg), leg + 1 < path.count,
      let line = Geodesic(path[leg], path[leg + 1])
    else { return nil }
    self.line = line
    self.leg = leg
    target = section.target
    start = section.start
    accepted = section.route.acceptedAt
    along = line.project(near).along
  }

  public mutating func select(_ position: Point) {
    guard position.valid else { return }
    along = line.project(position).along
  }

  public func check(section: GuidedSection, fix: TripFix, areas: [SavedArea], board: WarningBoard)
    throws -> FollowCheck
  {
    try Task.checkCancellation()
    let route = section.route
    guard section.end == nil, section.start == start, section.leg == leg,
      route.acceptedAt == accepted, route.path[leg] == line.start, route.path[leg + 1] == line.end
    else {
      throw RejoinFailure(point: point, reason: "Leg changed · Select a new rejoin point.")
    }
    guard fix.reliable(at: board.now, precise: true) else {
      throw RejoinFailure(point: fix.point, reason: "Wait for a reliable position.")
    }
    // Geodesic.project bisects to ten micrometres.
    guard let distance = Geodesic(fix.point, point), distance.meters > 0.00001 else {
      throw RejoinFailure(point: point, reason: "Already at the join · Keep following this leg.")
    }
    let allowance = try PassageWidth(
      beam: route.width.beam, extra: (route.width.extra ?? 0) + fix.error)
    do {
      try LegContext(
        areas: areas, notices: board.passageNotices, now: board.now, width: allowance,
        boat: route.boat
      ).checkWater(fix.point)
    } catch let error as StopError {
      throw RejoinFailure(point: fix.point, reason: "At boat · " + error.reason)
    }
    let router = WaterRouter(
      areas: areas, notices: board.passageNotices, now: board.now, width: route.width,
      departure: board.now, knots: route.knots, boat: route.boat)
    let anchors = [fix.point] + via + [point]
    var path = [Point]()
    var bends = Set<Int>()
    do {
      _ = try router.suggest(
        anchors, anchors: Array(anchors.indices), request: .whole, points: &path, turns: &bends)
    } catch let failure as SuggestionFailure {
      // A direct diagnostic locates the blocking stretch. Never present it as a route.
      let direct = try LegCheck(
        path: anchors, areas: areas, notices: board.passageNotices, now: board.now,
        width: route.width, departure: board.now, knots: route.knots, boat: route.boat)
      let issue = direct.issues.first { issue in
        issue.blocking && issue.leg >= failure.first && issue.leg - 1 <= failure.last
      }
      throw RejoinFailure(point: issue?.start ?? anchors[failure.last], reason: failure.message)
    }
    guard let proposed = route.rejoined(connector: path, bends: bends, leg: leg) else {
      throw RejoinFailure(point: point, reason: "Check the approach points and join.")
    }
    return try FollowCheck(route: proposed, at: board.now, areas: areas, board: board)
  }
}
