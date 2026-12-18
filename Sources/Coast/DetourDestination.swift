import Foundation

/// A fixed comparison origin. Recalculating from a newer fix invalidates all rows together.
public struct DetourDestination: Sendable {
  public enum Purpose: Sendable { case stop, endpoint }
  public let original: FollowRoute
  public let recordedHome: Point
  public let start: Point
  public let now: Date
  public var purpose: Purpose?
  public var home: Point?
  public var minutes = ""

  public init(route: FollowRoute, recordedHome: Point, start: Point, now: Date) {
    original = route
    self.recordedHome = recordedHome
    self.start = start
    self.now = now
    if route.direction == .home {
      home = route.path.last
    } else {
      purpose = .stop
      if !route.back.isEmpty && route.back.first != route.path.last {
        home = nil
      } else if let selected = route.returnEndpoint {
        home = selected
      } else if route.back.isEmpty {
        home = recordedHome
      } else if route.back.first == route.path.last {
        home = route.back.last
      }
    }
  }

  public var timing: TripTiming {
    let stop = purpose == .stop
    let stay =
      original.direction == .home ? FuelInputs.number(minutes).map { $0 * 60 } : original.stay
    return TripTiming(
      homeZone: original.zone, departure: now, knots: original.knots,
      stay: stop ? stay : nil, deadline: stop ? original.deadline : nil, origin: start)
  }

  public var ready: Bool {
    purpose == .endpoint
      || (purpose == .stop && home != nil
        && (original.direction != .home || timing.stay != nil))
  }

  func route(_ link: StopLink, areas: [SavedArea], board: WarningBoard) throws -> BayRoute {
    guard let purpose else { throw StopError("Choose extra stop or new endpoint") }
    var evidence = board
    evidence.now = max(now, board.now)
    return try BayRoute(
      start: start, home: purpose == .stop ? home : nil, stop: link, original: nil, fresh: true,
      timing: timing, width: original.width, boat: original.boat, areas: areas,
      board: evidence, endpoint: purpose == .endpoint)
  }

  public func proposal(_ row: BayRoute) -> FollowRoute? {
    guard ready, row.out.canReview, row.out.path.first == start,
      row.timing.departure == timing.departure, row.timing.knots == timing.knots,
      row.timing.stay == timing.stay, row.timing.deadline == timing.deadline,
      row.boat == original.boat, row.width == original.width,
      row.designatedHome == (purpose == .stop ? home : nil),
      row.endpoint == (purpose == .endpoint)
    else { return nil }
    return FollowRoute(
      replacing: original, bay: row, endpoint: row.endpoint,
      returnEndpoint: row.designatedHome, returnFailure: row.returnFailure)
  }
}
