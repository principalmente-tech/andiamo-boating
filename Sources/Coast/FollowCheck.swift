import Foundation

/// A trip-owned selection. Keep proof digests, never the text of expiring notices.
public struct FollowRoute: Codable, Sendable {
  public let name: String
  public let direction: Course
  public let planID, revisionID: UUID?
  public let boat: TripBoat
  public let width: PassageWidth
  public let destination: String
  public let destinationZone: String?
  public private(set) var path: [Point]
  public private(set) var generated: Set<Int>
  public private(set) var zone: String?
  public private(set) var knots: Double?
  public fileprivate(set) var acceptedAt, projectedDeparture: Date?
  public fileprivate(set) var returnBlocked = false
  public fileprivate(set) var requiresReview: Bool
  fileprivate let generation: UUID?
  fileprivate let planned: Date?
  public let stay: Double?
  public let back: [Point]
  public private(set) var returnBends: Set<Int>?
  public let deadline: Date?
  public let returnEndpoint: Point?
  public let returnFailure: String?
  // The personal passage can be edited or deleted while this recording is open.
  public private(set) var savedSchedule: Schedule?
  var savedVersion: PassageVersion?
  var savedArchive: CrossingArchive?
  fileprivate var proof: ReviewProof?
  fileprivate var backProof: ReviewProof?

  private static func zone(at point: Point?) -> String? {
    guard let point else { return nil }
    let zones = PortZone.candidates(point)
    return zones.count == 1 ? zones.first : nil
  }

  private static func valid(_ path: [Point]) -> Bool {
    path.count >= 2 && path.allSatisfy(\.valid)
      && zip(path, path.dropFirst()).allSatisfy { $0 != $1 }
  }

  public init?(_ voyage: Voyage, direction: Course) {
    let version = PassageVersion(voyage, selected: true)
    let selection = voyage.selection(direction)
    guard let work = voyage.work, !voyage.hasDraft(direction),
      !work.paired, work.pending.isEmpty,
      work.draftWidth == nil, work.draftBoat == nil, work.draftTime == nil,
      let proof = work.selected[direction], proof.path == selection, proof.width == version.width,
      Self.valid(selection), let revision = voyage.revisions.last, revision.version == version
    else { return nil }
    name = voyage.name
    self.direction = direction
    self.proof = proof
    planID = voyage.id
    revisionID = revision.id
    savedSchedule = revision.schedule
    savedVersion = version
    savedArchive = revision.archive
    generation = work.generation
    path = selection
    returnBends = version.turns[.home] ?? []
    generated = version.turns[direction] ?? []
    boat = version.boat
    width = version.width
    zone = version.timing?.homeZone ?? Self.zone(at: version.out.first)
    knots = version.timing?.knots ?? version.boat.sketchSpeed
    stay = version.timing?.stay
    deadline = version.timing?.deadline
    returnEndpoint =
      direction == .home
      ? selection.last : version.back.first == selection.last ? version.back.last : nil
    returnFailure = nil
    planned = direction == .out ? revision.schedule.arrival : revision.schedule.home
    back = direction == .out ? version.back : []
    backProof = direction == .out ? work.selected[.home] : nil
    destination = direction == .out ? version.stop?.label ?? voyage.name : "Home"
    destinationZone =
      direction == .out ? version.timing?.stopZone ?? Self.zone(at: selection.last) : zone
    requiresReview = false
  }

  public init?(path: [Point], name: String = "From boat") {
    guard Self.valid(path) else { return nil }
    self.path = path
    self.name = name
    direction = .out
    planID = nil
    revisionID = nil
    generation = nil
    generated = []
    boat = TripBoat()
    width = PassageWidth()
    destination = name
    destinationZone = Self.zone(at: path.last)
    zone = Self.zone(at: path.first)
    planned = nil
    stay = nil
    deadline = nil
    returnEndpoint = nil
    returnFailure = nil
    back = []
    requiresReview = true
  }

  init?(
    replacing old: FollowRoute, bay: BayRoute, endpoint: Bool, returnEndpoint: Point?,
    returnFailure: String?
  ) {
    guard Self.valid(bay.out.path), bay.out.canReview, bay.out.path.last == bay.stop.water,
      bay.width == old.width, bay.boat == old.boat, bay.timing.knots == old.knots,
      bay.timing.homeZone == old.zone
    else { return nil }
    name = bay.stop.label
    destination = name
    direction = endpoint ? .home : .out
    planID = nil
    revisionID = nil
    generation = nil
    planned = nil
    path = bay.out.path
    returnBends = bay.turns[.home] ?? []
    generated = bay.turns[.out] ?? []
    savedSchedule = old.savedSchedule
    savedVersion = old.savedVersion
    savedArchive = old.savedArchive
    zone = old.zone
    knots = old.knots
    destinationZone = bay.timing.stopZone
    width = old.width
    boat = old.boat
    stay = endpoint ? nil : bay.timing.stay
    deadline = endpoint ? nil : bay.timing.deadline
    back = endpoint ? [] : bay.back.path
    self.returnEndpoint = endpoint ? bay.stop.water : returnEndpoint
    // Keep transient warning details out of the trip journal.
    if endpoint {
      self.returnFailure = nil
    } else if let returnFailure {
      self.returnFailure =
        returnFailure.hasPrefix("Return blocked") ? "Return blocked" : "Return unavailable"
    } else {
      guard Self.valid(back), back.first == path.last, back.last == returnEndpoint else {
        return nil
      }
      self.returnFailure = nil
    }
    requiresReview = true
  }

  init?(home path: [Point], bends: Set<Int>, timing: TripTiming, original: FollowRoute?) {
    guard Self.valid(path) else { return nil }
    self.path = path
    generated = bends
    name = "Home"
    direction = .home
    planID = nil
    revisionID = nil
    generation = nil
    destination = "Home"
    zone = timing.homeZone
    destinationZone = timing.homeZone
    knots = timing.knots
    deadline = timing.deadline
    width = original?.width ?? PassageWidth()
    boat = original?.boat ?? TripBoat()
    stay = nil
    back = []
    returnEndpoint = path.last
    returnFailure = nil
    requiresReview = true
    planned = original?.savedSchedule?.home
    savedSchedule = original?.savedSchedule
    savedVersion = original?.savedVersion
    savedArchive = original?.savedArchive
  }

  func rejoined(connector: [Point], bends: Set<Int>, leg: Int) -> Self? {
    guard path.indices.contains(leg), leg + 1 < path.count, Self.valid(connector) else {
      return nil
    }
    let next = leg + 1
    let atTurn = connector.last == path[next]
    let index = connector.count - (atTurn ? 1 : 0)
    var result = self
    result.path = Array(connector.prefix(index)) + path[next...]
    guard Self.valid(result.path) else { return nil }
    result.generated = bends.union(generated.filter { $0 >= next }.map { $0 - next + index })
    result.requiresReview = true
    result.acceptedAt = nil
    result.projectedDeparture = nil
    return result
  }

  public func current(in book: Personal) -> Bool {
    guard let planID else { return true }
    guard let plan = book.plans.first(where: { $0.id == planID }) else { return false }
    return plan.work?.generation == generation && plan.revisions.last?.id == revisionID
  }

  public func fromBoat(_ point: Point, retaining index: Int) -> Self? {
    guard path.indices.contains(index) else { return nil }
    var result = self
    result.path = [point] + path[index...]
    guard Self.valid(result.path) else { return nil }
    result.generated = Set(generated.filter { $0 >= index }.map { $0 - index + 1 })
    result.requiresReview = true
    result.acceptedAt = nil
    result.projectedDeparture = nil
    return result
  }

  public func speed(_ knots: Double, zone: String) -> Self? {
    guard knots.isFinite, knots > 0, TimeZone(identifier: zone) != nil else { return nil }
    var result = self
    result.knots = knots
    result.zone = zone
    return result
  }
}

public struct FollowCheck: Sendable {
  public let route: FollowRoute
  public let active: LegCheck
  public let back: LegCheck?
  public let arrival: Date?
  public let difference: TimeInterval?
  public let changes: [String]
  public let pending: [String: LegIssue]
  public let needsReview: Bool
  public let heldLegs: Set<Int>
  private let at, checkedAt: Date
  public let timing: TripTiming
  public let schedule: Schedule
  public let pendingBack: [String: LegIssue]
  public var returnBlocked: Bool { route.returnFailure != nil || back?.canReview == false }

  public var summary: String {
    var lines = [String]()
    if let failure = route.returnFailure {
      lines.append(failure)
    } else if let block = back?.issues.first(where: { $0.kind == .stop })
      ?? back?.issues.first(where: \.blocking)
    {
      let status = block.kind == .gap ? "Return unavailable" : "Return blocked"
      lines.append(status + " · Leg \(block.leg) · " + block.reason)
    } else if let back, route.backProof?.equivalent(to: back) != true {
      lines.append("Return checks changed · Review before following home")
    }
    if let block = active.issues.first(where: \.blocking) {
      lines.append("\(route.direction.rawValue) · Leg \(block.leg) · " + block.reason)
    }
    if let arrival {
      var line =
        route.destination + " · "
        + timing.label(
          arrival, atStop: route.direction == .out || route.destinationZone != route.zone)
      if let difference {
        line += String(format: " · %+.0f min from plan", difference / 60)
      }
      lines.append(line)
    } else {
      lines.append(
        route.knots == nil
          ? "Untimed · Set trip speed for ETA"
          : route.zone == nil ? "Choose home clock for ETA" : "ETA unavailable")
    }
    if active.staleDetail { lines.append("Stale detail") }
    lines.append(active.clearanceSummary)
    return lines.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// The departure can be earlier than the last evidence check during live projection.
  public init(
    route: FollowRoute, at: Date, areas: [SavedArea], board: WarningBoard,
    progress: (leg: Int, metres: Double)? = nil
  ) throws {
    self.route = route
    self.at = at
    checkedAt = board.now
    timing = TripTiming(
      homeZone: route.zone, departure: at, knots: route.knots, stay: route.stay,
      deadline: route.deadline, stopZone: route.destinationZone)
    let projection = Schedule(
      out: route.path, home: route.back, timing: timing,
      designatedHome: route.returnEndpoint ?? route.back.last)
    let context = LegContext(
      areas: areas, notices: board.passageNotices, now: board.now, width: route.width,
      boat: route.boat)
    func check(_ path: [Point], _ date: Date?) throws -> LegCheck {
      try LegCheck(
        path: path, context: context, departure: date, knots: route.knots,
        checks: route.knots == nil ? [] : board.navigationChecks)
    }
    var active = try check(route.path, at)
    if let progress { active.remaining(leg: progress.leg, metres: progress.metres) }
    self.active = active
    arrival = active.canReview ? projection.arrival : nil
    difference = arrival.flatMap { end in route.planned.map { end.timeIntervalSince($0) } }
    back =
      route.back.isEmpty
      ? nil : try check(route.back, route.path.last == route.back.first ? projection.leave : nil)
    schedule =
      active.canReview && back?.canReview != false && route.returnFailure == nil
      ? projection : Schedule(out: active.canReview ? route.path : [], home: [], timing: timing)
    var returnEstimates = [String: LegIssue]()
    if let back, back.canReview, route.returnFailure == nil {
      for conflict in back.conflicts
      where route.backProof?.decisions?.contains(conflict.key) != true {
        returnEstimates["home/" + conflict.key] = back.issues[conflict.limiting]
      }
    }
    pendingBack = returnEstimates
    var changed =
      try route.proof?.changedLegs(active, context: context, progress: progress)
      ?? Set(route.path.indices.dropFirst())
    if route.requiresReview { changed = Set(route.path.indices.dropFirst()) }
    var estimates = [String: LegIssue]()
    for conflict in active.conflicts where route.proof?.decisions?.contains(conflict.key) != true {
      estimates[conflict.key] = active.issues[conflict.limiting]
      changed.formUnion(conflict.indices.map { active.issues[$0].leg })
    }
    pending = estimates
    needsReview =
      !changed.isEmpty || (back.map { route.backProof?.equivalent(to: $0) != true } ?? false)
    heldLegs = changed.union(active.issues.filter(\.blocking).map(\.leg))
    changes = changed.sorted().map { leg in
      let details = active.issues.filter { $0.leg == leg }.map {
        $0.start.minutes + " · " + $0.reason
      }
      return "Leg \(leg) · " + (active.staleDetail ? "Stale detail · " : "")
        + details.joined(separator: "\n")
    }
  }

  /// A changing projection alone is harmless. The reviewed selection and
  /// assumptions, contributing editions and all applicable facts must still match.
  public func sameEvidence(as other: FollowCheck) -> Bool {
    route.planID == other.route.planID && route.revisionID == other.route.revisionID
      && route.direction == other.route.direction && route.generation == other.route.generation
      && route.name == other.route.name && route.knots == other.route.knots
      && route.zone == other.route.zone && route.boat == other.route.boat
      && route.stay == other.route.stay && route.deadline == other.route.deadline
      && route.destination == other.route.destination
      && route.destinationZone == other.route.destinationZone
      && route.returnEndpoint == other.route.returnEndpoint
      && route.returnFailure == other.route.returnFailure
      && pendingBack.keys == other.pendingBack.keys
      && route.generated == other.route.generated && heldLegs == other.heldLegs
      && pending.keys == other.pending.keys && active.sameEvidence(as: other.active)
      && (back.map { other.back?.sameEvidence(as: $0) == true } ?? (other.back == nil))
  }

  public func accepted(
    reviewed: Bool = false, estimates: Set<String> = [], outwardOnly: Bool = false
  ) -> FollowRoute? {
    guard active.canReview, !needsReview || reviewed, !returnBlocked || outwardOnly,
      outwardOnly || estimates.isSuperset(of: pendingBack.keys),
      estimates.isSuperset(of: pending.keys), let proof = try? ReviewProof(active)
    else { return nil }
    var result = route
    result.acceptedAt = checkedAt
    result.projectedDeparture = at
    result.returnBlocked = returnBlocked
    result.requiresReview = false
    result.proof = proof
    if let back, !outwardOnly, !returnBlocked {
      guard let reviewedReturn = try? ReviewProof(back) else { return nil }
      result.backProof = reviewedReturn
    } else {
      result.backProof = nil
    }
    return result
  }
}
