import Foundation

public struct PassageVersion: Codable, Equatable, Sendable {
  public let stop: StopLink?
  public let out, back: [Point]
  public internal(set) var width: PassageWidth
  private var assumptions: TripBoat?
  public internal(set) var boat: TripBoat {
    get { assumptions ?? TripBoat() }
    set { assumptions = newValue == TripBoat() ? nil : newValue }
  }
  public let turns: [Course: Set<Int>]
  public let timing: TripTiming?

  public init(_ trip: Voyage, selected: Bool = false) {
    stop = selected ? trip.selectedStop : trip.stop
    out = selected ? trip.outbound : trip.path(.out)
    back = selected ? trip.home : trip.path(.home)
    assumptions = (selected ? nil : trip.work?.draftBoat) ?? trip.work?.selectedBoat
    if assumptions == TripBoat() { assumptions = nil }
    width = selected ? trip.selectedWidth : trip.width
    turns = (selected ? trip.work?.selectedGenerated : trip.work?.generated) ?? [:]
    timing = selected ? trip.work?.selectedTime : trip.timing
  }
}

public struct PassageRevision: Codable, Sendable, Identifiable {
  public let id: UUID
  public let selectedAt: Date
  public let version: PassageVersion
  public let schedule: Schedule
  let proofs: [Course: ReviewProof]
  public let limitBlocked: Bool?
  public let landmark: Landmark?
  let archive: CrossingArchive?
  public let estimate: FuelEstimate?
}

extension Voyage {
  public var revisions: [PassageRevision] { work?.revisions ?? [] }
  public var selectedTime: TripTiming? { work?.selectedTime }

  public var needsClockChoice: Bool {
    guard let origin = timing?.origin, let point = path(.out).first, origin != point else {
      return false
    }
    return PortZone.candidates(point) != [timing?.homeZone].compactMap { $0 }
      || timing?.homeZone == nil
  }

  func departure(_ course: Course) -> Date? {
    guard !needsClockChoice else { return nil }
    return course == .out ? timing?.departure : connected ? schedule.leave : nil
  }
}

extension Personal {
  mutating func stage(_ version: PassageVersion, _ timing: TripTiming) throws {
    guard let i = activeIndex else { throw PlotError.invalid }
    var work = plans[i].work ?? PassageWork()
    work.beginEdit([.out, .home], previousWidth: plans[i].width)
    guard !version.boat.fuel.invalid else { throw PlotError.invalid }
    work.draftBoat = version.boat
    work.draftTime = timing
    work.stop = version.stop
    work.generated = version.turns
    work.draftWidth = version.width
    work.drafts = [.out: version.out]
    // An explicit empty path shadows a previously selected return during reuse.
    if !version.back.isEmpty || !plans[i].home.isEmpty { work.drafts[.home] = version.back }
    work.paired = !version.back.isEmpty
    if version.back.isEmpty { course = .out }
    plans[i].work = work
  }
}

public struct DeparturePreview: Sendable {
  public internal(set) var version: PassageVersion
  public var estimate: FuelEstimate { FuelEstimate(self, inputs: version.boat.fuel) }
  public let timing: TripTiming
  public let schedule: Schedule
  public let out, back: LegCheck
  public let limit: LegCheck?
  public let past: Bool
  private let id: UUID
  private let generation: UUID?
  let proposal: Course?
  public private(set) var incomplete = false

  public var headline: String? {
    for (label, check) in [("Return", back), ("Outward", out)] {
      if let item = check.issues.first(where: { $0.kind == .stop })
        ?? check.issues.first(where: { $0.blocking })
      {
        let state = item.kind == .stop ? " blocked" : " missing detail"
        return label + state + " · Leg \(item.leg) · " + timing.label(item.entry) + " · "
          + item.reason
      }
    }
    return nil
  }

  public init(
    _ book: Personal, version: PassageVersion, timing: TripTiming, areas: [SavedArea],
    board: WarningBoard, suggesting: Course? = nil, leg: Int? = nil, retaining: Course? = nil,
    incomplete: Bool = false
  ) throws {
    guard let trip = book.current else { throw PlotError.invalid }
    id = trip.id
    generation = trip.work?.generation
    self.timing = timing
    proposal = suggesting ?? retaining
    self.incomplete = incomplete
    var route = version
    if let side = suggesting {
      var trial = book
      try trial.stage(version, timing)
      let newReturn = side == .home && version.back.isEmpty
      trial.openPassage(trip.id, newReturn ? .out : side)
      let request: SuggestionRequest =
        newReturn ? .newReturn : leg.map(SuggestionRequest.leg) ?? .whole
      let suggestion = try Suggestion(trial, request, areas: areas, board: board)
      self.incomplete = suggestion.incomplete
      let updated = try suggestion.applying(to: trial, areas: areas, board: board)
      guard let result = updated.current else { throw PlotError.stale }
      route = PassageVersion(result)
    }
    self.version = route
    past = timing.departure.map { $0 < board.now } ?? false
    let times = Schedule(out: route.out, home: route.back, timing: timing)
    schedule = times
    let context = LegContext(
      areas: areas, notices: board.passageNotices, now: board.now, width: route.width,
      boat: route.boat)
    func check(_ path: [Point], _ date: Date?) throws -> LegCheck {
      try LegCheck(
        path: path, context: context, departure: date, knots: timing.knots,
        checks: board.navigationChecks)
    }
    out = try check(route.out, timing.departure)
    back = try check(route.back, times.repair == nil ? times.leave : nil)
    limit = try times.limit.map { try check(route.back, $0) }
  }

  public func applying(
    to book: Personal, areas: [SavedArea], board: WarningBoard, landmark: Landmark? = nil,
    focus: Course? = nil
  ) throws
    -> Personal
  {
    guard let trip = book.current, trip.id == id, trip.work?.generation == generation else {
      throw PlotError.stale
    }
    let updated = try DeparturePreview(
      book, version: version, timing: timing, areas: areas, board: board)
    guard updated.out.sameEvidence(as: out), updated.back.sameEvidence(as: back),
      limit.map({ updated.limit?.sameEvidence(as: $0) == true }) ?? (updated.limit == nil)
    else { throw PlotError.stale }
    var next = book
    try next.stage(version, timing)
    if let i = next.activeIndex { next.plans[i].work?.landmark = landmark }
    if let side = focus ?? proposal, side == .out || !version.back.isEmpty {
      next.openPassage(id, side)
    }
    try Task.checkCancellation()
    return next
  }
}

extension Downloads {
  public func use(_ preview: DeparturePreview, landmark: Landmark? = nil, focus: Course? = nil)
    throws -> Personal
  {
    try refresh()
    let next = try preview.applying(
      to: latestPersonal(), areas: areas, board: warnings(), landmark: landmark, focus: focus)
    try savePersonal(next)
    return next
  }
}

extension DeparturePreview {
  public var clearanceSummary: String {
    var labels = [String]()
    if incomplete { labels.append("Detour search incomplete") }
    for (label, check) in [("Outward", out), ("Return", back), ("At limit", limit)] {
      guard let check, !check.path.isEmpty else { continue }
      labels.append(label + " · " + check.clearanceSummary)
    }
    labels.append("Notices incomplete")
    return labels.joined(separator: "\n")
  }
}

extension PassageVersion {
  init(alternative route: BayRoute) {
    stop = route.stop
    out = route.out.path
    back = route.back.path
    turns = route.turns
    timing = route.timing
    width = route.width
    boat = route.boat
  }
}
