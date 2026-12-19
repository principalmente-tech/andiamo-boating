import Foundation
import Testing

@testable import Coast

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let origin = Point(14.12345678, 40.05)
private let path = [origin, Point(14.14, 40.05), Point(14.14, 40.07)]
private func fix(_ seconds: Double, _ point: Point = origin) -> TripFix {
  TripFix(point: point, time: epoch + seconds, error: 3)
}
private func fixture() throws -> (Personal, SavedArea, FollowRoute) {
  var chart = Snapshot()
  chart.area = Bounds(Point(14, 40), Point(14.2, 40.1))
  chart.revisions = ["one", "two"]
  chart.downloaded = epoch
  chart.features = [
    Feature(id: "coast", kind: "coastline", paths: [[Point(14, 39), Point(14, 41)]])
  ]
  let saved = SavedArea(id: UUID(), name: "Coast", chart: chart)
  var book = Personal()
  try book.start("Cala", points: path)
  var board = WarningBoard()
  board.now = epoch
  let review = try PassageResult(book, areas: [saved], board: board)
  try book.approve(review, current: review)
  return try (book, saved, #require(FollowRoute(book.plans[0], direction: .out)))
}
@Test func guidanceRecovery() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (book, area, route) = try fixture()
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  func send(_ event: TripInput, _ t: Double = 0) -> TripView { c.send(event, at: epoch + t) }
  _ = send(.navigation(book, [area], WarningBoard()))
  let pending = send(.follow(route, .precise))
  #expect(pending.active == nil && pending.status == .waiting)
  func feed(_ t: Double) -> TripView { send(.fix(pending.ticket, fix(t)), t) }
  let first = feed(0)
  #expect(first.active?.guidance?.route.path == path)
  #expect(first.guidanceHold == nil)
  #expect(send(.tick, 11).guidanceHold != nil)
  #expect(feed(12).active?.segments.count == 2)
  #expect(send(.tick, 12).recoveryCount == 1)
  #expect(feed(13).guidanceHold != nil)
  #expect(feed(14).guidanceHold == nil)
  #expect(send(.mark, 15).guidanceHold != nil)
  #expect(send(.leave, 16).guidanceHold == nil)
  _ = send(.navigation(book, [], WarningBoard()), 17)
  #expect(feed(18).guidanceHold != nil)
  _ = send(.navigation(book, [area], WarningBoard()), 19)
  #expect(feed(20).guidanceHold != nil)
  #expect(feed(21).guidanceHold != nil)
  #expect(feed(22).guidanceHold == nil)
  _ = send(.stopFollowing, 22)
  _ = send(.cancel, 22)
  #expect(send(.confirm, 22).active?.guidance != nil)
  _ = send(.stopFollowing, 23)
  let free = send(.confirm, 23)
  #expect(free.active?.guidance == nil && free.active?.sections.count == 1)
  #expect(free.active?.id == first.active?.id)
}

@Test func guidanceOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let dir =
    env["GUIDANCE_REPLAY"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if env["GUIDANCE_REPLAY"] == nil { try? FileManager.default.removeItem(at: dir) } }
  let store = LocalStore(directory: dir)
  let journal = TripJournal(directory: dir)
  let records = RecordFile<Personal>(url: dir.appendingPathComponent("personal"))
  func maps() throws -> [SavedArea] { try store.library(now: epoch + 90, permitted: true) }
  for mode in env["REPLAY_MODE"].map({ [$0] }) ?? ["direct", "restart", "read"] {
    let c = FreeTripCoordinator(storage: journal)
    func send(_ event: TripInput, _ t: Double = 0) -> TripView { c.send(event, at: epoch + t) }
    switch mode {
    case "direct":
      let (book, area, route) = try fixture()
      try store.promote(area.chart, id: area.id, name: "Coast", pinned: false)
      try records.write(book)
      _ = send(.navigation(book, try maps(), WarningBoard()))
      let locate = send(.locate(.precise))
      _ = send(.fix(locate.ticket, fix(0)))
      let started = send(.follow(route, .precise))
      let section = try #require(started.active?.guidance)
      #expect(section.editions.count == 1 && started.helm?.target == section.target)
      #expect(throws: CoastError.self) {
        try store.remove(area.id, recoveryOnly: false, pinned: false)
      }
      #expect(throws: CoastError.self) { try store.protectGuidance(in: Personal()) }
      _ = send(.mob(UUID(), "Europe/Rome"), 1)
      for n in 1...2 {
        var next = area.chart
        next.downloaded = epoch + Double(n)
        next.revisions[0] = "new-\(n)"
        try store.promote(next, id: area.id, name: "Coast", pinned: false)
      }
      #expect(try maps().first?.guidedChart?.revisions == area.chart.revisions)
    case "restart":
      let book = try #require(try records.read())
      _ = send(.navigation(book, try maps(), WarningBoard()), 40)
      let cold = send(.foreground(.precise), 40)
      #expect(cold.interrupted && cold.active?.home == fix(0))
      #expect(cold.active?.guidance?.route.revisionID == book.current?.revisions.last?.id)
      let pin = try maps().first?.guidedEdition
      #expect(cold.active?.guidance?.editions.values.first == pin)
      #expect(cold.openMarks.count == 1)
      func feed(_ t: Double) -> TripView { send(.fix(cold.ticket, fix(t)), t) }
      _ = feed(41)
      #expect(feed(42).recoveryCount == 2)
      _ = send(.suspend, 43)
      let ready = send(.foreground(.precise), 50)
      for n in 51...53 {
        let t = Double(n)
        let state = send(.fix(ready.ticket, fix(t)), t)
        #expect(state.recoveryCount == n - 50 && state.interrupted)
        #expect(state.active?.segments.count == 1)
      }
      let resumed = send(.resume(.precise), 54)
      #expect(resumed.guidanceHold == nil && resumed.active?.segments.count == 2)
      let id = try #require(resumed.openMarks.first?.id)
      _ = send(.openMOB, 55)
      _ = send(.proposeClear(id), 55)
      _ = send(.confirmMOB(id), 55)
      _ = send(.stopFollowing, 56)
      let free = send(.confirm, 56)
      #expect(free.active?.guidance == nil)
      #expect(try maps().first?.guidedEdition == nil)
      let route = try #require(FollowRoute(book.plans[0], direction: .out))
      let again = send(.follow(route, .precise), 57)
      #expect(again.active?.sections.count == 2)
      #expect(again.active?.home == cold.active?.home && again.active?.id == cold.active?.id)
      _ = send(.proposeFinish, 58)
      #expect(send(.confirm, 58).completed == cold.active?.id)
    default:
      let final = send(.foreground(.precise), 90)
      #expect(final.history.count == 1 && !final.listening)
      let trip = try #require(final.history.first)
      #expect(trip.sections.count == 2 && trip.gaps.count == 1 && trip.meters == 0)
      #expect(trip.sections.first?.route.path == path && trip.sections.last?.end != nil)
      #expect(final.marks.first?.owner == trip.id)
      #expect(try maps().first?.guidedEdition == nil)
      #expect(try records.read()?.current != nil)
    }
  }
}

@Test func guidanceDraftAndFailure() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (book, area, route) = try fixture()
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: epoch + t) }
  _ = send(.navigation(book, [area], WarningBoard()))
  let attempt = send(.follow(route, .precise))
  _ = send(.cancel)
  #expect(send(.fix(attempt.ticket, fix(0))).active == nil)
  let free = send(.start(.precise))
  let point = Point(14.13, 40.05)
  let first = send(.fix(free.ticket, fix(0, point)))
  let mismatched = send(.follow(route, .precise))
  #expect(mismatched.offer?.mismatch == true && mismatched.active?.guidance == nil)
  let draft = try #require(route.fromBoat(point, retaining: 1))
  let canceled = try #require(send(.reviewBoat(draft)).offer)
  _ = send(.cancelFollow)
  #expect(send(.acceptFollow(canceled.id, [], false)).active?.guidance == nil)
  let moving = try #require(send(.reviewBoat(draft)).offer)
  _ = send(.fix(free.ticket, fix(5, Point(14.1303, 40.05))), 5)
  let db = try Database(dir.appendingPathComponent("trips"))
  try db.execute(
    "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
  let failed = send(.acceptFollow(moving.id, [], false), 5)
  #expect(failed.status == .paused && failed.active?.guidance == nil)
  try db.execute("DROP TRIGGER full")
  _ = send(.retry, 6)
  let followed = send(.acceptFollow(moving.id, [], false), 6)
  #expect(followed.active?.guidance?.route.path == draft.path)
  #expect(followed.active?.home == first.active?.home)
  let changed = try #require(send(.tripSpeed(9, "Europe/Rome"), 7).offer)
  #expect(changed.check.route.knots == 9 && followed.active?.guidance?.route.knots == nil)
  let timed = send(.acceptFollow(changed.id, [], false), 7)
  #expect(timed.active?.guidance?.route.knots == 9)
  #expect(
    timed.instrumentValues.map(\.title) == ["Speed", "Course", "Next", "Range", "Deviation", "ETA"])
  #expect(timed.instrumentValues[2].value == timed.active?.guidance?.target)
  #expect(send(.tick, 8).announcement == nil)
  #expect(book.current?.outbound == path)
}

@Test func guidanceEditionAndCorruption() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (book, area, route) = try fixture()
  let store = LocalStore(directory: dir)
  func install(_ revision: String, _ features: [Feature]) throws {
    var chart = area.chart
    chart.revisions[1] = revision
    chart.features = features
    try store.promote(chart, id: area.id, name: "Sea", pinned: false)
  }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: epoch + t) }
  func maps() throws -> [SavedArea] { try store.library(now: epoch + 1, permitted: true) }
  func update() throws -> TripView { send(.navigation(book, try maps(), WarningBoard()), 1) }
  try install("base", area.chart.features)
  _ = try update()
  let start = send(.follow(route, .precise), 1)
  let trip = send(.fix(start.ticket, fix(1)), 1)
  let first = try #require(trip.active?.guidance?.editions[area.id])
  try install("complete", area.chart.features)
  let current = try update()
  let adopted = try #require(current.active?.guidance?.editions[area.id])
  #expect(first != adopted)
  try install("missing", [])
  #expect(try update().guidanceHold == nil)
  let db = try Database(dir)
  try db.execute("UPDATE blocks SET data=x'00' WHERE id IN (SELECT revision FROM guided)")
  #expect(try update().guidanceHold != nil)
  try install(
    "closed",
    area.chart.features + [
      Feature(id: "pier", kind: "pier", paths: [[Point(14.13, 40.04), Point(14.13, 40.06)]])
    ])
  let block = try update()
  #expect(block.guidanceHold != nil && block.currentBoat != nil)
  #expect(block.liveIssues.contains(where: { $0.kind == .stop }))
}

@Test func guidanceStorageTurns() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let journal = TripJournal(directory: dir)
  let (book, area, _) = try fixture()
  let c = FreeTripCoordinator(storage: journal)
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: epoch + t) }
  let east = try #require(Geodesic(origin, path[1]))
  let north = try #require(Geodesic(path[1], path[2]))
  let a = east.point(at: east.meters - 250)
  let draft = try #require(FollowRoute(path: [a, path[1], north.point(at: 250)]))
  _ = send(.navigation(book, [area], WarningBoard()))
  let free = send(.start(.precise))
  func feed(_ time: Double, _ point: Point) -> TripView {
    send(.fix(free.ticket, fix(time, point)), time)
  }
  _ = feed(0, a)
  let offer = try #require(send(.reviewBoat(draft)).offer)
  _ = send(.acceptFollow(offer.id, [], false))
  _ = feed(5, east.point(at: east.meters - 90))
  _ = feed(8, east.point(at: east.meters - 38))
  let db = try Database(dir.appendingPathComponent("trips"))
  try db.execute(
    "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
  let failed = feed(11, north.point(at: 18))
  #expect(failed.status == .paused && failed.active?.guidance?.leg == 0)
  let advanced = feed(14, north.point(at: 47))
  #expect(advanced.active?.guidance?.leg == 1 && advanced.guidanceHold == nil)
  try db.execute("DROP TRIGGER full")
  let live = send(.retry, 15)
  #expect(live.active?.guidance?.leg == 1 && live.active?.segments.count == 2)
  let passed = feed(21, north.point(at: 275))
  #expect(passed.active?.guidance?.passed == true && passed.helm?.eta == "Passed")
  let cold = FreeTripCoordinator(storage: journal).send(.foreground(.precise), at: epoch + 55)
  #expect(cold.active?.guidance?.transitions.count == 2)
  #expect(cold.active?.openStop == nil && cold.interrupted)
}

@Test func guidanceScene() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let live = try c.helmExercise(hold: false)
  #expect(live.active?.guidance?.target == "Turn 1")
  #expect(
    live.stackedInstruments.map(\.title) == [
      "Next", "Range", "Deviation", "Speed", "Course", "ETA",
    ])
  #expect(live.instrumentSpeech.hasPrefix("Next Turn 1, Range"))
  #expect(live.instrumentSpeech.contains("Turn 1") && live.instrumentSpeech.contains("knots"))
  #expect(live.helm?.eta.contains(":") == true)
  #expect(live.guidanceHold == nil)
  let paused = c.send(.navigation(Personal(), [], WarningBoard()), at: live.now)
  #expect(paused.instrumentSpeech.contains("Reference only") && paused.currentBoat != nil)
}

@Test func guidanceWaitingAndStale() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (original, area, route) = try fixture()
  var book = original
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: epoch + t) }
  _ = send(.navigation(book, [area], WarningBoard()))
  let pending = send(.follow(route, .precise))
  try book.change([path[0], path[2]])
  _ = send(.navigation(book, [area], WarningBoard()))
  let free = send(.fix(pending.ticket, fix(0)))
  #expect(free.active != nil && free.active?.guidance == nil && free.message != nil)
  book.undo()
  let selected = try #require(FollowRoute(book.plans[0], direction: .out))
  _ = send(.navigation(book, [area], WarningBoard()))
  _ = send(.tick, 11)
  let wait = send(.follow(selected, .precise), 11)
  #expect(wait.status == .frozen)
  let guided = send(.fix(wait.ticket, fix(12)), 12)
  #expect(guided.active?.guidance != nil && guided.active?.segments.count == 2)
}

@Test func guidanceRestrictionDuringDownload() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (_, area, route) = try fixture()
  let queue = Downloads(
    directory: dir, now: { epoch }, available: { Int.max },
    display: { _, _, _ in throw CoastError.offline })
  try await queue.open()
  let bounds = try #require(area.chart.area)
  var layer = Supplement(
    subject: "Closure", bounds: bounds, downloaded: epoch,
    valid: DateInterval(start: epoch, duration: 86400))
  layer.urgent = "Entry prohibited"
  layer.items = [
    Feature(
      id: "wall", kind: "restricted_area", paths: [[Point(14.13, 40.04), Point(14.13, 40.06)]],
      tags: ["navigation": "no"])
  ]
  _ = try await queue.enqueue(bounds, window: RequestWindow(epoch), layers: [layer])
  let board = await queue.warnings()
  let check = try FollowCheck(route: route, at: epoch, areas: [area], board: board)
  #expect(!check.active.canReview)
  try await queue.wait()
}

@Test func detourWidth() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let journal = TripJournal(directory: dir)
  let c = FreeTripCoordinator(storage: journal, defaultDeviationNM: 0.12)
  let ticket = c.send(.start(.precise), at: epoch).ticket
  #expect(c.send(.fix(ticket, fix(0)), at: epoch).active?.deviationNM == 0.12)
  #expect(c.send(.deviationNM(0.0167), at: epoch).active?.deviationNM == 0.0167)
  for invalid in [0, -1, Double.nan, Double.infinity] {
    #expect(c.send(.deviationNM(invalid), at: epoch).active?.deviationNM == 0.0167)
  }
  _ = c.send(.mark, at: epoch)
  _ = c.send(.suspend, at: epoch)
  let cold = FreeTripCoordinator(storage: journal).send(.foreground(.precise), at: epoch + 10)
  #expect(cold.active?.deviationNM == 0.0167)
  let legacy = try FreeTrip(
    id: UUID(), first: TripEntry(saved: epoch, event: .begin(epoch, fix(0), "UTC")))
  #expect(legacy.deviationNM == 0.05)
}

@MainActor @Test func detourOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let dir =
    env["DETOUR_REPLAY"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if env["DETOUR_REPLAY"] == nil { try? FileManager.default.removeItem(at: dir) } }
  let store = LocalStore(directory: dir)
  let records = RecordFile<Personal>(url: dir.appendingPathComponent("personal"))
  let journal = TripJournal(directory: dir)
  for mode in env["REPLAY_MODE"].map({ [$0] }) ?? ["divert", "inspect"] {
    let c = FreeTripCoordinator(storage: journal)
    func send(_ event: TripInput, _ t: Double = 0) -> TripView { c.send(event, at: epoch + t) }
    if mode == "divert" {
      let (book, area, route) = try fixture()
      try store.promote(area.chart, id: area.id, name: "Coast", pinned: false)
      try records.write(book)
      let areas = try store.library(now: epoch, permitted: true)
      _ = send(.navigation(book, areas, WarningBoard()))
      let ticket = send(.follow(route, .precise)).ticket
      _ = send(.fix(ticket, fix(0)))
      _ = send(.deviationNM(0.04))
      let boat = Point(14.124, 40.0488)
      for t in [4.0, 9, 14] { _ = send(.fix(ticket, fix(t, boat)), t) }
      let first = try #require(send(.tick, 14).active)
      #expect(first.offCourse)
      let anchor = try #require(DetourAnchor(first))
      let section = try #require(first.guidance)
      let join = try #require(Rejoin(section: section, near: boat))
      let candidate = try join.check(
        section: section, fix: first.last, areas: areas,
        board: {
          var board = WarningBoard()
          board.now = epoch + 14
          return board
        }()
      ).route
      let cancelled = try #require(send(.detour(anchor, candidate), 14).offer)
      _ = send(.cancelFollow, 14)
      #expect(send(.acceptFollow(cancelled.id, [], false), 14).active?.sections.count == 1)
      let offer = try #require(send(.detour(anchor, candidate), 14).offer)
      let moved = Point(14.124, 40.049)
      _ = send(.fix(ticket, fix(16, moved)), 16)
      let db = try Database(dir.appendingPathComponent("trips"))
      try db.execute(
        "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
      let failed = send(.acceptFollow(offer.id, [], false), 16)
      #expect(failed.status == .paused && failed.active?.offCourse == true)
      #expect(failed.active?.sections.count == 1)
      try db.execute("DROP TRIGGER full")
      _ = send(.retry, 16)
      _ = send(.fix(ticket, fix(17, moved)), 17)
      let update = try #require(send(.detour(anchor, candidate), 17).offer)
      let switched = send(.acceptFollow(update.id, [], false), 17)
      #expect(switched.active?.sections.count == 2 && switched.active?.offCourse == false)
      #expect(send(.acceptFollow(update.id, [], false), 17).active?.sections.count == 2)
      #expect(send(.detour(anchor, candidate), 17).offer == nil)
      _ = send(.mob(UUID(), "Europe/Rome"), 18)
      _ = send(.suspend, 19)
    } else {
      let cold = send(.foreground(.precise), 20)
      let trip = try #require(cold.active)
      #expect(cold.interrupted && cold.openMarks.count == 1 && trip.home == fix(0))
      #expect(trip.sections.count == 2 && trip.sections.first?.route.path == path)
      #expect(trip.guidance?.route.path.suffix(2) == path.suffix(2))
      #expect(trip.deviationNM == 0.04 && !trip.offCourse && trip.gaps.count == 2)
      let area = try #require(try store.library(now: epoch + 20, permitted: true).first)
      #expect(trip.guidance?.editions[area.id] == area.guidedEdition && area.guidedEdition != nil)
      #expect(try records.read()?.current?.selection(.out) == path)
    }
  }
}

@Test func detourScenesAndStaleReview() throws {
  for home in [false, true] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
    let state = try c.detourExercise(home: home)
    let trip = try #require(state.active)
    let section = try #require(trip.guidance)
    #expect(section.route.direction == (home ? .home : .out))
    #expect(trip.offCourse && state.canDetour)
    #expect(section.target == "Turn 1" && state.instrumentSpeech.contains(section.target))
    #expect(state.deviationStatus.contains(section.target))
    let fix = try #require(state.currentBoat)
    let selection = try #require(Rejoin(section: section, near: fix.point))
    var tap = selection
    tap.select(selection.point)
    #expect(abs(tap.along - selection.along) < 0.001)
    let proposal = try selection.check(
      section: section, fix: fix, areas: [FreeTripCoordinator.detourArea],
      board: WarningBoard().forDetour(at: state.now))
    let anchor = try #require(DetourAnchor(trip))
    let review = c.send(.detour(anchor, proposal.route), at: state.now)
    let offer = try #require(review.offer)
    #expect(!offer.outdated && !review.deviationAlarm)
    #expect(offer.check.comparison(to: section).contains(where: { $0.contains("Keep") }))
    #expect(
      try !offer.check.detourConditions(
        original: section.route, areas: [FreeTripCoordinator.detourArea], now: state.now
      ).isEmpty)
    let moved = TripFix(
      point: Point(fix.point.lon + 0.0003, fix.point.lat), time: state.now + 2, error: 3)
    let stale = c.send(.fix(state.ticket, moved), at: moved.time)
    #expect(stale.offer?.outdated == true)
    _ = c.send(
      .fix(state.ticket, TripFix(point: fix.point, time: state.now + 4, error: 3)),
      at: state.now + 4)
    #expect(
      c.send(.acceptFollow(offer.id, [], false), at: state.now + 4).active?.sections.count == 1)
    let mob = c.send(.mob(UUID(), "Europe/Rome"), at: state.now + 4)
    #expect(mob.mobExpanded && !mob.deviationAlarm && mob.offer?.outdated == true)
  }
}

@MainActor @Test func detourDifferentBayAndInterveningTurn() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let journal = TripJournal(directory: dir)
  let c = FreeTripCoordinator(storage: journal)
  let first = try c.detourExercise(home: false)
  let trip = try #require(first.active)
  let section = try #require(trip.guidance)
  let anchor = try #require(DetourAnchor(trip))
  let board = WarningBoard().forDetour(at: first.now)
  let setup = DetourDestination(
    route: section.route, recordedHome: trip.home.point, start: trip.last.point, now: first.now)
  func send(_ event: TripInput, _ t: Double = 0) -> TripView { c.send(event, at: first.now + t) }
  func bay(_ point: Point) throws -> FollowRoute {
    let row = try setup.route(
      StopLink(id: "local", label: "Cala", place: point, water: point),
      areas: [FreeTripCoordinator.detourArea], board: board)
    return try #require(setup.proposal(row))
  }
  let distant = try bay(Point(8.937, 44.391))
  let cancelled = try #require(send(.detour(anchor, distant)).offer)
  _ = send(.cancelFollow)
  let alternative = try bay(Point(8.928, 44.4049))
  let offer = try #require(send(.detour(anchor, alternative)).offer)
  #expect(send(.acceptFollow(cancelled.id, [], false)).offer?.id == offer.id)
  let accepted = send(.acceptFollow(offer.id, [], false))
  let updated = try #require(accepted.active)
  #expect(
    updated.guidance?.route.path == alternative.path
      && updated.guidance?.route.back.last == trip.home.point)
  #expect(updated.sections.count == 2 && !updated.offCourse)
  #expect(updated.home == trip.home && updated.segments.count == 1)
  let old = try #require(DetourAnchor(updated))
  let current = try #require(updated.guidance)
  var join = try #require(Rejoin(section: current, near: trip.last.point))
  join.along = 80
  let proposed = try join.check(
    section: current, fix: trip.last, areas: [FreeTripCoordinator.detourArea], board: board)
  let pending = try #require(send(.detour(old, proposed.route)).offer)
  let line = try #require(Geodesic(alternative.path[0], alternative.path[1]))
  let advanced = send(
    .fix(first.ticket, TripFix(point: line.point(at: 96), time: first.now + 4, error: 3)), 4)
  #expect(advanced.offer?.outdated == true)
  #expect(send(.acceptFollow(pending.id, [], false), 4).active?.sections.count == 2)
}

@MainActor @Test func detourTurnInvalidatesJoin() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let first = try c.detourExercise(home: false)
  let trip = try #require(first.active)
  let section = try #require(trip.guidance)
  let anchor = try #require(DetourAnchor(trip))
  var join = try #require(Rejoin(section: section, near: trip.last.point))
  join.along = join.line.meters
  let check = try join.check(
    section: section, fix: trip.last, areas: [FreeTripCoordinator.detourArea],
    board: WarningBoard().forDetour(at: first.now))
  let offer = try #require(c.send(.detour(anchor, check.route), at: first.now).offer)
  let next = try #require(Geodesic(section.route.path[1], section.route.path[2]))
  var last = first
  for (index, position) in [
    join.line.point(at: join.line.meters - 85), join.line.point(at: join.line.meters - 20),
    next.point(at: 15), next.point(at: 45),
  ].enumerated() {
    let t = first.now + Double(index + 1) * 4
    last = c.send(.fix(first.ticket, TripFix(point: position, time: t, error: 3)), at: t)
  }
  #expect(last.active?.guidance?.leg == 1 && last.offer?.outdated == true)
  #expect(c.send(.acceptFollow(offer.id, [], false), at: last.now).active?.sections.count == 1)
  _ = c.send(.cancelFollow, at: last.now)
  #expect(c.send(.detour(anchor, check.route), at: last.now).offer == nil)
}

@MainActor @Test func detourRelaunchQuiet() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let journal = TripJournal(directory: dir)
  let original = FreeTripCoordinator(storage: journal)
  let first = try original.detourExercise(home: false)
  #expect(first.deviationAlarm && first.active?.offCourse == true)
  _ = original.send(.suspend, at: first.now + 1)
  let c = FreeTripCoordinator(storage: journal)
  let ready = c.send(.foreground(.precise), at: first.now + 20)
  #expect(ready.interrupted && ready.active?.offCourse == true && !ready.deviationAlarm)
  _ = c.send(
    .navigation(Personal(), [FreeTripCoordinator.detourArea], WarningBoard()), at: ready.now)
  for second in 1...3 {
    let t = ready.now + Double(second)
    let point = try #require(first.currentBoat?.point)
    let fresh = c.send(.fix(ready.ticket, TripFix(point: point, time: t, error: 3)), at: t)
    #expect(!fresh.deviationAlarm && fresh.interrupted && !fresh.canDetour)
  }
  let active = c.send(.resume(.precise), at: ready.now + 4)
  #expect(active.canDetour && active.active?.offCourse == true && !active.deviationAlarm)
  let point = try #require(first.active?.home.point)
  for second in [9.0, 10, 11] {
    let t = ready.now + second
    let update = c.send(.fix(active.ticket, TripFix(point: point, time: t, error: 3)), at: t)
    #expect(!update.deviationAlarm && update.active?.offCourse == true)
    #expect(update.announcement?.contains("Off course") != true)
  }
}

@MainActor @Test func arrivalConversionAndFailure() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let (book, area, route) = try fixture()
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  func send(_ action: TripInput, _ t: Double = 0) -> TripView { c.send(action, at: epoch + t) }
  _ = send(.navigation(book, [area], WarningBoard()))
  let ticket = send(.follow(route, .precise)).ticket
  #expect(send(.fix(ticket, fix(0))).canConfirmArrival)
  let db = try Database(dir.appendingPathComponent("trips"))
  try db.execute(
    "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
  let failed = send(.confirmArrival, 1)
  #expect(failed.active?.openStop == nil && failed.status == .paused)
  try db.execute("DROP TRIGGER full")
  _ = send(.retry, 2)
  _ = send(.fix(ticket, fix(3)), 3)
  let arrived = send(.confirmArrival, 4)
  #expect(arrived.active?.openStop?.fix == fix(3))
  #expect(arrived.active?.openStop?.arrival == true)
  #expect(arrived.announcement?.contains("Arrival confirmed") == true)
  #expect(send(.confirmArrival, 5).announcement == nil)
  #expect(send(.leave, 6).active?.openStop?.start == epoch + 4)
  let ordinary = send(.correctArrival, 7)
  #expect(ordinary.active?.openStop?.arrival == false && ordinary.guidanceHold != nil)
  #expect(send(.leave, 8).active?.openStop == nil)
  #expect(send(.mark, 14).active?.openStop?.fix == nil)
  _ = send(.fix(ticket, fix(16)), 16)
  let converted = send(.confirmArrival, 17)
  #expect(converted.active?.openStop?.fix == nil && converted.active?.openStop?.start == epoch + 14)
  #expect(converted.active?.stops.count == 2)
  #expect(!converted.controls.contains(.leave))
  _ = send(.correctArrival, 18)
  _ = send(.leave, 19)
  let timeOnly = send(.confirmArrival, 27)
  #expect(timeOnly.active?.openStop?.start == epoch + 27 && timeOnly.active?.openStop?.fix == nil)
  #expect(timeOnly.active?.openStop?.arrival == true && timeOnly.status == .frozen)
}

@MainActor @Test func arrivalAlarms() {
  var watch = AlarmWatch()
  let ahead = TripAlarm(
    id: "ahead", category: .navigation, title: "Closure", material: "a", leg: 1, blocking: true)
  let atBoat = TripAlarm(
    id: "contact", category: .hazard, title: "Reef", material: "b", contact: true)
  let live = watch.update(
    [ahead, atBoat], leg: 1, now: epoch, observation: epoch, muted: [], mob: false, complete: true,
    stopped: true)
  #expect(live.live.map(\.id) == ["contact"])
  #expect(live.later.map(\.id) == ["ahead"])
  #expect(live.cue == "At boat · Reef")
}

@MainActor @Test func arrivalOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let dir =
    env["ARRIVAL_REPLAY"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if env["ARRIVAL_REPLAY"] == nil { try? FileManager.default.removeItem(at: dir) } }
  let journal = TripJournal(directory: dir)
  let records = RecordFile<Personal>(url: dir.appendingPathComponent("personal"))
  let store = LocalStore(directory: dir)
  let modes = ["swim", "resume", "delete"]
  for mode in env["REPLAY_MODE"].map({ [$0] }) ?? modes {
    let coordinator = FreeTripCoordinator(storage: journal)
    func send(_ event: TripInput, _ seconds: Double) -> TripView {
      coordinator.send(event, at: epoch + seconds)
    }
    func maps() throws -> [SavedArea] { try store.library(now: epoch + 100, permitted: true) }
    switch mode {
    case "swim":
      let (book, area, route) = try fixture()
      try records.write(book)
      try store.promote(area.chart, id: area.id, name: "Coast", pinned: false)
      _ = send(.navigation(book, try maps(), WarningBoard()), 0)
      let ticket = send(.start(.precise), 0).ticket
      _ = send(.fix(ticket, fix(0)), 0)
      let followed = send(.follow(route, .precise), 0)
      #expect(followed.active?.guidance?.route.path == path)
      _ = send(.mark, 1)
      #expect(send(.confirmArrival, 2).active?.openStop?.start == epoch + 1)
      #expect(send(.correctArrival, 3).active?.openStop?.arrival == false)
      #expect(send(.leave, 4).active?.openStop == nil)
      let arrived = send(.confirmArrival, 5)
      #expect(arrived.active?.openStop?.fix == fix(0))
      func feed(_ seconds: Double, _ east: Double) -> TripView {
        let p = Point(origin.lon + east, origin.lat)
        return send(.fix(ticket, fix(seconds, p)), seconds)
      }
      _ = feed(6, 0.00001)
      _ = feed(7, -0.00001)
      #expect(feed(8, 0).active?.meters == 0)
      _ = feed(9, 0.0001)
      let moved = feed(10, 0.0002)
      #expect(moved.active?.reminder == true && moved.active?.openStop?.arrival == true)
      #expect(moved.active?.meters ?? 0 > 10)
      let boat = try #require(moved.currentBoat?.point)
      let storm = Notice(
        authority: "Test", series: "Test", identifier: "private123", issued: epoch, start: epoch,
        end: epoch + 120, kind: .marine, title: "Exercise", wording: "No bulletin copies",
        scope: "Port", credit: "Test", shapes: [.point(boat)])
      var board = WarningBoard()
      board.incidents[storm.id] = storm
      #expect(send(.navigation(book, try maps(), board), 10).alarmCue == "At boat · Exercise")
      let incident = send(.mob(UUID(), "Europe/Rome"), 11)
      #expect(incident.mobExpanded && incident.openMarks.count == 1)
      #expect(send(.proposeFinish, 12).confirmation == nil)
      let lost = send(.tick, 21)
      #expect(lost.status == .frozen && lost.active?.openStop?.arrival == true)
    case "resume":
      let book = try #require(try records.read())
      _ = send(.navigation(book, try maps(), WarningBoard()), 45)
      let cold = send(.foreground(.precise), 45)
      let id = try #require(cold.openMarks.first?.id)
      #expect(cold.interrupted && cold.active?.openStop?.arrival == true)
      #expect(cold.active?.openGap?.causes.contains(.unknown) == true)
      _ = send(.openMOB, 45)
      _ = send(.proposeClear(id), 45)
      _ = send(.confirmMOB(id), 45)
      let fixReady = send(.fix(cold.ticket, fix(46)), 46)
      #expect(fixReady.canResume && fixReady.active?.segments.count == 1)
      let resumed = send(.resume(.precise), 46)
      #expect(resumed.status == .recording && resumed.active?.segments.count == 2)
      #expect(resumed.active?.openStop?.start == epoch + 5 && resumed.guidanceHold != nil)
      #expect(resumed.active?.guidance?.leg == 0 && !resumed.canDetour)
      let left = send(.leaveUnguided, 47)
      #expect(left.active?.unguidedHome == true && left.active?.guidance == nil)
      #expect(left.active?.openStop == nil && left.status == .recording)
      #expect(send(.leaveUnguided, 48).active?.stops.last?.left == epoch + 47)
      _ = send(.proposeFinish, 50)
      #expect(send(.confirm, 51).completed == cold.active?.id)
    default:
      let view = send(.foreground(.precise), 70)
      let trip = try #require(view.history.first)
      #expect(view.history.count == 1 && trip.home == fix(0) && trip.sections.count == 1)
      #expect(trip.stops.map(\.arrival) == [false, true])
      #expect(trip.stops.last?.left == epoch + 47 && trip.sections.last?.end == epoch + 47)
      #expect(trip.meters > 10 && trip.moving > 0 && trip.elapsed(at: epoch + 70) == 51)
      #expect(trip.gaps.count == 1 && trip.interrupted(trip.stops[1]))
      #expect(view.marks.first?.owner == trip.id && trip.alarmEvents.first?.category == .weather)
      let plan = try #require(try records.read()?.current)
      #expect(trip.sections.first?.route.revisionID == plan.revisions.last?.id)
      #expect(plan.outbound == path)
      _ = send(.proposeDelete(trip.id), 71)
      #expect(send(.confirm, 72).history.isEmpty)
      #expect(try journal.readTrips().isEmpty)
      #expect(try records.read()?.current?.id == plan.id)
    }
  }
}

@MainActor @Test func planHomeOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let dir =
    env["HOME_REPLAY"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if env["HOME_REPLAY"] == nil { try? FileManager.default.removeItem(at: dir) } }
  let journal = TripJournal(directory: dir)
  let store = LocalStore(directory: dir)
  let records = RecordFile<Personal>(url: dir.appendingPathComponent("personal"))
  let berth = Point(origin.lon - 0.001, origin.lat)
  let bay = path[2]
  let via = [Point(14.16, 40.065)]
  for mode in env["REPLAY_MODE"].map({ [$0] }) ?? ["draft", "follow", "history"] {
    let c = FreeTripCoordinator(storage: journal)
    func send(_ action: TripInput, _ t: Double) -> TripView { c.send(action, at: epoch + t) }
    if mode == "draft" {
      let (book, area, _) = try fixture()
      try records.write(book)
      try store.promote(area.chart, id: area.id, name: "Coast", pinned: false)
    }
    let book = try #require(try records.read())
    let areas = try store.library(now: epoch + 140, permitted: true)
    let board = WarningBoard().advanced(to: epoch + 103)
    _ = send(.navigation(book, areas, board), mode == "draft" ? 0 : 120)
    switch mode {
    case "draft":
      let ticket = send(.start(.precise), 0).ticket
      _ = send(.fix(ticket, fix(0, berth)), 0)
      _ = send(.fix(ticket, fix(3)), 3)
      let route = try #require(FollowRoute(book.plans[0], direction: .out))
      _ = send(.follow(route, .precise), 3)
      _ = send(.fix(ticket, fix(100, bay)), 100)
      _ = send(.confirmArrival, 101)
      let state = send(.homeSettings(9, "Europe/Rome", epoch + 14400), 103)
      let stay = try #require(state.stay)
      #expect(stay.recordingHome == berth && stay.reviewedHome == origin && stay.clock == nil)
      let draft = try stay.search(
        from: #require(state.currentBoat), recordingStart: false, via: via, later: true,
        areas: areas, board: board)
      #expect(draft.route.path.last == origin && draft.departure == epoch + 1903)
      #expect(send(.homeDraft(draft), 103).active?.homeDraft?.via == via)
      #expect(send(.reviewHome, 104).homeReview != nil)
    case "follow":
      let cold = send(.foreground(.precise), 120)
      #expect(cold.interrupted && cold.homeReview == nil && cold.stay?.via == via)
      _ = send(.fix(cold.ticket, fix(121, bay)), 121)
      _ = send(.resume(.precise), 121)
      let offer = try #require(send(.reviewHome, 122).homeReview)
      let home = send(.followHome(offer.id, []), 123)
      #expect(home.active?.sections.count == 2 && home.active?.openStop == nil)
      #expect(home.active?.guidance?.route.projectedDeparture == epoch + 123)
      #expect(home.active?.guidance?.route.path.last == origin)
      #expect(home.active?.guidance?.route.deadline == epoch + 14400)
      #expect(home.active?.guidance?.target == "Turn 1")
      _ = send(.proposeFinish, 124)
      #expect(send(.confirm, 125).completed == cold.active?.id)
    default:
      let view = send(.foreground(.precise), 141)
      let trip = try #require(view.history.first)
      #expect(view.history.count == 1 && trip.home.point == berth)
      #expect(trip.sections.map(\.route.direction) == [.out, .home])
      #expect(trip.stops.last?.left == epoch + 123 && trip.homeDraft == nil)
      #expect(trip.segments.count >= 2 && trip.gaps.count >= 1)
      _ = send(.proposeDelete(trip.id), 142)
      #expect(send(.confirm, 143).history.isEmpty)
      #expect(try records.read()?.current?.outbound == path)
    }
  }
}
