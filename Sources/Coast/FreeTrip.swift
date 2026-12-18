import Foundation

enum TripGapCause: String, Codable, Sendable {
  case gps, storage, access, background, unknown

  var label: String {
    switch self {
    case .gps: "GPS lost"
    case .storage: "Storage unavailable"
    case .access: "Location access lost"
    case .background: "Left app"
    case .unknown: "Recording stopped · exact time unknown"
    }
  }
}

public struct GuidedSection: Sendable, Codable {
  public let route: FollowRoute
  public let start: TripFix
  public let estimates: [LegIssue]
  public let originalEditions: [UUID: String]
  public internal(set) var replacements = [[UUID: String]]()
  public var editions: [UUID: String] { replacements.last ?? originalEditions }
  public internal(set) var transitions = [GuidedTurn]()
  public internal(set) var end: Date?
  public internal(set) var lastPosition: TripFix?
  let initialLeg: Int

  public var leg: Int { transitions.last?.leg ?? initialLeg }
  public var passed: Bool { transitions.last?.passed == true }
  public var target: String {
    leg + 2 == route.path.count ? route.destination : "Turn \(leg+1)"
  }
}

public struct GuidedTurn: Sendable, Codable {
  public let leg: Int
  public let fix: TripFix
  public let confirmed, passed: Bool
}

indirect enum TripEvent: Codable {
  case alarms([AlarmEvent], [String: AlarmEpisode], Bool)
  case deviationNM(Double)
  case deviation(Bool)
  case attach(GuidedSection)
  case adopt([UUID: String])
  case detach(TripFix?)
  case turn(GuidedTurn)
  case begin(Date, TripFix, String)
  case sample(TripFix)
  case gap(TripGapCause)
  case restart(Date, TripFix)
  case mark(Date, TripFix?)
  case homeSettings(TripTiming)
  case homeDraft(HomeDraft?)
  case compareDraft(Bool)
  case leaveUnguided
  case arrival(TripFix?)
  case correctArrival
  case leave(Date)
  case sleep(Bool)
  case finish(Date)
}

struct TripEntry: Codable {
  let saved: Date
  let event: TripEvent
  var leavingHomeward: Bool?
  var initialWidth: Double?
  var unresolved: Bool?
  var recoveredTurns: [GuidedTurn]?
  var pendingGap: [TripGapCause] = []
}

public struct TripSegment: Sendable {
  public let start: Date
  public private(set) var samples = [TripFix]()
  public private(set) var motion = TripMotion()

  mutating func add(_ fix: TripFix) {
    samples.append(fix)
    // An on-hand fix is a home marker, never evidence of pre-tap travel.
    if fix.time >= start { motion.append(fix) }
  }

  public var path: ArraySlice<TripFix> {
    samples.drop(while: { $0.time < start })
  }
}

public struct TripGap: Sendable {
  public let start: Date
  fileprivate(set) var causes: [TripGapCause]
  public var reason: String { causes.map(\.label).joined(separator: " · ") }
  public fileprivate(set) var end: Date?
}

public struct TripStay: Sendable {
  public let start: Date
  public let fix: TripFix?
  public fileprivate(set) var left: Date?
  public fileprivate(set) var arrival = false
  fileprivate let moving: Double
}

public struct FreeTrip: Identifiable, Sendable {
  public let id: UUID
  public let start: Date
  public let home: TripFix
  public let zone: String
  public private(set) var chartBounds: Bounds
  public private(set) var saved: Date
  public private(set) var end: Date?
  public private(set) var segments = [TripSegment]()
  public private(set) var gaps = [TripGap]()
  public private(set) var stops = [TripStay]()
  public private(set) var deviationNM = 0.05
  public internal(set) var offCourse = false
  public private(set) var autoLock = false
  public private(set) var homeSettings: TripTiming?
  public private(set) var homeDraft: HomeDraft?
  public private(set) var comparingDraft = false
  public private(set) var unguidedHome = false
  public private(set) var sections = [GuidedSection]()
  public var guidance: GuidedSection? { sections.last?.end == nil ? sections.last : nil }
  public private(set) var alarmEvents = [AlarmEvent]()
  private(set) var alarmEpisodes = [String: AlarmEpisode]()
  private(set) var closurePaused = false
  private(set) var count = 1

  mutating func progress(_ turn: GuidedTurn) throws {
    guard let section = guidance, !section.passed,
      turn.leg == section.leg + (turn.passed ? 0 : 1),
      turn.leg + 1 < section.route.path.count,
      !turn.passed || turn.leg + 2 == section.route.path.count
    else { throw CoastError.invalid }
    sections[sections.count - 1].transitions.append(turn)
  }
  private mutating func closeSection(_ date: Date, _ fix: TripFix?) {
    guard guidance != nil else { return }
    offCourse = false
    sections[sections.count - 1].end = date
    sections[sections.count - 1].lastPosition = fix
  }

  public var last: TripFix { segments.last?.samples.last ?? home }
  public var lastActivity: Date {
    max(segments.last?.start ?? start, last.time, stops.last?.left ?? stops.last?.start ?? start)
  }
  public var openStop: TripStay? { end == nil && stops.last?.left == nil ? stops.last : nil }
  public var reminder: Bool {
    guard let openStop else { return false }
    return moving > openStop.moving && segments.last?.motion.progressing == true && openGap == nil
  }
  public var openGap: TripGap? { gaps.last?.end == nil ? gaps.last : nil }
  public var meters: Double { segments.reduce(0) { $0 + $1.motion.meters } }
  public var moving: Double { segments.reduce(0) { $0 + $1.motion.moving } }
  public func elapsed(at now: Date) -> Double { max(0, (end ?? now).timeIntervalSince(start)) }
  public func missing(at now: Date) -> Double {
    gaps.reduce(0) { $0 + max(0, ($1.end ?? end ?? now).timeIntervalSince($1.start)) }
  }
  public func interrupted(_ stay: TripStay) -> Bool {
    gaps.contains { gap in
      gap.start < (stay.left ?? end ?? .distantFuture)
        && (gap.end ?? end ?? .distantFuture) > stay.start
    }
  }
  init(id: UUID, first: TripEntry) throws {
    guard case .begin(let start, let fix, let zone) = first.event else { throw CoastError.invalid }
    deviationNM = first.initialWidth ?? 0.05
    guard deviationNM.isFinite, deviationNM > 0 else { throw CoastError.invalid }
    self.id = id
    self.start = start
    home = fix
    chartBounds = Bounds(fix.point, fix.point)
    self.zone = zone
    saved = first.saved
    segments.append(TripSegment(start: start))
    segments[0].add(fix)
  }
  mutating func breakTrack(_ reason: TripGapCause) {
    if let gap = openGap {
      if !gap.causes.contains(reason) { gaps[gaps.count - 1].causes.append(reason) }
    } else {
      gaps.append(TripGap(start: max(segments.last?.start ?? start, last.time), causes: [reason]))
    }
  }
  private mutating func extend(to point: Point) {
    chartBounds = Bounds(
      west: min(point.lon, chartBounds.west), south: min(point.lat, chartBounds.south),
      east: max(point.lon, chartBounds.east), north: max(point.lat, chartBounds.north))
  }
  mutating func apply(_ entry: TripEntry) throws {
    guard end == nil else { throw CoastError.invalid }
    for reason in entry.pendingGap { breakTrack(reason) }
    for turn in entry.recoveredTurns ?? [] { try progress(turn) }
    if let unresolved = entry.unresolved { offCourse = unresolved }
    switch entry.event {
    case .alarms(let events, let episodes, let paused):
      alarmEvents += events
      alarmEpisodes = episodes
      closurePaused = paused
    case .deviationNM(let value):
      guard value.isFinite, value > 0 else { throw CoastError.invalid }
      deviationNM = value
    case .deviation(let value): offCourse = value
    case .homeSettings(let settings): homeSettings = settings
    case .homeDraft(let draft):
      homeDraft = draft
      comparingDraft = draft != nil
    case .compareDraft(let selected): comparingDraft = selected
    case .leaveUnguided:
      guard openStop?.arrival == true else { throw CoastError.invalid }
      stops[stops.count - 1].left = entry.saved
      closeSection(entry.saved, last)
      closurePaused = false
      unguidedHome = true
    case .attach(let section):
      if entry.leavingHomeward == true, openStop != nil {
        stops[stops.count - 1].left = entry.saved
      }
      unguidedHome = false
      homeDraft = nil
      comparingDraft = false
      closurePaused = false
      guard section.route.acceptedAt != nil,
        section.leg >= 0, section.leg < section.route.path.count - 1
      else { throw CoastError.invalid }
      closeSection(entry.saved, section.start)
      sections.append(section)
      offCourse = entry.unresolved ?? false
    case .adopt(let bindings):
      guard guidance != nil else { throw CoastError.invalid }
      sections[sections.count - 1].replacements.append(bindings)
    case .detach(let position):
      closurePaused = false
      closeSection(entry.saved, position)
    case .turn(let turn): try progress(turn)
    case .begin: throw CoastError.invalid
    case .gap(let reason): breakTrack(reason)
    case .restart(let date, let fix):
      guard openGap != nil else { throw CoastError.invalid }
      gaps[gaps.count - 1].end = date
      segments.append(TripSegment(start: date))
      extend(to: fix.point)
      segments[segments.count - 1].add(fix)
    case .sample(let fix):
      guard openGap == nil, fix.time > last.time else { throw CoastError.invalid }
      extend(to: fix.point)
      segments[segments.count - 1].add(fix)
    case .mark(let date, let fix):
      guard openStop == nil else { throw CoastError.invalid }
      stops.append(TripStay(start: date, fix: fix, moving: moving))
    case .arrival(let fix):
      guard openStop?.arrival != true, guidance?.route.direction == .out else {
        throw CoastError.invalid
      }
      if openStop == nil {
        stops.append(TripStay(start: entry.saved, fix: fix, moving: moving))
      }
      stops[stops.count - 1].arrival = true
    case .correctArrival:
      guard openStop?.arrival == true else { throw CoastError.invalid }
      stops[stops.count - 1].arrival = false
    case .leave(let date):
      guard openStop != nil else { throw CoastError.invalid }
      stops[stops.count - 1].left = date
    case .sleep(let value): autoLock = value
    case .finish(let date):
      homeDraft = nil
      comparingDraft = false
      closeSection(date, last)
      if openGap != nil { gaps[gaps.count - 1].end = date }
      end = date
    }
    saved = entry.saved
    count += 1
  }
}
