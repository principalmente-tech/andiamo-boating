import Foundation

public struct HomeDraft: Codable, Sendable {
  public let route: FollowRoute
  public let departure: Date
  public let via: [Point]
  public let recordingStart: Bool
  let generation: UUID
}

public struct HomeReview: Identifiable, Sendable {
  public let id: UUID
  public let check: FollowCheck
  init(id: UUID = UUID(), check: FollowCheck) {
    self.id = id
    self.check = check
  }
}

public struct Stay: Sendable {
  public let original: FollowRoute?
  public let recordingHome: Point
  public let reviewedHome: Point?
  public let timing: TripTiming
  public let path, accepted, via: [Point]
  public let legacy: Bool
  public let matched: Bool
  public let clock: StayClock?
  public let draft: HomeDraft?
  public let generation: UUID
  public let arrival: Date?
  public let fixedZone: Bool
  let route: FollowRoute?

  public var headline: String {
    if let clock { return clock.headline }
    if original?.returnFailure == "Return blocked" { return "Return blocked" }
    if path.isEmpty {
      return original?.back.isEmpty == false
        ? "Return unavailable · Disconnected path" : original?.returnFailure ?? "No return route"
    }
    return "Return unavailable · Check route detail"
  }

  init?(trip: FreeTrip, fix: TripFix?, areas: [SavedArea], board: WarningBoard, generation: UUID) {
    guard trip.openStop != nil || trip.unguidedHome else { return nil }
    self.generation = generation
    let source = (trip.unguidedHome ? trip.sections.last : trip.guidance)?.route
    original = source
    recordingHome = trip.home.point
    reviewedHome = source?.returnEndpoint ?? source?.savedVersion?.out.first
    let options = source?.zone == nil ? PortZone.candidates(reviewedHome ?? recordingHome) : []
    let stopZones = trip.openStop?.fix.map { PortZone.candidates($0.point) } ?? []
    let settings = trip.homeSettings
    let zone = source?.zone ?? settings?.homeZone ?? (options.count == 1 ? options.first : nil)
    fixedZone = source?.zone != nil || settings?.deadline != nil
    timing = TripTiming(
      homeZone: zone, departure: board.now, knots: settings?.knots ?? source?.knots,
      stay: source?.stay, deadline: source?.deadline ?? settings?.deadline,
      stopZone: stopZones.count == 1 ? stopZones.first : source?.destinationZone)
    if let source, source.direction == .out, source.back.count >= 2,
      source.back.first == source.path.last, source.back.last == source.returnEndpoint
    {
      accepted = source.back
    } else {
      accepted = []
    }
    let selected = trip.comparingDraft ? trip.homeDraft : nil
    draft = selected
    path = selected?.route.path ?? accepted
    let bends = selected?.route.generated ?? source?.returnBends
    legacy = bends == nil && path.count > 2
    let points = path
    via =
      selected?.via
      ?? points.indices.dropFirst().dropLast().compactMap {
        bends?.contains($0) == true ? nil : points[$0]
      }
    route = FollowRoute(home: path, bends: bends ?? [], timing: timing, original: source)
    matched = fix.map { TurnTracker.matches(path: points, fix: $0) } ?? false
    arrival = trip.openStop?.arrival == true ? trip.openStop?.start : nil
    if let route {
      clock = try? StayClock(
        path: path, timing: timing, planned: source?.savedSchedule?.leave, arrival: arrival,
        areas: areas, board: board, boat: route.boat, width: route.width)
    } else {
      clock = nil
    }
  }

  public func search(
    from fix: TripFix, recordingStart: Bool, via: [Point], later: Bool, areas: [SavedArea],
    board: WarningBoard
  ) throws -> HomeDraft {
    let end = recordingStart ? recordingHome : reviewedHome ?? recordingHome
    guard
      let seed = FollowRoute(home: [fix.point, end], bends: [], timing: timing, original: original)
    else {
      throw RejoinFailure(point: end, reason: "Check home position at the boat.")
    }
    let date = board.now + (later ? 1800 : 0)
    let result = try seed.replan(from: fix, via: via, areas: areas, board: board, departure: date)
    return HomeDraft(
      route: result.route, departure: date, via: via, recordingStart: recordingStart,
      generation: generation)
  }
}
