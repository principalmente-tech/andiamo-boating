import Foundation

public enum TripAccess: Sendable {
  case precise, unknown, reduced, denied, disabled
  var problem: String? {
    switch self {
    case .precise, .unknown: nil
    case .reduced: "Turn on Precise Location in Settings."
    case .disabled: "Turn on Location Services in Settings."
    case .denied: "Allow location while using Andiamo in Settings."
    }
  }
}

public indirect enum TripInput: Sendable {
  case detour(DetourAnchor, FollowRoute)
  case deviationNM(Double)
  case defaultDeviationNM(Double)
  case muteDeviation(Bool)
  case muteAlarm(AlarmClass, Bool)
  case continueLeg
  case mob(UUID, String)
  case selectMOB(UUID)
  case collapseMOB, openMOB, retryMOB
  case proposeClear(UUID)
  case proposeDeleteMOB(UUID)
  case confirmMOB(UUID)
  case cancelMOB
  case start(TripAccess)
  case locate(TripAccess)
  case permission(TripAccess)
  case foreground(TripAccess)
  case fix(Int, TripFix)
  case tick, suspend, cancel
  case resume(TripAccess)
  case retry
  case check(Bool)
  case homeSettings(Double?, String, Date?)
  case homeDraft(HomeDraft)
  case compareDraft(Bool)
  case discardHome, leaveUnguided, reviewHome, cancelHome
  case followHome(UUID, Set<String>)
  case mark, leave, confirmArrival, correctArrival
  case autoLock(Bool)
  case proposeFinish
  case proposeDelete(UUID)
  case confirm
  case evidence([Snapshot])
  case navigation(Personal, [SavedArea], WarningBoard)
  case follow(FollowRoute, TripAccess)
  case reviewBoat(FollowRoute)
  case reviewGuidance
  case tripSpeed(Double, String)
  case acceptFollow(UUID, Set<String>, Bool)
  case cancelFollow, stopFollowing, confirmTurn, retainLeg
}

public enum TripStatus: String, Sendable, CaseIterable {
  case idle = "Start free trip"
  case locating = "Locating"
  case waiting = "Waiting for GPS"
  case recording = "Recording"
  case frozen = "GPS gap"
  case interrupted = "Interrupted"
  case paused = "Recording paused"
  case unavailable = "History unavailable"

  public var symbol: String {
    switch self {
    case .idle: "play.fill"
    case .locating: "location"
    case .waiting: "hourglass"
    case .recording: "record.circle.fill"
    case .frozen: "location.slash"
    case .interrupted: "pause.circle"
    case .paused: "externaldrive.badge.exclamationmark"
    case .unavailable: "exclamationmark.triangle"
    }
  }
}

public enum TripConfirmation: Equatable, Sendable {
  case finish, detach
  case delete(UUID)
}

// Debug replay nests many snapshots on small Apple worker stacks. Indirection keeps
// the value semantics of each snapshot, including writes through optional chaining.
@propertyWrapper
public enum TripValue<Value: Sendable>: Sendable {
  case empty
  indirect case stored(Value)
  public init() { self = .empty }
  public var wrappedValue: Value? {
    get {
      if case .stored(let value) = self { return value }
      return nil
    }
    set { self = newValue.map(Self.stored) ?? .empty }
  }
}

public struct TripView: Sendable {
  public fileprivate(set) var muted = Set<AlarmClass>()
  public fileprivate(set) var alarms = [TripAlarm]()
  public fileprivate(set) var laterAlarms = [TripAlarm]()
  public fileprivate(set) var alarmCue: String?
  public fileprivate(set) var canContinueLeg = false
  public fileprivate(set) var returnBlocked = false
  public var alarmLeg: Int { (active?.guidance?.leg ?? 0) + 1 }
  public fileprivate(set) var canDetour = false
  public fileprivate(set) var displacement: Double?
  public fileprivate(set) var recoveryMasked = false
  public fileprivate(set) var deviationNote: String?
  public fileprivate(set) var deviationAlarm = false
  public fileprivate(set) var deviationMuted = false
  public fileprivate(set) var defaultDeviationNM = 0.05
  @TripValue public fileprivate(set) var offer: FollowOffer?
  @TripValue public fileprivate(set) var underway: Underway?
  @TripValue public fileprivate(set) var stay: Stay?
  @TripValue public fileprivate(set) var homeReview: HomeReview?
  @TripValue public fileprivate(set) var helm: HelmReadings?
  public fileprivate(set) var guidanceHold, upcoming: String?
  public fileprivate(set) var recoveryCount = 0
  public fileprivate(set) var turnQuestion = false
  public fileprivate(set) var canConfirmTurn = false
  public fileprivate(set) var liveIssues = [LegIssue]()
  var incident = MOBState()
  var attempt: UUID?
  @TripValue public fileprivate(set) var active: FreeTrip?
  public fileprivate(set) var history = [FreeTrip]()
  public fileprivate(set) var now = Date()
  public fileprivate(set) var status = TripStatus.idle
  public fileprivate(set) var needsSettings = false
  public fileprivate(set) var message: String?
  public fileprivate(set) var live: TripFix?
  public fileprivate(set) var center: Point?
  public fileprivate(set) var ticket = 0
  public fileprivate(set) var listening = false
  public fileprivate(set) var prompt = false
  @TripValue public fileprivate(set) var waitingRoute: FollowRoute?
  public fileprivate(set) var checkArea = false
  public fileprivate(set) var neverStarted = false
  public fileprivate(set) var interrupted = false
  public fileprivate(set) var confirmation: TripConfirmation?
  public fileprivate(set) var announcement: String?
  public fileprivate(set) var completed: UUID?
  public var keepAwake: Bool {
    active?.autoLock == false && !interrupted && status != .unavailable
  }
  public var proposedEnd: Date {
    guard let active else { return now }
    return interrupted ? active.lastActivity : max(active.lastActivity, now)
  }
  public var canConfirmArrival: Bool {
    (status == .recording || status == .frozen) && active?.guidance?.route.direction == .out
      && active?.openStop?.arrival != true
  }
  public var canResume: Bool { status == .interrupted && live != nil }
  public init() {}
}

/// Confined to the consumer of the native event stream. Every action carries
/// the clock reading at input, independent of SQLite or main queue latency.
public final class FreeTripCoordinator {
  private let storage: any TripStorage
  private var state = TripView()
  private var access = TripAccess.unknown
  private var foreground = true
  private var visible = true
  private var failed = false
  private var pending: Date?
  private var previous: TripFix?
  private var evidence = [Snapshot]()
  private var unsavedGap = [TripGapCause]()
  private var recoveringWrite = false
  private var transition: String?
  private var homeGeneration = UUID()
  private var nav = Navigation()
  private var watch = AlarmWatch()
  private var unsavedEvents = [AlarmEvent]()
  private var pausedByClosure = false
  private var facts = [TripAlarm]()
  private var trusted: Bool {
    !state.interrupted && !nav.recovering && !state.turnQuestion && state.active?.openStop == nil
  }

  public init(
    storage: any TripStorage, pendingStart: Bool = false, defaultDeviationNM: Double = 0.05,
    deviationMuted: Bool = false, muted: Set<AlarmClass> = []
  ) {
    self.storage = storage
    state.muted = muted
    if deviationMuted { state.muted.insert(.deviation) }
    state.deviationMuted = state.muted.contains(.deviation)
    if defaultDeviationNM.isFinite && defaultDeviationNM > 0 {
      state.defaultDeviationNM = defaultDeviationNM
    }
    load()
    state.neverStarted = pendingStart && state.active == nil
  }

  private func load() {
    do {
      // A damaged track must not hide a separately committed reference.
      if state.marks.isEmpty && state.unsavedMOB.isEmpty { try state.incident.load(storage) }
      var active: FreeTrip?
      var history = [FreeTrip]()
      for (id, rows) in try storage.readTrips() {
        guard let first = rows.first else { throw CoastError.invalid }
        let decoder = JSONDecoder()
        var trip = try FreeTrip(id: id, first: decoder.decode(TripEntry.self, from: first))
        for row in rows.dropFirst() { try trip.apply(decoder.decode(TripEntry.self, from: row)) }
        if trip.end != nil {
          history.append(trip)
        } else {
          guard active == nil else { throw CoastError.invalid }
          active = trip
        }
      }
      state.history = history.sorted { $0.start > $1.start }
      state.active = active
      state.status = .idle
      if let active {
        watch.episodes = active.alarmEpisodes
        watch.interrupt()
        pausedByClosure = active.closurePaused
        if active.guidance != nil { resetObservations() }
        previous = active.last
        state.interrupted = true
        if let gap = active.openGap,
          gap.causes.contains(.background) || gap.causes.contains(.access)
        {
          state.status = .interrupted
        } else {
          state.active?.breakTrack(.unknown)
          unsavedGap = state.active?.openGap?.causes ?? []
        }
      }
    } catch { state.status = .unavailable }
  }

  private func listen(_ value: Bool, renew: Bool = false) {
    if state.listening != value || renew { state.ticket += 1 }
    state.listening = value
  }

  private func valid(_ fix: TripFix, after: TripFix? = nil) -> Bool {
    guard fix.reliable(at: state.now, precise: access == .precise, after: after) else {
      return false
    }
    let scale = cos(fix.point.lat * .pi / 180) * 110_000
    // Unverified positioning masks still tighten fix acceptance. A verified
    // mapped obstacle is evidence for contact, not a reason to discard GPS.
    for chart in evidence where chart.downloaded == nil && chart.hasDetail(at: fix.point) {
      for obstacle in chart.features
      where obstacle.restrictive || ["land", "turn", "corridor"].contains(obstacle.kind) {
        if obstacle.distance(to: fix.point) * scale <= fix.error { return false }
      }
    }
    return true
  }

  @discardableResult private func commit(
    _ event: TripEvent, finished: Bool = false, retainingAlert: Bool = false,
    leavingHomeward: Bool = false
  ) -> Bool {
    var entry = TripEntry(saved: state.now, event: event, pendingGap: unsavedGap)
    if leavingHomeward { entry.leavingHomeward = true }
    if case .begin = event { entry.initialWidth = state.defaultDeviationNM }
    if case .attach = event {
      entry.unresolved = retainingAlert && state.active?.offCourse == true
    } else if failed {
      entry.unresolved = state.active?.offCourse
    }
    if !nav.unsaved.isEmpty { entry.recoveredTurns = nav.unsaved }
    // Only a committed home gives the attempt a matching trip.
    let id = state.active?.id ?? state.attempt ?? UUID()
    do {
      let data = try JSONEncoder().encode(entry)
      let old = state.active?.guidance
      var binding: [UUID: String]?
      var plan: UUID?
      switch event {
      case .attach(let section):
        if !section.editions.isEmpty || old?.editions.isEmpty == false {
          binding = section.editions
          plan = section.route.planID
        }
      case .adopt(let bindings):
        binding = bindings
        plan = old?.route.planID
      case .detach, .finish, .leaveUnguided:
        if old?.editions.isEmpty == false { binding = [:] }
      default: break
      }
      let count = state.active?.count ?? 0
      if let binding {
        try storage.appendBound(
          data, to: id, expectedCount: count, finished: finished, editions: binding, plan: plan)
      } else {
        try storage.append(data, to: id, expectedCount: count, finished: finished)
      }
      // In-memory progress already includes turns taken while storage was down.
      entry.recoveredTurns = nil
      nav.unsaved = []
      if state.active == nil {
        state.active = try FreeTrip(id: id, first: entry)
      } else {
        try state.active?.apply(entry)
      }
      unsavedGap = []
      return true
    } catch {
      state.confirmation = nil
      if state.active == nil {
        state.neverStarted = true
        state.message = "Couldn’t save home. Free space and start again."
        state.status = .idle
        listen(false)
      } else {
        failed = true
        state.active?.breakTrack(.storage)
        unsavedGap = state.active?.openGap?.causes ?? []
      }
      return false
    }
  }

  private func setOffCourse(_ value: Bool) {
    guard let trip = state.active, trip.offCourse != value else { return }
    if failed || !commit(.deviation(value)) { state.active?.offCourse = value }
    state.deviationAlarm = value && !state.deviationMuted && !state.mobExpanded && foreground
  }

  private func interrupt(_ reason: TripGapCause) {
    listen(false)
    if nav.pending != nil { state.message = nil }
    nav.pending = nil
    state.offer = nil
    resetObservations()
    state.live = nil
    state.confirmation = nil
    if pending != nil {
      state.neverStarted = state.status == .waiting
      pending = nil
      state.status = .idle
    }
    guard state.active != nil, !state.interrupted else { return }
    state.interrupted = true
    if failed {
      state.active?.breakTrack(reason)
      unsavedGap = state.active?.openGap?.causes ?? []
    } else {
      commit(.gap(reason))
    }
  }

  private func permission(_ value: TripAccess) {
    access = value
    guard foreground else { return }
    if access != .precise {
      state.incident.confirmation = nil
      state.live = nil
      if state.active != nil || pending != nil || state.needsSettings {
        state.message = value.problem
        state.needsSettings = value.problem != nil
      }
      if state.active != nil { interrupt(.access) }
      if pending != nil && value != .unknown {
        pending = nil
        state.status = .idle
        listen(false)
      }

    } else {
      if state.needsSettings {
        state.message = nil
        state.needsSettings = false
      }
      if state.interrupted { listen(visible || state.mobExpanded) }
      if pending != nil { state.listening = true }
    }
  }

  private func accept(_ fix: TripFix) {
    state.live = fix
    previous = fix
    if pending != nil {
      pending = nil
      if state.status == .locating {
        state.center = fix.point
        listen(false)
        state.status = .idle
      } else if commit(.begin(state.now, fix, TimeZone.current.identifier)) {
        state.center = fix.point
        state.neverStarted = false
        listen(true)
      }
    } else if !state.interrupted && !failed, let active = state.active {
      if let gap = active.openGap {
        let date = recoveringWrite ? state.now : max(fix.time, gap.start)
        if commit(.restart(date, fix)) { recoveringWrite = false }
      } else {
        commit(.sample(fix))
      }
    }
  }

  private func expire(recheckEvidence: Bool = false) {
    if let live = state.live,
      !live.reliable(at: state.now, precise: access == .precise)
        || (recheckEvidence && !valid(live))
    {
      state.live = nil
      if state.active?.guidance != nil { resetObservations() }
      if let active = state.active, active.openGap == nil, !failed {
        commit(.gap(.gps))
      }
    }
    if let pending, state.status == .locating, state.now.timeIntervalSince(pending) >= 30 {
      self.pending = nil
      listen(false)
      state.status = .idle
      state.message = "No reliable fix. Move into open sky and try Locate again."
    }
  }

  public func send(_ input: TripInput, at now: Date) -> TripView {
    let previousTrip = state.active?.id
    let previousStop = state.active?.openStop?.start
    let previousSections = state.active?.sections.count
    let monitoring = foreground && !state.interrupted && state.active != nil
    let unresolved = state.active?.offCourse == true
    state.deviationAlarm = false
    state.now = now
    nav.board = nav.board.advanced(to: now)
    state.alarmCue = nil
    var resumeLeg = false
    var confirmTurn = false
    state.prompt = false
    state.checkArea = false
    state.center = nil
    state.completed = nil
    state.incident.announcement = nil
    // An incident never writes to the track, even at silent GPS expiry.
    switch input {
    case .mob, .selectMOB, .collapseMOB, .openMOB, .retryMOB, .proposeClear, .proposeDeleteMOB,
      .confirmMOB, .cancelMOB:
      break
    default: expire()
    }
    switch input {
    case .muteDeviation(let muted): mute(.deviation, muted)
    case .muteAlarm(let category, let muted): mute(category, muted)
    case .continueLeg:
      resumeLeg = state.canContinueLeg
    case .defaultDeviationNM(let value):
      if value.isFinite && value > 0 { state.defaultDeviationNM = value }
    case .deviationNM(let value):
      guard value.isFinite, value > 0 else {
        state.message = "Enter a positive distance in NM."
        break
      }
      guard !failed, let trip = state.active else { break }
      state.message = nil
      if value != trip.deviationNM && commit(.deviationNM(value)) { resetDeviationTiming() }
    case .mob(let id, let zone):
      resetHome()
      guard foreground, state.canMOB,
        let owner = state.active?.id ?? state.attempt ?? state.selectedMOB?.owner
          ?? state.unsavedMOB.first?.owner,
        !state.marks.contains(where: { $0.id == id }),
        !state.unsavedMOB.contains(where: { $0.id == id })
      else { break }
      state.confirmation = nil
      state.incident.confirmation = nil
      var fix = state.active == nil ? nil : previous
      // A mark may preserve a newer foreground check than the last recorded
      // sample. It can supply last-known evidence, never a live or track fix.
      if state.live == nil, let last = fix,
        let saved = state.marks.last(where: { $0.owner == owner && $0.fix != nil })?.fix,
        saved.time > last.time
      {
        fix = saved
      }
      let reliable = fix != nil && state.live == fix && state.live.map { valid($0) } == true
      let mark = MOBMark(
        id: id, owner: owner, number: state.incident.book.next + state.unsavedMOB.count,
        time: now, zone: zone, fix: fix, reliable: reliable)
      state.incident.pending.append(mark)
      state.incident.flush(at: now, storage: storage)
    case .tick, .retryMOB:
      if foreground && !state.unsavedMOB.isEmpty {
        if case .tick = input, now < state.incident.retryAt { break }
        state.incident.flush(at: now, storage: storage)
      }
    case .selectMOB(let id):
      if foreground { state.incident.select(id, storage: storage) }
    case .openMOB:
      state.confirmation = nil
      state.incident.confirmation = nil
      state.incident.expanded = state.selectedMOB != nil
      if foreground && state.interrupted && state.mobExpanded && access == .precise { listen(true) }
    case .collapseMOB:
      state.incident.confirmation = nil
      state.incident.expanded = false
      if state.interrupted && !visible {
        listen(false)
        state.live = nil
      }
    case .proposeClear(let id):
      if foreground && state.mobExpanded && state.selectedMOB?.id == id {
        state.incident.confirmation = id
      }
    case .proposeDeleteMOB(let id):
      if foreground && state.standaloneHistory.contains(where: { $0.id == id }) {
        state.incident.confirmation = id
      }
    case .confirmMOB(let id):
      if foreground { state.incident.confirm(id, at: now, storage: storage) }
    case .cancelMOB:
      state.incident.confirmation = nil
    case .navigation(let book, let areas, let board):
      if !board.sameNavigation(as: nav.board) || nav.areas.map(\.chart) != areas.map(\.chart) {
        homeGeneration = UUID()
      }
      nav.book = book
      nav.board = board.advanced(to: now)
      nav.areas = areas
    case .detour(let anchor, let route):
      guard state.canDetour, anchor == state.active.flatMap(DetourAnchor.init),
        route.requiresReview, route.acceptedAt == nil
      else {
        state.message = "Out of date · Check the active leg again."
        break
      }
      review(route, detour: anchor)
    case .reviewBoat(let route):
      if route.requiresReview { review(route) }
    case .reviewGuidance:
      if let section = state.active?.guidance { review(section.route, updating: true) }
    case .tripSpeed(let speed, let zone):
      if let route = state.active?.guidance?.route.speed(speed, zone: zone) {
        review(route, updating: true)
      } else {
        state.message = "Choose a positive speed and home clock."
      }
    case .acceptFollow(let id, let estimates, let outward):
      if let offer = state.offer, offer.id == id, !offer.outdated {
        review(
          offer.check.route, updating: offer.updating, expected: offer, estimates: estimates,
          outwardOnly: outward, detour: offer.detour)
      }
    case .cancelFollow:
      nav.pending = nil
      state.offer = nil
      state.message = nil
    case .stopFollowing:
      if state.active?.guidance != nil && state.active?.openStop?.arrival != true && !failed {
        state.confirmation = .detach
      }
    case .confirmTurn: confirmTurn = state.canConfirmTurn
    case .retainLeg:
      state.turnQuestion = false
      nav.tracker = TurnTracker()
    case .evidence(let charts):
      evidence = charts
      expire(recheckEvidence: true)
    case .foreground(let value):
      foreground = true
      state.incident.confirmation = nil
      state.incident.expanded = state.selectedMOB != nil
      permission(value)
    case .suspend:
      state.incident.confirmation = nil
      foreground = false
      watch.interrupt()
      interrupt(.background)
    case .permission(let value): permission(value)
    case .locate(let value), .start(let value), .follow(_, let value):
      if case .follow(let route, _) = input, state.active != nil {
        guard route.planID != nil, route.acceptedAt == nil, !route.requiresReview else { break }
        state.checkArea = true
        if state.live == nil, !state.interrupted, !failed, state.active?.openStop == nil {
          nav.pending = route
          state.message = "Waiting for GPS · Follow " + route.name
          break
        }
        review(route)
        break
      }
      guard foreground, pending == nil, state.active == nil, state.status != .unavailable else {
        break
      }
      permission(value)
      guard value.problem == nil else {
        state.needsSettings = true
        state.message = value.problem
        break
      }
      state.message = nil
      if case .follow(let route, _) = input {
        guard route.planID != nil, route.acceptedAt == nil, !route.requiresReview,
          route.current(in: nav.book)
        else {
          state.message = "Reopen the reviewed passage."
          break
        }
        nav.pending = route
      }
      if case .locate = input {
        state.status = .locating
      } else {
        state.attempt = UUID()
        state.status = .waiting
        state.checkArea = true
        state.neverStarted = false
      }
      pending = now
      listen(value == .precise, renew: true)
      state.prompt = value == .unknown
      if let live = state.live, valid(live) { accept(live) }
    case .fix(let ticket, let fix):
      guard foreground, ticket == state.ticket, state.listening else { break }
      guard valid(fix, after: previous) else {
        if fix.time > (previous?.time ?? .distantPast) {
          resetDeviationTiming()
          nav.tracker = TurnTracker()
        }
        if nav.recovering && fix.time > (previous?.time ?? .distantPast) { state.recoveryCount = 0 }
        break
      }
      accept(fix)
    case .cancel:
      state.confirmation = nil
      if pending != nil {
        pending = nil
        state.status = .idle
        listen(false)
      }
    case .check(let display):
      visible = display
      if state.interrupted {
        listen((display || state.mobExpanded) && foreground && access == .precise)
        if !state.listening { state.live = nil }
      }
    case .resume(let value):
      guard foreground, state.interrupted, !failed else { break }
      permission(value)
      guard let live = state.live, valid(live), commit(.restart(now, live)) else { break }
      state.interrupted = false
      recoveringWrite = false
      listen(true, renew: true)
      state.center = live.point
    case .retry:
      if state.status == .unavailable {
        load()
        permission(access)
      } else if failed && commit(.gap(.storage)) {
        failed = false
        recoveringWrite = true
        if !state.interrupted, let live = state.live, let last = state.active?.last,
          live.time > last.time
        {
          accept(live)
        }
      }
    case .autoLock(let value):
      if state.active != nil && !failed { commit(.sleep(value)) }
    case .homeSettings(let speed, let zone, let deadline):
      guard let stay = state.stay, canEditHome,
        speed.map({ $0.isFinite && $0 > 0 }) ?? true,
        !stay.fixedZone || zone == stay.timing.homeZone,
        TimeZone(identifier: zone) != nil
      else { break }
      let timing = TripTiming(
        homeZone: zone, departure: nil, knots: speed ?? stay.timing.knots,
        deadline: stay.timing.deadline ?? deadline)
      if commit(.homeSettings(timing)) { resetHome() }
    case .homeDraft(let draft):
      guard canEditHome, state.stay != nil, draft.generation == homeGeneration,
        let fix = state.currentBoat,
        TurnTracker.matches(path: draft.route.path, fix: fix),
        nav.clear(fix, on: draft.route, using: nav.areas),
        let checked = try? FollowCheck(
          route: draft.route, at: draft.departure, areas: nav.areas, board: nav.board),
        checked.active.canReview
      else {
        state.message = "Position or checks changed · Update Plan home"
        break
      }
      if commit(.homeDraft(draft)) {
        state.message = nil
        resetHome()
      }
    case .compareDraft(let selected):
      guard canEditHome, state.active?.homeDraft != nil else { break }
      if commit(.compareDraft(selected)) { resetHome() }
    case .discardHome:
      guard canEditHome, state.active?.homeDraft != nil else { break }
      if commit(.homeDraft(nil)) { resetHome() }
    case .leaveUnguided:
      guard canEditHome, state.active?.openStop?.arrival == true else { break }
      if commit(.leaveUnguided) {
        resetHome()
        pausedByClosure = false
        state.offer = nil
        resetObservations()
      }
    case .reviewHome:
      if let check = homeCheck(), state.stay?.matched == true, state.stay?.legacy == false {
        state.homeReview = HomeReview(check: check)
        state.message = nil
      } else {
        state.message = "Update Plan home from a fresh position."
      }
    case .cancelHome: resetHome()
    case .followHome(let id, let estimates):
      guard let expected = state.homeReview, id == expected.id,
        let check = homeCheck(), expected.check.sameEvidence(as: check),
        let fix = state.currentBoat,
        let route = check.accepted(reviewed: true, estimates: estimates)
      else { break }
      let section = GuidedSection(
        route: route, start: fix, estimates: check.active.issues.filter(\.isEstimate),
        originalEditions: nav.editions(check), initialLeg: 0)
      guard commit(.attach(section), leavingHomeward: true) else { break }
      resetHome()
      state.offer = nil
      pausedByClosure = false
      resetDeviationTiming()
      nav.tracker = TurnTracker()
      nav.lastObservation = fix.time
      nav.recovering = false
      state.turnQuestion = false
      state.recoveryCount = 0
    case .confirmArrival:
      guard state.canConfirmArrival, foreground, !failed, !state.interrupted else { break }
      if commit(.arrival(state.active?.openStop == nil ? state.currentBoat : nil)) {
        resetHome()
        state.offer = nil
        state.confirmation = nil
        nav.pending = nil
      }
    case .correctArrival:
      guard state.active?.openStop?.arrival == true, foreground, !failed, !state.interrupted else {
        break
      }
      if commit(.correctArrival) { resetHome() }
    case .mark:
      nav.pending = nil
      state.offer = nil
      if let active = state.active, active.openStop == nil, !failed, !state.interrupted {
        commit(.mark(now, state.live))
      }
    case .leave:
      if let active = state.active, active.openStop?.arrival == false, !failed, !state.interrupted {
        if let section = active.guidance,
          state.live.map({
            TurnTracker.consistent(
              path: section.route.path, leg: section.leg, fix: $0, deviationNM: active.deviationNM)
          }) != true
        {
          resetObservations()
        }
        commit(.leave(now))
      }
    case .proposeFinish:
      if state.active != nil && !failed && state.blockingMarks.isEmpty {
        state.confirmation = .finish
      }
    case .proposeDelete(let id):
      if state.history.contains(where: { $0.id == id }) { state.confirmation = .delete(id) }
    case .confirm:
      confirm()
    }
    if let route = nav.pending, state.active != nil, state.live != nil {
      nav.pending = nil
      review(route)
    }
    if state.active == nil && pending == nil { nav.pending = nil }
    state.waitingRoute = nav.pending
    let selected = state.active?.guidance?.leg
    let before = trusted
    sweep()
    guide(confirm: confirmTurn, resumeLeg: resumeLeg)
    if selected != state.active?.guidance?.leg || before != trusted {
      sweep()
      guide()
    }
    publishAlarms(
      lostAccess: monitoring && state.interrupted && foreground && access.problem != nil)
    if let offer = state.offer, offer.detour != nil, let fix = state.currentBoat {
      let updated = try? nav.check(
        offer.check.route, fix: fix, leg: 0, progress: true, maps: nav.areas)
      if updated?.sameEvidence(as: offer.check) != true { state.offer?.outdated = true }
    }
    if let offer = state.offer, let anchor = offer.detour {
      if anchor != state.active.flatMap(DetourAnchor.init) || !state.canDetour || failed
        || state.currentBoat.map({
          TurnTracker.matches(path: offer.check.route.path, fix: $0, moving: true)
        }) != true
      {
        state.offer?.outdated = true
      }
    }
    if let active = state.active {
      state.status =
        failed
        ? .paused : state.interrupted ? .interrupted : active.openGap == nil ? .recording : .frozen
    }
    if state.active?.id != previousTrip || state.active?.openStop?.start != previousStop
      || !canEditHome || state.active?.sections.count != previousSections
    {
      resetHome()
    }
    state.stay = state.active.flatMap {
      Stay(
        trip: $0, fix: canEditHome ? state.currentBoat : nil, areas: nav.areas, board: nav.board,
        generation: homeGeneration)
    }
    if let review = state.homeReview {
      if let fresh = homeCheck() {
        if fresh.sameEvidence(as: review.check) {
          state.homeReview = HomeReview(id: review.id, check: fresh)
        } else {
          state.homeReview = HomeReview(check: fresh)
          state.message = "Checks changed · Review again."
        }
      } else {
        resetHome()
        state.message = "Position changed · Update Plan home"
      }
    }
    if state.status != .waiting {
      if state.attempt != nil && state.active == nil {
        state.neverStarted = true
      }
      state.attempt = nil
    }
    var label =
      state.completed != nil
      ? "Trip saved"
      : state.message ?? (state.neverStarted ? "Recording never began" : state.status.rawValue)
    if let section = state.active?.guidance {
      // Only the episode edge announces deviation. A return from a GPS
      // hold or Resume may change the status label during the same episode.
      let hold = state.guidanceHold == "Off course" ? nil : state.guidanceHold
      label += " · " + (hold ?? (section.passed ? "Passed" : section.target))
      if let upcoming = state.upcoming, state.laterAlarms.isEmpty { label += " · " + upcoming }
    }
    if let stay = state.stay { label += " · " + stay.headline }
    if unresolved && state.active?.offCourse == false && state.active?.guidance != nil {
      state.announcement = "Deviation ended · " + label
    } else {
      state.announcement = transition == label ? nil : label
    }
    if !state.alarms.isEmpty || state.alarmCue != nil
      || unresolved && state.muted.contains(.deviation) || state.canContinueLeg
    {
      state.announcement = nil
    }
    transition = label
    return state
  }

  private var canEditHome: Bool {
    foreground && !failed && !state.interrupted && state.confirmation == nil && !state.mobExpanded
      && state.unsavedMOB.isEmpty && state.active != nil
  }

  private func resetHome() {
    homeGeneration = UUID()
    state.homeReview = nil
  }

  private func homeCheck() -> FollowCheck? {
    guard canEditHome, let route = state.stay?.route, let fix = state.currentBoat,
      TurnTracker.matches(path: route.path, fix: fix, moving: state.homeReview != nil),
      nav.clear(fix, on: route, using: nav.areas)
    else { return nil }
    return try? nav.check(route, fix: fix, leg: 0, progress: true, maps: nav.areas)
  }

  private func confirm() {
    defer { state.confirmation = nil }
    switch state.confirmation {
    case .delete(let id):
      guard let trip = state.history.first(where: { $0.id == id }) else { return }
      do {
        try state.incident.remove(trip, storage: storage)
        state.history.removeAll { $0.id == id }
        state.message = nil
      } catch { state.message = "Couldn’t delete trip. Try again." }
    case .detach:
      if !failed, state.active?.guidance != nil, commit(.detach(state.currentBoat ?? previous)) {
        state.offer = nil
        state.message = nil
        nav.recovering = false
        pausedByClosure = false
      }
    case .finish:
      guard !failed, state.blockingMarks.isEmpty,
        commit(.finish(state.proposedEnd), finished: true), let trip = state.active
      else { return }
      state.offer = nil
      nav = Navigation(book: nav.book, board: nav.board, areas: nav.areas)
      state.completed = trip.id
      state.history.insert(trip, at: 0)
      state.active = nil
      previous = nil
      state.live = nil
      state.interrupted = false
      state.status = .idle
      state.needsSettings = false
      recoveringWrite = false
      state.message = nil
      listen(false)
    case nil: break
    }
  }
}

public enum TripControl: String, Sendable {
  case start = "Start free trip"
  case locate = "Locate"
  case mark = "Mark stop"
  case leave = "Leave"
  case finish = "Finish and save"
  case retry = "Retry"
  case resume = "Resume"
  case cancel = "Cancel"
  case confirm = "Confirm"

  public static let criticalSize = 56.0, normalSize = 44.0, spacing = 8.0
  public static let statusPriority = 2.0, actionPriority = 1.0
}

extension TripView {
  public var controls: [TripControl] {
    if confirmation != nil { return [.cancel, .confirm] }
    switch status {
    case .idle: return [.start, .locate]
    case .waiting, .locating: return [.cancel]
    case .recording, .frozen:
      if active?.openStop?.arrival == true { return [.finish] }
      return [active?.openStop == nil ? .mark : .leave, .finish]
    case .interrupted: return [.resume, .finish]
    case .unavailable, .paused: return [.retry]
    }
  }
}

public struct DetourAnchor: Sendable, Equatable {
  private let id: UUID
  private let revision: Int
  public let leg: Int
  private let passed: Bool

  public init?(_ trip: FreeTrip) {
    guard let section = trip.guidance else { return nil }
    id = trip.id
    revision = trip.sections.count
    leg = section.leg
    passed = section.passed
  }
}

public struct FollowOffer: Sendable, Identifiable {
  public let id = UUID()
  public let check: FollowCheck
  public let detour: DetourAnchor?
  public fileprivate(set) var outdated = false
  public let mismatch: Bool
  public let updating: Bool
  let leg: Int
}

private struct Navigation {
  var book = Personal()
  var board = WarningBoard()
  var areas = [SavedArea]()
  var pending: FollowRoute?
  var timer = DeviationTimer()
  var returningOutside = false
  var outsideReady = false
  var tracker = TurnTracker()
  var lastObservation: Date?
  var recovering = false
  var unsaved = [GuidedTurn]()
  var liveCheck: FollowCheck?
  var boatClear = false

  func clear(_ fix: TripFix, on route: FollowRoute, using maps: [SavedArea]) -> Bool {
    do {
      let width = try PassageWidth(
        beam: route.width.beam, extra: (route.width.extra ?? 0) + fix.error)
      try LegContext(
        areas: maps, notices: board.passageNotices.filter { $0.start <= board.now }, now: board.now,
        width: width, boat: route.boat
      ).checkWater(fix.point, at: board.now)
      return true
    } catch { return false }
  }

  func check(
    _ route: FollowRoute, fix: TripFix, leg: Int, progress: Bool, maps: [SavedArea],
    confirmed: Double? = nil
  ) throws
    -> FollowCheck
  {
    var departure = board.now
    if progress, let speed = route.knots, speed > 0 {
      let path = route.path
      let distance = (0...leg).reduce(0.0) { total, i in
        guard let line = Geodesic(path[i], path[i + 1]) else { return total }
        return total + (i == leg ? line.project(fix.point).along : line.meters)
      }
      departure -= distance / 1852 / speed * 3600
    }
    return try FollowCheck(
      route: route, at: departure, areas: maps, board: board,
      progress: confirmed.map { (leg + 1, $0) })
  }

  func editions(_ check: FollowCheck) -> [UUID: String] {
    var result = [UUID: String]()
    let required = check.active.areaIDs.union(check.back?.areaIDs ?? [])
    for area in areas where required.contains(area.id) {
      result[area.id] = area.edition
    }
    return result
  }

  // A damaged replacement must not evict an intact reviewed copy. Keep
  // restrictive additions from the latest edition even during fallback.
  func fallback(_ section: GuidedSection) -> [SavedArea]? {
    var changed = false
    let maps = areas.map { area -> SavedArea in
      guard let key = section.editions[area.id], area.guidedEdition == key,
        let pin = area.guidedChart, pin.current(board.now)
      else { return area }
      changed = true
      var chart = pin
      let known = Set(chart.features)
      chart.features += area.chart.features.filter {
        $0.restrictive && !known.contains($0)
      }
      return SavedArea(id: area.id, name: area.name, chart: chart)
    }
    return changed ? maps : nil
  }
}

extension FreeTripCoordinator {
  private func resetDeviationTiming() {
    nav.timer = DeviationTimer()
    nav.outsideReady = false
    nav.returningOutside = false
    if nav.recovering { state.recoveryCount = 0 }
  }

  private func resetObservations() {
    resetDeviationTiming()
    nav.recovering = true
    nav.tracker = TurnTracker()
    nav.boatClear = false
    state.recoveryCount = 0
    state.canConfirmTurn = false
  }

  private func review(
    _ route: FollowRoute, updating: Bool = false,
    expected: FollowOffer? = nil, estimates: Set<String> = [], outwardOnly: Bool = false,
    detour: DetourAnchor? = nil
  ) {
    guard foreground, !failed, !state.interrupted, let trip = state.active,
      trip.openStop == nil, let fix = state.currentBoat
    else {
      state.message = "Follow needs a live recording and a reliable position."
      return
    }
    if let detour {
      guard detour == DetourAnchor(trip), state.canDetour, let original = trip.guidance?.route,
        route.width == original.width, route.boat == original.boat,
        route.knots == original.knots, route.zone == original.zone
      else {
        state.offer?.outdated = true
        return
      }
    }
    guard detour != nil || updating || route.current(in: nav.book) else {
      state.offer = nil
      state.message = "Selection changed · Reopen the reviewed passage."
      return
    }
    let leg = updating ? trip.guidance?.leg ?? 0 : 0
    guard
      !updating
        || (trip.guidance != nil && trip.guidance?.passed == false
          && (expected?.leg ?? leg) == leg),
      let check = try? nav.check(
        route, fix: fix, leg: leg, progress: updating || route.requiresReview, maps: nav.areas)
    else {
      state.message = "Check this leg again."
      state.offer = nil
      return
    }
    let match =
      updating || TurnTracker.matches(path: route.path, fix: fix, moving: route.requiresReview)
    let mismatch = !match || !nav.clear(fix, on: route, using: nav.areas)
    let offer = FollowOffer(
      check: check, detour: detour, mismatch: mismatch, updating: updating, leg: leg)
    let confirmed = expected?.check.sameEvidence(as: check) == true
    guard !mismatch, confirmed || (expected == nil && trip.guidance == nil),
      detour == nil || outwardOnly == check.returnBlocked,
      let accepted = check.accepted(
        reviewed: confirmed, estimates: estimates, outwardOnly: outwardOnly)
    else {
      state.offer = offer
      state.message =
        mismatch
        ? "Start mismatch · Review from here."
        : expected != nil && !confirmed ? "Checks changed · Review again." : nil
      return
    }
    let section = GuidedSection(
      route: accepted, start: fix, estimates: check.active.issues.filter(\.isEstimate),
      originalEditions: nav.editions(check), initialLeg: leg)
    guard commit(.attach(section), retainingAlert: updating) else { return }
    if !updating { pausedByClosure = false }
    resetDeviationTiming()
    state.offer = nil
    state.message = nil
    state.turnQuestion = false
    state.confirmation = nil
    nav.tracker = TurnTracker()
    if !updating {
      nav.recovering = false
      state.recoveryCount = 0
    }
    nav.lastObservation = fix.time
    nav.liveCheck = nil
  }

  private func advance(
    _ section: GuidedSection, fix: TripFix, confirmed: Bool = false, passed: Bool = false
  ) {
    let turn = GuidedTurn(
      leg: section.leg + (passed ? 0 : 1), fix: fix, confirmed: confirmed, passed: passed)
    if failed || !commit(.turn(turn)) {
      try? state.active?.progress(turn)
      nav.unsaved.append(turn)
    }
    state.turnQuestion = false
    state.canConfirmTurn = false
    nav.tracker = TurnTracker()
  }

  private func readDeviation(_ section: GuidedSection, fix: TripFix, observe: Bool) {
    let path = section.route.path
    guard let trip = state.active, let line = Geodesic(path[section.leg], path[section.leg + 1])
    else { return }
    let distance = line.project(fix.point).finiteDistance
    let width = trip.deviationNM
    state.displacement = distance
    state.recoveryMasked = fix.error >= DeviationTimer.innerMeters(width)
    if observe
      && nav.timer.observe(
        distance: distance, error: fix.error, widthNM: width, time: fix.time,
        confirmed: trip.offCourse)
    {
      setOffCourse(!trip.offCourse)
    }
    if state.recoveryMasked {
      state.deviationNote = "GPS uncertainty masks recovery · Adjust deviation distance"
    } else if width > 0.05 && distance + fix.error > 0.05 * 1852 {
      state.deviationNote = "ETA and GPS recovery need a match within 0.05 NM"
    } else if state.active?.offCourse == true {
      state.deviationNote = "ETA held · Return inside 80% of the limit for 10 seconds"
    } else if distance + fix.error > width * 1852 {
      state.deviationNote = "ETA held · Check position on leg"
    }
    if state.active?.offCourse == true && state.guidanceHold == nil {
      state.guidanceHold = "Off course"
    }
  }

  private func guide(confirm: Bool = false, resumeLeg: Bool = false) {
    state.underway = nil
    state.canContinueLeg = false
    state.upcoming = nil
    state.returnBlocked = false
    state.canDetour = false
    state.displacement = nil
    state.recoveryMasked = false
    state.deviationNote = nil
    guard let trip = state.active, let section = trip.guidance else {
      state.helm = nil
      state.guidanceHold = nil
      state.upcoming = nil
      state.liveIssues = []
      state.turnQuestion = false
      nav.liveCheck = nil
      return
    }
    let route = section.route
    let path = route.path
    let leg = section.leg
    let fix = state.currentBoat
    state.returnBlocked =
      route.returnFailure != nil || facts.contains { $0.returning && $0.blocking }
    let blocks = facts.filter { $0.blocking && !$0.returning }
    let currentBlock = blocks.filter { $0.contact || $0.leg == leg + 1 }.min {
      $0.priority(leg + 1) < $1.priority(leg + 1)
    }
    if currentBlock != nil && !state.interrupted { pausedByClosure = true }
    let fresh = fix != nil && fix?.time != nav.lastObservation
    var monitoring = false
    defer {
      if let fix { nav.lastObservation = fix.time }
      let current = state.active?.guidance ?? section
      // A proven turn changes the selected segment for this observation.
      // Apply it only once and keep any uninterrupted qualifying interval.
      if let fix, trip.openStop == nil {
        readDeviation(current, fix: fix, observe: fresh && monitoring)
      }
      state.canDetour = monitoring && !failed && !state.turnQuestion
      state.helm = HelmReadings(
        path: path, leg: current.leg, fix: fix, now: state.now,
        knots: route.knots, homeZone: route.zone ?? "", names: [path.count - 1: route.destination],
        passed: current.passed,
        hold: state.guidanceHold.map { _ in "Reference only" } ?? state.upcoming,
        destinationZone: route.destinationZone, deviationNM: trip.deviationNM)
      if trip.openStop == nil {
        state.underway = Underway(
          route: route, helm: state.helm, check: nav.liveCheck, now: state.now, areas: nav.areas,
          blocked: state.returnBlocked)
      }
    }
    state.canConfirmTurn = false
    if let stop = trip.openStop {
      resetDeviationTiming()
      nav.tracker = TurnTracker()
      nav.liveCheck = nil
      state.liveIssues = []
      state.turnQuestion = false
      state.guidanceHold = stop.arrival ? "Arrival confirmed" : "Stop marked · Leave to continue"
      return
    }
    guard let fix else {
      resetObservations()
      state.guidanceHold =
        state.interrupted ? "Interrupted · Resume" : "GPS gap · Waiting for position"
      return
    }
    // Even a stationary boat can cross a passage-time boundary between fixes.
    do {
      var maps = nav.areas
      func check() -> FollowCheck? {
        try? nav.check(
          route, fix: fix, leg: leg, progress: true, maps: maps,
          confirmed: HazardSweep.confirmedMetres(trip: trip, fix: fix, trusted: trusted))
      }
      var latest = check()
      if let current = latest, current.heldLegs.isEmpty, !failed, !state.interrupted,
        !section.editions.isEmpty, current.active.canReview, current.back?.canReview != false
      {
        let bindings = nav.editions(current)
        if bindings != section.editions
          && bindings.count == current.active.areaIDs.union(current.back?.areaIDs ?? []).count
          && !bindings.isEmpty
        {
          commit(.adopt(bindings))
        }
      }
      if latest?.active.issues.contains(where: { $0.kind == .gap }) == true,
        let fallback = nav.fallback(section)
      {
        maps = fallback
        let previous = check()
        if previous?.active.canReview == true
          && latest?.active.issues.contains(where: { $0.kind == .stop }) != true
        {
          latest = previous
        } else {
          maps = nav.areas
        }
      }
      state.returnBlocked = state.returnBlocked || latest?.returnBlocked == true
      nav.liveCheck = latest
      nav.boatClear = nav.clear(fix, on: route, using: maps)
      state.liveIssues = latest?.active.issues ?? []
    }
    if let currentBlock, !nav.boatClear || nav.liveCheck == nil {
      state.guidanceHold = "Blocked · " + currentBlock.title
      nav.tracker = TurnTracker()
      resetDeviationTiming()
      return
    }
    guard let check = nav.liveCheck, nav.boatClear else {
      resetObservations()
      state.guidanceHold = "Check detail at boat"
      return
    }
    let next = check.heldLegs.union(blocks.compactMap(\.leg)).filter { $0 > leg + 1 }.min()
    state.upcoming = next.map { "Review leg \($0) ahead" }
    let held = check.heldLegs.contains(leg + 1)
    if currentBlock == nil && held
      && check.active.issues.contains(where: { $0.leg == leg + 1 && $0.kind == .gap })
    {
      resetObservations()
      state.guidanceHold = "Check detail on leg \(leg + 1)"
      return
    }
    let onward = next != leg + 2 && TurnTracker.canConfirm(path: path, leg: leg, fix: fix)
    if nav.recovering && fresh, let line = Geodesic(path[leg], path[leg + 1]) {
      let offset = line.project(fix.point)
      let same = TurnTracker.consistent(
        path: path, leg: leg, fix: fix, deviationNM: trip.deviationNM)
      let outside = offset.finiteDistance - fix.error > min(trip.deviationNM, 0.05) * 1852
      if onward || (leg + 2 < path.count && offset.beyond > fix.error) {
        state.turnQuestion = true
      }
      if nav.returningOutside != outside || state.turnQuestion || !(same || outside) {
        state.recoveryCount = 0
      }
      nav.returningOutside = outside
      if !state.turnQuestion && (same || outside) {
        state.recoveryCount = min(3, state.recoveryCount + 1)
      }
    }
    if state.interrupted {
      state.guidanceHold = "Interrupted · Resume"
      return
    }
    if nav.recovering && state.recoveryCount == 3 {
      if nav.returningOutside {
        nav.outsideReady = true
      } else {
        nav.recovering = false
      }
    }
    monitoring = !nav.recovering || nav.outsideReady
    if let currentBlock {
      nav.tracker = TurnTracker()
      state.guidanceHold = "Blocked · " + currentBlock.title
      return
    }
    if held {
      // A conflict on the selected leg prevents following it. With reliable
      // position and detail we can still monitor and check another passage.
      nav.tracker = TurnTracker()
      let issue = check.active.issues.first { $0.leg == leg + 1 && $0.blocking }
      state.guidanceHold = issue?.kind.rawValue ?? "Review leg \(leg + 1)"
      return
    }
    if nav.recovering && !state.turnQuestion {
      if nav.outsideReady {
        state.guidanceHold = "Away from leg · Review a detour"
        if fresh && !section.passed && leg + 2 == path.count,
          nav.tracker.observe(path: path, leg: leg, fix: fix) == .passed
        {
          advance(section, fix: fix, passed: true)
        }
      } else {
        state.guidanceHold = "Checking leg · \(state.recoveryCount) of 3"
      }
      return
    }
    if pausedByClosure {
      state.canContinueLeg =
        !failed && !nav.recovering && !state.turnQuestion
        && TurnTracker.consistent(path: path, leg: leg, fix: fix, deviationNM: trip.deviationNM)
      if resumeLeg && state.canContinueLeg {
        pausedByClosure = false
        state.canContinueLeg = false
      } else {
        state.guidanceHold =
          state.canContinueLeg ? "Continue on this leg" : "Check position and review leg"
        if !state.turnQuestion { return }
      }
    }
    state.guidanceHold = nil
    if state.turnQuestion {
      state.canConfirmTurn = onward && !pausedByClosure
      if confirm && state.canConfirmTurn {
        resetDeviationTiming()
        advance(section, fix: fix, confirmed: true)
        if nav.recovering { state.guidanceHold = "Checking leg · 0 of 3" }
      } else {
        state.guidanceHold = "Confirm \(section.target)"
      }
      return
    }
    guard fresh, !section.passed else { return }
    switch nav.tracker.observe(path: path, leg: leg, fix: fix) {
    case .advance where next != leg + 2: advance(section, fix: fix)
    case .passed: advance(section, fix: fix, passed: true)
    case .ambiguous, .advance:
      state.turnQuestion = true
      state.canConfirmTurn = onward && !pausedByClosure
      state.guidanceHold = next == leg + 2 ? state.upcoming : "Confirm \(section.target)"
    case .hold: break
    }
  }
}

extension FreeTripCoordinator {
  private func mute(_ category: AlarmClass, _ muted: Bool) {
    if muted { state.muted.insert(category) } else { state.muted.remove(category) }
    state.deviationMuted = state.muted.contains(.deviation)
  }

  private func sweep() {
    guard let trip = state.active, foreground else {
      facts = []
      return
    }
    let areas = nav.areas
    let pinned = trip.guidance.flatMap { nav.fallback($0) } ?? []
    facts = HazardSweep.evaluate(
      trip: trip, fix: state.currentBoat, areas: areas, evidence: evidence + pinned.map(\.chart),
      board: nav.board, now: state.now, trusted: trusted)
  }

  private func publishAlarms(lostAccess: Bool) {
    guard let trip = state.active else {
      watch = AlarmWatch()
      unsavedEvents = []
      pausedByClosure = false
      state.alarms = []
      state.laterAlarms = []
      return
    }
    guard foreground else { return }
    let hasPosition = state.currentBoat != nil
    if !hasPosition && (!state.interrupted || access.problem != nil) {
      facts.append(TripAlarm(id: "loss/gps", category: .loss, title: "GPS lost", material: "gps"))
    }
    if trip.guidance != nil && trip.openStop == nil && hasPosition,
      state.guidanceHold?.hasPrefix("Check detail") == true,
      !facts.contains(where: { $0.contact })
    {
      facts.append(
        TripAlarm(
          id: "loss/detail", category: .loss, title: "Chart detail lost", material: "detail"))
    }
    if trip.offCourse && trip.openStop == nil {
      facts.append(
        TripAlarm(id: "deviation", category: .deviation, title: "Off course", material: "deviation")
      )
    }
    let complete =
      state.currentBoat.map { fix in
        nav.areas.contains { $0.chart.hasDetail(at: fix.point) }
          || evidence.contains { $0.hasDetail(at: fix.point) }
      } ?? false
    let known = Set(nav.board.passageNotices.map { digest(Data($0.id.utf8)) })
    let ended = Set(
      nav.board.incidents.values.filter {
        $0.action == .cancel && $0.start <= state.now
      }.map { digest(Data($0.id.utf8)) })
    var monitor = watch
    let update = monitor.update(
      facts, leg: state.alarmLeg, now: state.now, observation: state.currentBoat?.time,
      muted: state.muted, mob: state.mobExpanded || !state.unsavedMOB.isEmpty, complete: complete,
      stopped: trip.openStop != nil, known: known, following: trip.guidance != nil, ended: ended)
    state.alarms = update.live
    state.laterAlarms = update.later
    if state.interrupted {
      guard lostAccess else { return }
      // Revocation during a trip is a loss. All other changes wait for Resume.
      let loss = facts.filter { $0.id == "loss/gps" }
      let edge = watch.update(
        loss, leg: state.alarmLeg, now: state.now, observation: nil,
        muted: state.muted, mob: state.mobExpanded, complete: false, stopped: true)
      state.alarmCue = edge.cue
      unsavedEvents += edge.events
    } else {
      watch = monitor
      state.alarmCue = update.cue
      unsavedEvents += update.events
    }
    if !failed && (!unsavedEvents.isEmpty || trip.closurePaused != pausedByClosure),
      commit(.alarms(unsavedEvents, watch.episodes, pausedByClosure))
    {
      unsavedEvents = []
    }
  }
}
