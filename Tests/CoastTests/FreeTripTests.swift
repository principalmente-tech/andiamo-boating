import Foundation
import Testing

@testable import Coast

private final class MemoryTrips: TripStorage, @unchecked Sendable {
  var rows = [UUID: [Data]]()
  var fail = false
  func readTrips() throws -> [UUID: [Data]] { rows }
  func append(_ data: Data, to id: UUID, expectedCount: Int, finished: Bool) throws {
    if fail { throw CoastError.storage }
    rows[id, default: []].append(data)
  }
  func deleteTrip(_ id: UUID, expectedCount: Int) throws {
    if fail { throw CoastError.storage }
    rows[id] = nil
  }
}
private let zero = Date(timeIntervalSince1970: 1_800_000_000)
private func sample(_ seconds: Double, _ offset: Double = 0) -> TripFix {
  TripFix(point: Point(14.12345678 + offset, 40), time: zero + seconds, error: 3)
}
@Test func freeTripRequest() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: zero + t) }
  let locate = send(.locate(.unknown))
  #expect(locate.prompt && locate.status == .locating)
  _ = send(.permission(.precise))
  let located = send(.fix(locate.ticket, sample(-5)))
  #expect(located.center != nil && !located.listening && db.rows.isEmpty)
  let live = send(.start(.precise))
  #expect(live.status == .recording && live.keepAwake && live.checkArea)
  #expect(live.active?.start == zero && live.active?.home.time == zero - 5)
  #expect(send(.start(.precise)).active?.id == live.active?.id)
  #expect(send(.tick, 5).status == .recording)
  #expect(send(.tick, 6).status == .frozen)
  _ = send(.mark, 6)
  #expect(send(.mark, 7).active?.stops.count == 1)
  #expect(send(.leave, 8).active?.stops.first?.fix == nil)
  let recovered = send(.fix(live.ticket, sample(60, 0.01)), 60)
  #expect(recovered.active?.segments.count == 2)
  #expect(recovered.active?.meters == 0 && recovered.active?.missing(at: zero + 60) == 60)
}

@Test func freeTripPending() {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  for access in [TripAccess.denied, .disabled, .reduced] {
    let state = c.send(.start(access), at: zero)
    #expect(state.message != nil && !state.listening && !state.prompt)
  }
  let first = c.send(.start(.unknown), at: zero)
  #expect(first.prompt && first.status == .waiting)
  _ = c.send(.cancel, at: zero)
  #expect(c.send(.fix(first.ticket, sample(0)), at: zero).active == nil)
  let second = c.send(.start(.precise), at: zero)
  _ = c.send(.suspend, at: zero)
  #expect(c.send(.foreground(.precise), at: zero).neverStarted)
  #expect(c.send(.fix(second.ticket, sample(1)), at: zero + 1).active == nil)
  #expect(db.rows.isEmpty)
  _ = c.send(.locate(.precise), at: zero)
  #expect(!c.send(.tick, at: zero + 31).listening)
}

@Test func freeTripRecovery() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  let first = c.send(.start(.unknown), at: zero)
  _ = c.send(.permission(.precise), at: zero + 5)
  let live = c.send(.fix(first.ticket, sample(9)), at: zero + 10)
  #expect(live.active?.start == zero + 10)
  _ = c.send(.mark, at: zero + 11)
  #expect(!c.send(.autoLock(true), at: zero + 11).keepAwake)
  #expect(!c.send(.permission(.reduced), at: zero + 12).listening)
  let check = c.send(.permission(.precise), at: zero + 13)
  #expect(check.status == .interrupted && check.listening)
  _ = c.send(.fix(check.ticket, sample(13)), at: zero + 13)
  #expect(c.send(.resume(.precise), at: zero + 24).status == .interrupted)
  _ = c.send(.fix(check.ticket, sample(25)), at: zero + 25)
  let resumed = c.send(.resume(.precise), at: zero + 26)
  #expect(!resumed.keepAwake && resumed.active?.segments.count == 2)
  #expect(resumed.active?.openStop != nil)
  _ = c.send(.leave, at: zero + 27)
  let cold = FreeTripCoordinator(storage: db)
  let morning = cold.send(.foreground(.precise), at: zero + 86400)
  #expect(morning.status == .interrupted && morning.active?.id == live.active?.id)
  #expect(morning.proposedEnd == zero + 27)
  _ = cold.send(.proposeFinish, at: zero + 86400)
  _ = cold.send(.cancel, at: zero + 86400)
  #expect(cold.send(.confirm, at: zero + 86400).active != nil)
  _ = cold.send(.proposeFinish, at: zero + 86400)
  let finished = cold.send(.confirm, at: zero + 86401)
  #expect(!finished.listening && finished.active == nil)
  let trip = try #require(finished.history.first)
  #expect(trip.end == zero + 27 && trip.saved == zero + 86401)
  #expect(trip.interrupted(trip.stops[0]))
  _ = cold.send(.proposeDelete(trip.id), at: zero + 86402)
  _ = cold.send(.cancel, at: zero + 86402)
  #expect(cold.send(.confirm, at: zero + 86402).history.count == 1)
  _ = cold.send(.proposeDelete(trip.id), at: zero + 86402)
  #expect(cold.send(.confirm, at: zero + 86402).history.isEmpty)
}

@Test func freeTripWriteFailure() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  db.fail = true
  let ticket = c.send(.start(.precise), at: zero).ticket
  #expect(c.send(.fix(ticket, sample(0)), at: zero).active == nil)
  db.fail = false
  let live = c.send(.start(.precise), at: zero)
  db.fail = true
  let pause = c.send(.fix(live.ticket, sample(5)), at: zero + 5)
  #expect(pause.status == .paused && pause.live?.time == zero + 5 && pause.active?.saved == zero)
  #expect(c.send(.retry, at: zero + 6).status == .paused)
  db.fail = false
  let back = c.send(.retry, at: zero + 7)
  #expect(back.active?.segments.count == 2 && back.active?.missing(at: zero + 7) == 7)
  _ = c.send(.mark, at: zero + 20)
  _ = c.send(.proposeFinish, at: zero + 21)
  let saved = c.send(.confirm, at: zero + 22)
  #expect(saved.history.first?.missing(at: zero + 50) == 22)
  #expect(saved.history.first?.stops.first?.left == nil)
}

@Test func freeTripDisplayAndLocalEvidence() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  var chart = Snapshot()
  chart.area = .basin
  chart.features = [Feature(id: "quay", kind: "pier", paths: [[sample(0).point]])]
  _ = c.send(.evidence([chart]), at: zero)
  let waiting = c.send(.start(.precise), at: zero)
  #expect(waiting.announcement == "Waiting for GPS")
  #expect(c.send(.fix(waiting.ticket, sample(1)), at: zero + 1).announcement == nil)
  #expect(db.rows.isEmpty)
  _ = c.send(.evidence([]), at: zero + 1)
  let active = c.send(.fix(waiting.ticket, sample(2)), at: zero + 2)
  #expect(active.announcement == "Recording")
  #expect(c.send(.tick, at: zero + 3).announcement == nil)
  #expect(Set(TripStatus.allCases.map(\.symbol)).count == TripStatus.allCases.count)
  _ = c.send(.mark, at: zero + 3)
  for i in 1...5 {
    let time = 2 + Double(i)
    _ = c.send(.fix(active.ticket, sample(time, Double(i) * 0.0001)), at: zero + time)
  }
  let stay = c.send(.tick, at: zero + 7)
  #expect(stay.active?.reminder == true)
  #expect(stay.active?.moving == 5)
  let locked = c.send(.suspend, at: zero + 8)
  #expect(!locked.keepAwake && !locked.listening)
  let late = c.send(.fix(active.ticket, sample(9)), at: zero + 9)
  #expect(late.active?.last.time == zero + 7)
  let check = c.send(.foreground(.precise), at: zero + 30)
  #expect(check.listening && !check.canResume)
  let off = c.send(.check(false), at: zero + 31)
  #expect(!off.listening)
  let resumed = c.send(.check(true), at: zero + 32)
  let fresh = c.send(.fix(resumed.ticket, sample(33)), at: zero + 33)
  #expect(fresh.canResume && fresh.active?.last.time == zero + 7)
  let again = c.send(.resume(.precise), at: zero + 35)
  #expect(again.active?.missing(at: zero + 35) == 28 && again.keepAwake)
}

@Test func freeTripOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let path = env["TRIP_REPLAY"]
  let root =
    path.map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if path == nil { try? FileManager.default.removeItem(at: root) } }
  let db = TripJournal(directory: root)
  if path != nil { try #require(env["ANDIAMO_DENY_NETWORK"] == "1") }
  let first = try #require(UUID(uuidString: "65584EE9-D1EB-4DB8-B031-209F22BA3E72"))
  let zone = "Europe/Rome"
  func run(_ mode: String) -> Bool { path == nil || env["REPLAY_MODE"] == mode }

  if run("legacy") {
    let c = FreeTripCoordinator(storage: db)
    let request = c.send(.start(.precise), at: zero - 100)
    _ = c.send(.fix(request.ticket, sample(-100)), at: zero - 100)
    _ = c.send(.proposeFinish, at: zero - 90)
    _ = c.send(.confirm, at: zero - 90)
    let connection = try Database(root.appendingPathComponent("trips"))
    try connection.execute("DROP TABLE mob; PRAGMA user_version=1")
  }
  if run("waiting") {
    let c = FreeTripCoordinator(storage: db)
    let old = try #require(c.send(.foreground(.precise), at: zero - 32).history.first)
    #expect(old.home == sample(-100) && old.end == zero - 90)
    _ = c.send(.proposeDelete(old.id), at: zero - 31)
    _ = c.send(.confirm, at: zero - 31)
    _ = c.send(.start(.precise), at: zero - 30)
    // Discard the committed snapshot before presentation, then terminate.
    _ = c.send(.mob(first, zone), at: zero - 20)
  }
  if run("seed") {
    let c = FreeTripCoordinator(storage: db, pendingStart: true)
    let standalone = c.send(.foreground(.precise), at: zero - 10)
    #expect(standalone.active == nil && standalone.history.isEmpty && standalone.neverStarted)
    #expect(!standalone.prompt && !standalone.listening && standalone.mobExpanded)
    let original = try #require(standalone.selectedMOB)
    #expect(original.id == first && original.fix == nil && original.time == zero - 20)
    let request = c.send(.start(.precise), at: zero - 5)
    let timed = UUID()
    _ = c.send(.mob(timed, zone), at: zero - 4)
    _ = c.send(.selectMOB(timed), at: zero - 3)
    _ = c.send(.proposeClear(timed), at: zero - 2)
    _ = c.send(.confirmMOB(timed), at: zero - 1)
    let began = c.send(.fix(request.ticket, sample(0)), at: zero)
    #expect(began.active?.id != original.owner && began.active?.id == began.marks.last?.owner)
    #expect(began.marks.last?.cleared == zero - 1 && began.marks.last?.fix == nil)
    _ = c.send(.mark, at: zero + 1)
    _ = c.send(.fix(request.ticket, sample(5, 0.0001)), at: zero + 5)
    let live = c.send(.fix(request.ticket, sample(10, 0.0002)), at: zero + 10)
    #expect(live.active?.moving == 10)
    let connection = try Database(root.appendingPathComponent("trips"))
    try connection.execute(
      "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
    let paused = c.send(.fix(request.ticket, sample(15, 0.0003)), at: zero + 15)
    #expect(paused.status == .paused && paused.live?.time == zero + 15)
    #expect(paused.active?.saved == zero + 10 && paused.active?.last.time == zero + 10)
    try connection.execute(
      "CREATE TRIGGER blocked BEFORE UPDATE ON mob BEGIN SELECT RAISE(ABORT,'full'); END")
    let second = UUID()
    _ = c.send(.mob(UUID(), zone), at: zero + 15)
    let failed = c.send(.mob(second, zone), at: zero + 15)
    #expect(failed.unsavedMOB.count == 2 && failed.openMarks.count == 1)
    try connection.execute("DROP TRIGGER blocked")
    let retry = c.send(.retryMOB, at: zero + 16)
    #expect(retry.status == .paused && retry.unsavedMOB.isEmpty && retry.openMarks.count == 3)
    #expect(retry.selectedMOB?.id == first && retry.active?.last.time == zero + 10)
    _ = c.send(.selectMOB(second), at: zero + 16)
    _ = c.send(.proposeClear(second), at: zero + 17)
    _ = c.send(.mob(UUID(), zone), at: zero + 18)
    let obsolete = c.send(.confirmMOB(second), at: zero + 18)
    #expect(obsolete.openMarks.count == 4 && obsolete.selectedMOB?.id == second)
    #expect(!c.send(.collapseMOB, at: zero + 19).mobExpanded)
    try connection.execute("DROP TRIGGER full")
  }
  if run("recover") {
    let c = FreeTripCoordinator(storage: db)
    let check = c.send(.foreground(.precise), at: zero + 70)
    #expect(check.status == .interrupted && check.active?.openStop != nil)
    #expect(check.mobExpanded && check.live == nil && check.selectedMOB?.number == 4)
    #expect(check.openMarks.map(\.number) == [1, 3, 4, 5])
    let chosen = try #require(check.selectedMOB)
    #expect(chosen.fix == sample(15, 0.0003) && chosen.time == zero + 15 && chosen.zone == zone)
    #expect(chosen.reliable && chosen.owner == check.active?.id)
    _ = c.send(.fix(check.ticket, sample(70, 0.01)), at: zero + 70)
    let beforeResume = c.send(.mob(UUID(), zone), at: zero + 70)
    #expect(beforeResume.interrupted && beforeResume.active?.segments.count == 1)
    #expect(beforeResume.proposedEnd == zero + 10 && beforeResume.selectedMOB == chosen)
    #expect(beforeResume.marks.last?.fix == sample(70, 0.01))
    _ = c.send(.resume(.precise), at: zero + 70)
    #expect(c.send(.proposeFinish, at: zero + 71).confirmation == nil)
    func clear(_ id: UUID) {
      _ = c.send(.selectMOB(id), at: zero + 71)
      _ = c.send(.proposeClear(id), at: zero + 71)
      _ = c.send(.confirmMOB(id), at: zero + 71)
    }
    for mark in beforeResume.openMarks where mark.owner == chosen.owner { clear(mark.id) }
    #expect(c.send(.proposeFinish, at: zero + 71).confirmation == .finish)
    let added = UUID()
    _ = c.send(.mob(added, zone), at: zero + 71)
    #expect(c.send(.confirm, at: zero + 71).history.isEmpty)
    clear(added)
    _ = c.send(.proposeFinish, at: zero + 71)
    #expect(c.send(.confirm, at: zero + 72).history.count == 1)
  }
  if run("read") {
    let c = FreeTripCoordinator(storage: db)
    let state = c.send(.foreground(.denied), at: zero + 500)
    let trip = try #require(state.history.first)
    #expect(!state.listening && trip.segments.count == 2)
    #expect(
      trip.elapsed(at: zero + 500) == 72 && trip.moving == 10 && trip.missing(at: zero + 500) == 60)
    #expect(trip.stops.count == 1 && trip.stops.first?.left == nil && trip.home.time == zero)
    #expect(state.marks.count == 7 && Set(state.marks.map(\.id)).count == 7)
    #expect(state.openMarks.map(\.id) == [first] && state.selectedMOB?.id == first)
    #expect(state.marks.dropFirst().allSatisfy { $0.owner == trip.id && $0.cleared != nil })
    _ = c.send(.proposeDelete(trip.id), at: zero + 501)
    #expect(c.send(.confirm, at: zero + 501).marks == state.openMarks)
    let extra = UUID()
    let repeatTap = c.send(.mob(extra, zone), at: zero + 502)
    #expect(!repeatTap.listening && !repeatTap.prompt && repeatTap.active == nil)
    #expect(
      repeatTap.marks.last?.owner == state.selectedMOB?.owner && repeatTap.marks.last?.fix == nil)
    _ = c.send(.proposeClear(first), at: zero + 502)
    _ = c.send(.cancelMOB, at: zero + 502)
    #expect(c.send(.confirmMOB(first), at: zero + 502).openMarks.count == 2)
    _ = c.send(.proposeClear(first), at: zero + 503)
    #expect(c.send(.confirmMOB(first), at: zero + 503).selectedMOB?.id == extra)
    _ = c.send(.proposeClear(extra), at: zero + 504)
    _ = c.send(.confirmMOB(extra), at: zero + 504)
  }
  if run("cleared") {
    let c = FreeTripCoordinator(storage: db)
    let state = c.send(.foreground(.precise), at: zero + 600)
    #expect(!state.listening && !state.mobExpanded && state.openMarks.isEmpty)
    #expect(state.active == nil && state.history.isEmpty && state.standaloneHistory.count == 2)
    #expect(state.marks.first?.id == first && state.marks.first?.cleared == zero + 503)
    _ = c.send(.proposeDeleteMOB(first), at: zero + 601)
    let remaining = c.send(.confirmMOB(first), at: zero + 602)
    #expect(remaining.marks.count == 1 && remaining.marks.first?.cleared == zero + 504)
  }
}

@Test func freeTripTwoHours() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  let start = c.send(.start(.precise), at: zero)
  func feed(_ seconds: Int, _ east: Int) {
    let time = zero + Double(seconds)
    let point = Point(Double(east) * 180 / (.pi * 6_378_137), 0)
    _ = c.send(.fix(start.ticket, TripFix(point: point, time: time, error: 2)), at: time)
  }
  for t in stride(from: 0, through: 2700, by: 5) { feed(t, 2 * t) }
  for t in stride(from: 2705, through: 3900, by: 5) { feed(t, 5400) }
  for t in stride(from: 4500, through: 7200, by: 5) { feed(t, 8000 + 3 * (t - 4500)) }
  _ = c.send(.proposeFinish, at: zero + 7200)
  _ = c.send(.confirm, at: zero + 7200)
  let cold = FreeTripCoordinator(storage: db)
  let trip = try #require(cold.send(.tick, at: zero + 8100).history.first)
  #expect(abs(trip.meters - 13500) < 0.01)
  #expect(trip.elapsed(at: zero + 8100) == 7200)
  #expect(trip.moving == 5400)
  #expect(trip.missing(at: zero + 8100) == 600)
  #expect(trip.gaps.count == 1)
}

@Test func freeTripFailureDoesNotInventActions() throws {
  let db = MemoryTrips()
  let c = FreeTripCoordinator(storage: db)
  let start = c.send(.start(.precise), at: zero)
  _ = c.send(.fix(start.ticket, sample(0)), at: zero)
  db.fail = true
  let pause = c.send(.mark, at: zero + 1)
  #expect(pause.active?.stops.isEmpty == true && pause.status == .paused)
  _ = c.send(.suspend, at: zero + 2)
  db.fail = false
  let check = c.send(.foreground(.precise), at: zero + 4)
  _ = c.send(.fix(check.ticket, sample(5)), at: zero + 5)
  let retry = c.send(.retry, at: zero + 6)
  #expect(retry.status == .interrupted && retry.active?.segments.count == 1)
  let resumed = c.send(.resume(.precise), at: zero + 7)
  #expect(resumed.active?.stops.isEmpty == true && resumed.active?.segments.count == 2)
  _ = c.send(.proposeFinish, at: zero + 8)
  db.fail = true
  let failed = c.send(.confirm, at: zero + 9)
  #expect(failed.history.isEmpty && failed.active?.end == nil)
  db.fail = false
  _ = c.send(.retry, at: zero + 10)
  _ = c.send(.proposeFinish, at: zero + 11)
  let finished = c.send(.confirm, at: zero + 12)
  let trip = try #require(finished.history.first)
  #expect(trip.segments.count == 2)
  _ = c.send(.proposeDelete(trip.id), at: zero + 13)
  db.fail = true
  #expect(c.send(.confirm, at: zero + 14).history.count == 1)
}

@Test func freeTripAreaOnly() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(directory: root, link: { .offline })
  try await queue.open()
  var book = Personal()
  let voyage = Voyage(name: "Private", outbound: [sample(0).point], home: [])
  book.plans = [voyage]
  book.passageID = voyage.id
  try await queue.savePersonal(book)
  await queue.refreshVisible(.beforeStart)
  #expect(await queue.polling.scope?.trip != nil)
  let area = UUID()
  await queue.refreshVisible(.beforeStart, area: area, areaOnly: true)
  let scope = await queue.polling.scope
  #expect(scope?.trip == nil && scope?.timing == nil && scope?.area == area)
  try await queue.setAutomaticRefresh(false)
  await queue.refreshVisible(.beforeStart, area: area, areaOnly: true)
  #expect(await queue.polling.scope == nil)
}

@Test func freeTripControls() {
  let c = FreeTripCoordinator(storage: MemoryTrips())
  let idle = c.send(.foreground(.precise), at: zero)
  #expect(idle.controls == [.start, .locate])
  let waiting = c.send(.start(.precise), at: zero)
  #expect(waiting.controls == [.cancel])
  let live = c.send(.fix(waiting.ticket, sample(0)), at: zero)
  #expect(live.controls == [.mark, .finish])
  let stay = c.send(.mark, at: zero + 1)
  #expect(stay.controls == [.leave, .finish])
  let paused = c.send(.suspend, at: zero + 2)
  #expect(paused.controls == [.resume, .finish])
  #expect(!paused.canResume)
  let proposal = c.send(.proposeFinish, at: zero + 3)
  #expect(proposal.controls == [.cancel, .confirm])
  #expect(
    TripControl.criticalSize >= 56 && TripControl.normalSize >= 44 && TripControl.spacing >= 8)
  #expect(TripControl.statusPriority > TripControl.actionPriority)
}

@Test func planHomeFromSwim() throws {
  let db = MemoryTrips()
  var c = FreeTripCoordinator(storage: db)
  var chart = Snapshot()
  chart.area = Bounds(Point(14, 39), Point(15, 41))
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(14, 39), Point(14, 41)]])
  ]
  chart.downloaded = zero
  chart.revisions = ["one", "two"]
  let area = SavedArea(id: UUID(), name: "Home", chart: chart)
  let nav = TripInput.navigation(Personal(), [area], WarningBoard())
  var t = 0.0
  func send(_ action: TripInput) -> TripView { c.send(action, at: zero + t) }
  _ = send(nav)
  let ticket = send(.start(.precise)).ticket
  _ = send(.fix(ticket, sample(0)))
  t = 30
  _ = send(.fix(ticket, sample(t, 0.009)))
  #expect(send(.mark).stay?.clock == nil)
  let state = send(.homeSettings(9, "Europe/Rome", zero + 14400))
  let stay = try #require(state.stay)
  let via = [Point(14.128, 40.002)]
  let draft = try stay.search(
    from: #require(state.currentBoat), recordingStart: true, via: via, later: true, areas: [area],
    board: WarningBoard().advanced(to: zero + t))
  #expect(draft.departure == zero + t + 1800)
  #expect(draft.route.path.contains(via[0]))
  #expect(send(.homeDraft(draft)).stay?.clock?.now.margin != nil)
  #expect(send(.discardHome).stay?.clock == nil)
  let discarded = send(.homeDraft(draft))
  #expect(discarded.active?.homeDraft == nil)
  let replacement = try #require(discarded.stay).search(
    from: #require(state.currentBoat), recordingStart: true, via: via, later: true, areas: [area],
    board: WarningBoard().advanced(to: zero + t))
  _ = send(.homeDraft(replacement))
  c = FreeTripCoordinator(storage: db)
  _ = send(nav)
  let cold = send(.foreground(.precise))
  #expect(cold.interrupted && cold.stay?.path == draft.route.path && cold.homeReview == nil)
  t = 32
  _ = send(.fix(cold.ticket, sample(t, 0.009)))
  let resumed = send(.resume(.precise))
  let first = try #require(send(.reviewHome).homeReview)
  _ = send(.cancelHome)
  #expect(send(.followHome(first.id, [])).active?.openStop != nil)
  let second = try #require(send(.reviewHome).homeReview)
  t = 33
  _ = send(.fix(resumed.ticket, sample(t, 0.0092)))
  #expect(send(.followHome(second.id, [])).active?.openStop != nil)
  t = 34
  _ = send(.fix(resumed.ticket, sample(t, 0.009)))
  let review = try #require(send(.reviewHome).homeReview)
  db.fail = true
  let failed = send(.followHome(review.id, []))
  #expect(failed.status == .paused && failed.active?.openStop != nil)
  db.fail = false
  _ = send(.retry)
  t = 35
  _ = send(.fix(resumed.ticket, sample(t, 0.009)))
  let renewed = try #require(send(.reviewHome).homeReview)
  let home = send(.followHome(renewed.id, []))
  #expect(home.active?.openStop == nil && home.active?.guidance?.route.direction == .home)
  #expect(home.active?.guidance?.route.deadline == zero + 14400)
  #expect(send(.followHome(renewed.id, [])).active?.sections.count == 1)
}

#if DEBUG
  @MainActor @Test func stayTrainingScenes() throws {
    for name in ["stay", "stay-block", "stay-review", "stay-final"] {
      let coordinator = FreeTripCoordinator(storage: MemoryTrips())
      let exercise = try StayExercise(name)
      let view = try exercise.play(coordinator)
      if name == "stay-final" {
        #expect(view.active?.guidance?.route.direction == .home)
        #expect(view.active?.guidance?.target == "Home")
        #expect(view.active?.sections.count == 2)
      } else {
        #expect(view.active?.openStop?.arrival == true)
        #expect(view.stay?.matched == true)
        #expect(view.stay?.clock?.later.blocked == (name == "stay-block"))
        #expect(view.stay?.clock?.now.blocked == false)
        #expect(view.stay?.via.count == 1)
        if name == "stay-review" {
          #expect(view.homeReview != nil && !view.alarms.isEmpty)
          let interrupted = coordinator.send(.mob(UUID(), "Europe/Rome"), at: view.now)
          #expect(interrupted.homeReview == nil && interrupted.active?.openStop != nil)
        }
        if name == "stay-block" {
          #expect(coordinator.send(.tick, at: view.now + 1).announcement == nil)
          let lost = coordinator.send(.tick, at: view.now + 12)
          #expect(lost.stay?.matched == false && lost.stay?.clock?.later.blocked == true)
        }
      }
    }
  }
#endif

#if DEBUG
  @MainActor @Test func stayChangedChecksAndLateSearch() throws {
    let c = FreeTripCoordinator(storage: MemoryTrips())
    let exercise = try StayExercise("stay")
    let view = try exercise.play(c)
    let now = view.now
    let stay = try #require(view.stay)
    let fix = try #require(view.currentBoat)
    let review = try #require(c.send(.reviewHome, at: now).homeReview)
    let first = try #require(review.check.arrival)
    let later = try #require(c.send(.tick, at: now + 1).homeReview)
    #expect(later.id == review.id && later.check.arrival == first + 1)
    let proposal = try stay.search(
      from: fix, recordingStart: true, via: stay.via, later: false, areas: [exercise.area],
      board: exercise.board.advanced(to: now))
    _ = c.send(.muteAlarm(.navigation, true), at: now + 1)
    var board = exercise.board
    let closure = Notice(
      authority: "Exercise", series: "Test", identifier: "Dock", issued: now, start: now + 1,
      end: now + 14400, kind: .closure, title: "Gate", wording: "Closed", scope: "Port",
      credit: "Test", shapes: [.point(stay.via[0])])
    board.incidents[closure.id] = closure
    let changed = c.send(.navigation(exercise.book, [exercise.area], board), at: now + 2)
    #expect(changed.stay?.clock?.now.blocked == true && changed.alarmCue == nil)
    #expect(changed.homeReview?.id != review.id)
    #expect(c.send(.followHome(review.id, []), at: now + 2).active?.openStop != nil)
    let late = c.send(.homeDraft(proposal), at: now + 2)
    #expect(late.active?.homeDraft == nil && late.stay?.clock?.now.blocked == true)
    let missing = c.send(.navigation(exercise.book, [], WarningBoard()), at: now + 3)
    #expect(missing.stay?.clock?.now.missing == true && missing.stay?.clock?.limit == nil)
    #expect(missing.stay?.clock?.now.margin == nil)
  }
#endif

#if DEBUG
  @MainActor @Test func stayRejoinAfterUnguided() throws {
    let c = FreeTripCoordinator(storage: MemoryTrips())
    let exercise = try StayExercise("stay")
    let initial = try exercise.play(c)
    let now = initial.now
    let stopped = try #require(initial.stay)
    let draft = try stopped.search(
      from: #require(initial.currentBoat), recordingStart: false, via: stopped.via, later: true,
      areas: [exercise.area], board: exercise.board.advanced(to: now))
    _ = c.send(.homeDraft(draft), at: now)
    let free = c.send(.leaveUnguided, at: now)
    #expect(free.active?.guidance == nil && free.active?.stops.count == 1)
    #expect(free.stay?.draft?.departure == now + 1800)
    let displaced = TripFix(point: Point(8.931, 44.4032), time: now + 1, error: 3)
    let moved = c.send(.fix(free.ticket, displaced), at: now + 1)
    #expect(moved.stay?.matched == false && moved.stay?.clock?.now.home != nil)
    #expect(c.send(.reviewHome, at: now + 1).homeReview == nil)
    let update = try #require(moved.stay).search(
      from: displaced, recordingStart: false, via: stopped.via, later: false,
      areas: [exercise.area], board: exercise.board.advanced(to: now + 1))
    let revised = c.send(.homeDraft(update), at: now + 1)
    #expect(revised.stay?.path.first == displaced.point && revised.stay?.via == stopped.via)
    let check = try #require(c.send(.reviewHome, at: now + 1).homeReview)
    let followed = c.send(.followHome(check.id, []), at: now + 2)
    #expect(followed.active?.sections.count == 2 && followed.active?.stops.count == 1)
    #expect(followed.active?.guidance?.route.direction == .home)
  }
#endif
