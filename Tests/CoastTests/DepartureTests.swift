import Foundation
import Testing

@testable import Coast

private let morning = Date(timeIntervalSince1970: 1_783_674_000)  // 10 July 2026, 09 UTC
private let a = Point(0, 0)
private let b = Point(18 * 1852 / 6_378_137.0 * 180 / .pi, 0)

private func trip(_ shift: Double = 0, speed: Double? = 9, stay: Double? = 10800) -> TripTiming {
  TripTiming(
    homeZone: "Europe/Rome", departure: morning + shift, knots: speed, stay: stay,
    deadline: morning + 32400)
}

@Test func departureSchedule() throws {
  let path = [a, Point(0.1, 0), b]
  func run(_ t: TripTiming, _ back: [Point] = [b, a]) -> Schedule {
    Schedule(out: path, home: back, timing: t)
  }
  let plan = run(trip())
  #expect(abs(plan.outNM! - 18) < 0.000001)
  #expect(abs(plan.arrival!.timeIntervalSince(morning) - 7200) < 0.001)
  #expect(abs(plan.leave!.timeIntervalSince(morning) - 18000) < 0.001)
  #expect(abs(plan.home!.timeIntervalSince(morning) - 25200) < 0.001)
  #expect(abs(plan.limit!.timeIntervalSince(morning) - 25200) < 0.001)
  #expect(plan.marginLabel == "+120 min spare")
  #expect(run(trip(1800)).marginLabel == "+90 min spare")
  #expect(run(trip(9000)).marginLabel == "−30 min late")
  #expect(run(trip(7220)).marginLabel == "<1 min late")
  #expect(run(trip(7180)).marginLabel == "<1 min spare")
  #expect(Schedule.marginText(0) == "0 min")
  #expect(run(trip(stay: nil)).leave == nil)
  #expect(run(trip(stay: nil)).limit != nil)
  #expect(run(trip(stay: 0)).leave == plan.arrival)
  for speed: Double? in [nil, 0, -1, .infinity, .nan] {
    let s = run(trip(speed: speed))
    #expect(s.arrival == nil && s.limit == nil && s.outNM != nil)
  }
  for back in [[], [b], [a, b]] {
    let s = run(trip(), back)
    #expect(s.home == nil && s.limit == nil && s.repair != nil)
    #expect(s.arrival == plan.arrival)
    #expect((s.homeSeconds != nil) == (back.count == 2))
  }
  #expect(run(trip(), [b, Point(0.1, 0.1), a]).home! > plan.home!)
}

@Test func departureCivilMinutes() throws {
  let format = ISO8601DateFormatter()
  func utc(_ time: String) -> Date { format.date(from: "2026-" + time + ":00Z")! }
  var entry = DepartureEntry(trip(), now: morning)
  #expect(entry.departure == utc("07-10T11:00"))
  #expect(TideClock("Europe/Athens").wall(morning + 7200) == utc("07-10T14:00"))
  entry.deadline = utc("07-11T01:00")
  entry.changeDay(utc("03-29T00:00"))
  #expect(entry.deadline == utc("03-30T01:00"))
  #expect(entry.rows.count == 46)
  entry.departure = utc("03-29T02:15")
  #expect(entry.resolve(entry.departure).isEmpty)
  entry.changeDay(utc("10-25T00:00"))
  #expect(entry.resolve(entry.departure) == [utc("10-25T00:15"), utc("10-25T01:15")])
  #expect(entry.rows.count == 50)
  entry.pick(utc("10-25T01:15"))
  #expect(entry.rows.count == 51 && entry.rows == entry.rows.sorted())
  entry.pick(utc("10-25T01:30"))
  #expect(entry.rows.count == 50)
  entry.zone = "Europe/Athens"
  #expect(entry.departure == utc("10-25T02:30"))
  #expect(entry.instant != utc("10-25T01:30"))
  let midnight = Schedule(
    out: [a, b], home: [],
    timing: TripTiming(homeZone: "Europe/Rome", departure: utc("07-10T21:30"), knots: 10.8))
  #expect(abs(midnight.arrival!.timeIntervalSince(utc("07-10T23:10"))) < 0.001)
}

private let port = Point(11.1, 40.1)
private let delta: Double = {
  var lo = 0.0
  var hi = 0.5
  for _ in 0..<60 {
    let mid = (lo + hi) / 2
    if Geodesic(port, Point(port.lon + mid, port.lat))!.nm < 9 { lo = mid } else { hi = mid }
  }
  return hi
}()
private let cape = Point(port.lon + delta, port.lat)
private let bay = Point(port.lon + delta * 2, port.lat)
private func seed() throws -> Personal {
  var book = Personal()
  try book.start("Test", points: [port, cape, bay])
  try book.addReturn(reverse: true)
  return book
}
private func coast() -> SavedArea {
  var chart = Snapshot()
  chart.downloaded = morning - 7200
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.features = [
    Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
  ]
  chart.revisions = ["first", "chart"]
  return SavedArea(id: UUID(), name: "Bay", chart: chart)
}
private func reports(_ start: Double = 22500, _ end: Double = 36000) -> WarningBoard {
  var board = WarningBoard()
  board.now = morning - 3600
  let notice = Notice(
    authority: "Port", series: "Test", identifier: "Gate", issued: board.now,
    start: morning + start, end: morning + end, kind: .closure, title: "Channel", wording: "Closed",
    scope: "Port", credit: "Test", shapes: [.point(cape)])
  board.incidents[notice.id] = notice
  return board
}

@Test func departureCrossings() throws {
  let book = try seed()
  let areas = [coast()]
  func compare(_ shift: Double, _ board: WarningBoard) throws -> DeparturePreview {
    try DeparturePreview(
      book, version: PassageVersion(book.current!), timing: trip(shift), areas: areas, board: board)
  }
  let first = try compare(0, reports())
  #expect(first.out.canReview && first.back.canReview && first.limit?.canReview == false)
  #expect(first.schedule.marginLabel == "+120 min spare")
  let later = try compare(1800, reports())
  #expect(!later.back.canReview && later.limit?.canReview == false)
  #expect(later.headline?.hasPrefix("Return blocked") == true)
  let short = reports(21000, 22200)
  #expect(try !compare(0, short).back.canReview)
  #expect(try compare(1800, short).back.canReview)
  #expect(try compare(0, short).limit?.canReview == true)
  #expect(book.current?.timing == nil)
  #expect(throws: PlotError.self) { try first.applying(to: book, areas: areas, board: short) }
}

@Test func departureReview() throws {
  var book = try seed()
  let areas = [coast()]
  let board = reports()
  func apply(_ timing: TripTiming) throws {
    let preview = try DeparturePreview(
      book, version: PassageVersion(book.current!), timing: timing, areas: areas, board: board)
    book = try preview.applying(to: book, areas: areas, board: board)
  }
  func review() throws -> PassageResult { try PassageResult(book, areas: areas, board: board) }
  try apply(trip())
  let home = try review()
  try book.approve(home, current: home)
  #expect(book.current?.revisions.isEmpty == true)
  book.openPassage(book.passageID, .out)
  let out = try review()
  try book.approve(out, current: out)
  #expect(book.current?.revisions.count == 1)
  try apply(trip(1800))
  #expect(try review().hold != nil)
  book.undo()
  #expect(book.current?.timing == trip())
  try apply(trip(-60))
  let confirm = try review()
  #expect(confirm.confirmTime)
  let stale = try PassageResult(book, areas: areas, board: reports(21000, 22200))
  #expect(throws: PlotError.self) { try book.approve(confirm, current: stale) }
  try book.approve(confirm, current: confirm)
  #expect(book.current?.revisions.count == 2)
  try apply(trip(-4000))
  #expect(try review().hold != nil)
  book.discard()
  #expect(book.current?.timing == trip(-60))
}

@MainActor @Test func departurePanelRace() async throws {
  let book = try seed()
  let panel = try DeparturePanel(book, areas: [coast()], board: reports())
  await panel.wait()
  #expect(panel.clock.zone == nil && panel.rows.isEmpty)
  panel.clock.zone = "Europe/Rome"
  panel.speed = "9"
  panel.stay = "180"
  panel.clock.deadline = TideClock("Europe/Rome").wall(morning + 32400)
  panel.clock.pick(morning)
  await panel.wait()
  #expect(panel.focus?.schedule.marginLabel == "+120 min spare")
  panel.search(.out)
  panel.clock.pick(morning + 1020)
  #expect(panel.focus == nil)
  panel.clock.pick(morning + 1800)
  await panel.wait()
  #expect(panel.focus?.schedule.marginLabel == "+90 min spare")
  #expect(panel.focus?.back.canReview == false && panel.detour == nil)
  #expect(panel.results.count == 48)
  panel.speed = "nan"
  await panel.wait()
  #expect(panel.invalid && panel.focus?.schedule.arrival == nil)
  panel.close()
  #expect(book.current?.timing == nil)
}

private struct Offline: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Unexpected transport")
    throw CoastError.offline
  }
}

@Test func departureReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let path = env["TIME_REPLAY"], let mode = env["REPLAY_MODE"] else { return }
  let url = URL(fileURLWithPath: path)
  let queue = Downloads(
    directory: url, transport: Offline(), now: { morning - 3600 }, link: { .offline })
  if mode == "seed" {
    let area = coast()
    try LocalStore(directory: url).promote(area.chart, id: area.id, name: area.name, pinned: false)
  }
  try await queue.open()
  var book = await queue.personal
  let areas = await queue.areas
  let board = await queue.warnings()
  func preview(_ value: Personal, _ shift: Double = 0) throws -> DeparturePreview {
    try DeparturePreview(
      value, version: PassageVersion(value.current!), timing: trip(shift), areas: areas,
      board: board)
  }
  switch mode {
  case "seed":
    book = try seed()
    try await queue.savePersonal(book)
    _ = try preview(book)
  case "apply", "undo":
    #expect(book.current?.timing == nil)
    _ = try await queue.use(preview(book))
  case "restore":
    #expect(book.current?.timing == trip())
    book.undo()
    try await queue.savePersonal(book)
  case "review", "pair", "confirm":
    let result = try PassageResult(book, areas: areas, board: board)
    if mode == "confirm" { #expect(result.confirmTime) }
    book = try await queue.approvePassage(result)
    if mode == "review" {
      #expect(book.current?.revisions.isEmpty == true)
      book.openPassage(book.passageID, .out)
      try await queue.savePersonal(book)
    } else if mode == "pair" {
      #expect(book.current?.revisions.count == 1)
      _ = try await queue.use(preview(book, 1800))
    } else {
      try await queue.remove(areas[0].id)
    }
  case "reuse":
    let history = try #require(book.current?.revisions)
    #expect(history.count == 2 && history[0].id != history[1].id)
    #expect(history[0].schedule.marginLabel == "+120 min spare")
    #expect(history[1].schedule.marginLabel == "+90 min spare")
    let version = history[0].version
    let trial = try DeparturePreview(
      book, version: version, timing: version.timing!, areas: areas, board: board)
    #expect(!trial.out.canReview)
    _ = try await queue.use(trial)
  case "loss":
    #expect(book.current?.timing == trip())
    #expect(book.current?.selectedTime == trip(1800))
    #expect(try PassageResult(book, areas: areas, board: board).hold != nil)
    book.undo()
    #expect(book.current?.timing == trip(1800))
    #expect(book.current?.revisions.count == 2)
  default: Issue.record("Unknown mode")
  }
}

@Test func departureEarlierSingleDirection() throws {
  var book = Personal()
  try book.start("Bay", points: [port, cape, bay])
  let first = PassageVersion(book.current!)
  let maps = [coast()]
  let board = reports()
  func review() throws {
    let value = try PassageResult(book, areas: maps, board: board)
    try book.approve(value, current: value)
  }
  try book.addReturn(reverse: true)
  let pair = try DeparturePreview(
    book, version: PassageVersion(book.current!), timing: trip(), areas: maps, board: board)
  book = try pair.applying(to: book, areas: maps, board: board)
  try review()
  book.openPassage(book.passageID, .out)
  try review()
  let earlier = try DeparturePreview(
    book, version: first, timing: trip(-60), areas: maps, board: board)
  book = try earlier.applying(to: book, areas: maps, board: board)
  #expect(book.current?.path(.home).isEmpty == true)
  #expect(book.current?.home.count == 3)
  try review()
  #expect(book.current?.revisions.count == 2)
  #expect(book.current?.home.isEmpty == true)
}

@MainActor @Test func departureMovedHome() async throws {
  var book = try seed()
  let timing = TripTiming(
    homeZone: "Europe/Rome", departure: morning, knots: 9, stay: 0, deadline: morning + 32400,
    origin: port, stop: bay)
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.current!), timing: timing, areas: [], board: reports())
  book = try preview.applying(to: book, areas: [], board: reports())
  try book.change([bay, cape, Point(23.642, 37.937)], shared: .both)
  let value = try PassageResult(book, areas: [], board: reports())
  #expect(value.preview?.schedule.arrival == nil)
  let panel = try DeparturePanel(book, areas: [], board: reports())
  await panel.wait()
  #expect(panel.homes == ["Europe/Athens"])
  #expect(panel.clock.instant == nil)
  panel.clock.zone = "Europe/Athens"
  #expect(panel.clock.instant == morning - 3600)
  #expect(panel.clock.limit == morning + 28800)
  #expect(book.current?.timing == timing)
  panel.close()
}

@Test func departureDeadlineFoldAndOffsetLabels() {
  var entry = DepartureEntry(trip(), now: morning)
  let wall = ISO8601DateFormatter().date(from: "2026-10-25T02:15:00Z")!
  entry.deadline = wall
  #expect(entry.limit == nil)
  entry.pick(wall - 3600, deadline: true)
  #expect(entry.limit == wall - 3600)
  entry.deadline = ISO8601DateFormatter().date(from: "2026-03-29T02:15:00Z")
  #expect(entry.limit == nil)
  let t = TripTiming(
    homeZone: "Europe/Rome", departure: morning, knots: 9, stopZone: "Europe/Athens")
  let label = t.label(morning + 7200, atStop: true)
  #expect(label.contains("13:00") && label.contains("14:00"))
  #expect(t.label(morning + 59.99).contains("11:00"))
  #expect(trip().label(morning, atStop: true).contains("unknown"))
}

@Test func departureHeadlandScene() throws {
  for minute in [0, 17, 30] {
    let exercise = try DepartureExercise(minute: minute)
    let result = try PassageResult(exercise.book, areas: [exercise.area], board: exercise.board)
    let row = try #require(result.preview)
    #expect(row.out.canReview)
    #expect(row.back.canReview == (minute == 0))
    #expect(row.limit?.canReview == false)
    #expect(row.schedule.marginLabel == "+\(120-minute) min spare")
  }
}

@MainActor @Test func departureRowRetention() async throws {
  let exercise = try DepartureExercise(minute: 17)
  let panel = try DeparturePanel(exercise.book, areas: [exercise.area], board: exercise.board)
  await panel.wait()
  #expect(panel.results.count == 49)
  panel.clock.pick(morning + 1800)
  #expect(panel.results.count == 48)
  #expect(panel.focus?.timing.departure == morning + 1800)
  panel.stay = "0"
  #expect(panel.focus == nil)
  await panel.wait()
  #expect(panel.focus?.schedule.marginLabel == "+270 min spare")
  panel.close()
}

@Test func departureStaleAndFailedSelection() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let area = coast()
  let store = LocalStore(directory: folder)
  try store.promote(area.chart, id: area.id, name: area.name, pinned: false)
  let queue = Downloads(
    directory: folder, transport: Offline(), now: { morning - 3600 }, link: { .offline })
  try await queue.open()
  var book = try seed()
  let maps = await queue.areas
  let board = await queue.warnings()
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.current!), timing: trip(9000), areas: maps, board: board)
  try await queue.savePersonal(book)
  book = try await queue.use(preview)
  await #expect(throws: PlotError.self) { try await queue.use(preview) }
  let home = try PassageResult(book, areas: maps, board: board)
  book = try await queue.approvePassage(home)
  book.openPassage(book.passageID, .out)
  try await queue.savePersonal(book)
  let out = try PassageResult(book, areas: maps, board: board)
  let file = folder.appendingPathComponent("personal")
  let previous = try Data(contentsOf: file)
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
  defer {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
  }
  await #expect(throws: (any Error).self) { try await queue.approvePassage(out) }
  #expect(try Data(contentsOf: file) == previous)
  #expect(await queue.personal.current?.revisions.isEmpty == true)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
  var chart = area.chart
  chart.revisions = ["new", "chart"]
  try store.promote(chart, id: area.id, name: area.name, pinned: false)
  await #expect(throws: PlotError.self) { try await queue.approvePassage(out) }
  let latest = try PassageResult(book, areas: await queue.areas, board: board)
  book = try await queue.approvePassage(latest)
  #expect(book.current?.revisions.first?.schedule.marginLabel == "−30 min late")
}

@Test func departureOneMinuteAndMissingDetail() throws {
  let book = try seed()
  let area = coast()
  let version = PassageVersion(book.current!)
  let row = try DeparturePreview(
    book, version: version, timing: trip(840), areas: [area], board: reports())
  #expect(
    row.back.issues.contains {
      $0.exit == morning + 22440 && $0.reason.contains("1 min before start")
    })
  #expect(row.back.canReview)
  var chart = area.chart
  chart.features.append(Feature(id: "pier", kind: "pier", paths: [[cape]]))
  for charts in [[], [SavedArea(id: area.id, name: "Test", chart: chart)]] {
    let blocked = try DeparturePreview(
      book, version: version, timing: trip(), areas: charts, board: reports())
    #expect(blocked.headline != nil)
    #expect(blocked.schedule.marginLabel == "+120 min spare")
    let draft = try blocked.applying(to: book, areas: charts, board: reports())
    let review = try PassageResult(draft, areas: charts, board: reports())
    #expect(review.hold != nil && !review.active.canReview)
  }
}

@Test func departureOnlyChangedDirection() throws {
  var book = try seed()
  let areas = [coast()]
  let board = reports()
  func result() throws -> PassageResult { try PassageResult(book, areas: areas, board: board) }
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.current!), timing: trip(), areas: areas, board: board)
  book = try preview.applying(to: book, areas: areas, board: board)
  try book.approve(result(), current: result())
  book.openPassage(book.passageID, .out)
  try book.approve(result(), current: result())
  let old = book.current!.home
  book.openPassage(book.passageID, .home)
  try book.change([bay, Point(cape.lon, 40.12), port])
  let updated = try result()
  #expect(updated.readyToReplace && !updated.confirmTime)
  #expect(book.current?.home == old)
  try book.approve(result(), current: result())
  #expect(book.current?.home != old)
  #expect(book.current?.revisions.count == 2)
}

@MainActor @Test func fuelBoatReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: env["FUEL_ROOT"] ?? NSTemporaryDirectory())
    .appendingPathComponent(env["FUEL_ROOT"] == nil ? UUID().uuidString : "boat")
  defer { if env["FUEL_ROOT"] == nil { try? FileManager.default.removeItem(at: root) } }
  let modes = env["FUEL_MODE"].map { [$0] } ?? ["write", "approve", "correct", "reopen"]
  for mode in modes {
    let queue = Downloads(
      directory: root, transport: Offline(), now: { morning - 3600 }, link: { .offline })
    if mode == "write" {
      let area = coast()
      try LocalStore(directory: root).promote(
        area.chart, id: area.id, name: area.name, pinned: false)
    }
    try await queue.open()
    let areas = await queue.areas
    let board = await queue.warnings()
    var book = await queue.personal
    switch mode {
    case "write":
      book = try seed()
      let boat = BoatProfile(
        label: "Private-7A29", beam: 3, speed: 9, rate: 24, capacity: 92, engineCount: 2)
      try book.saveBoat(boat)
      try book.saveBoat(BoatProfile(beam: 4, speed: 7))
      try book.setWidth(PassageWidth(beam: nil, extra: 1))
      try await queue.savePersonal(book)
      let panel = try DeparturePanel(book, areas: areas, board: board)
      await panel.wait()
      panel.clock.zone = "Europe/Rome"
      panel.clock.pick(morning)
      panel.stay = "180"
      panel.fuel = FuelInputs(reserve: "40", price: "2", currency: "EUR")
      let review = BoatReview(
        boat: panel.version.boat, speed: panel.speed, width: panel.version.width, proposed: boat)
      panel.applyBoat(review.boat, speed: review.speed, width: try #require(review.width))
      await panel.wait()
      let row = try #require(panel.current)
      #expect(abs((row.estimate.bring ?? 0) - 136) < 1e-7)
      #expect(row.out.width.extra == 1 && row.back.width.beam == 3)
      _ = try await queue.use(row)
    case "approve":
      for side in [Course.home, .out] {
        book.openPassage(book.passageID, side)
        try await queue.savePersonal(book)
        let result = try PassageResult(book, areas: areas, board: board)
        book = try await queue.approvePassage(result)
      }
      let panel = try DeparturePanel(book, areas: areas, board: board)
      await panel.wait()
      panel.rate = "23"
      let review = BoatReview(
        boat: panel.version.boat, speed: panel.speed, width: panel.version.width,
        proposed: book.boats[1])
      panel.applyBoat(review.boat, speed: review.speed, width: try #require(review.width))
      await panel.wait()
      let row = try #require(panel.current)
      #expect(row.timing.knots == 7 && row.version.boat.fuel.rate == "23")
      #expect(row.out.width.beam == 4 && row.back.width.beam == 4)
      #expect(!panel.canCorrectFuel)
      _ = try await queue.use(row)
    case "correct":
      let panel = try DeparturePanel(book, areas: areas, board: board)
      panel.switchToSelected(true)
      await panel.wait()
      panel.rate = "24,03"
      let save = try panel.fuelCorrection()
      var changed = book.boats[0]
      changed.rate = 90
      let library = Downloads(
        directory: root, transport: Offline(), now: { morning - 3600 }, link: { .offline })
      try await library.open()
      _ = try await library.changeBoat(from: book.boats[0], to: changed)
      _ = try await library.changeBoat(from: changed, to: nil)
      let file = root.appendingPathComponent("personal")
      let original = try Data(contentsOf: file)
      let files = FileManager.default
      try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
      defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
      await #expect(throws: (any Error).self) { try await queue.saveComparison(save) }
      try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      #expect(try Data(contentsOf: file) == original)
      book = try await queue.saveComparison(save)
      #expect(book.boats.count == 1)
      await #expect(throws: PlotError.stale) { try await queue.saveComparison(save) }
      try await queue.remove(areas[0].id)
    case "reopen":
      let trip = try #require(book.current)
      #expect(areas.isEmpty && trip.revisions.count == 2)
      #expect(trip.revisions.first?.version.boat.profile?.engineCount == 2)
      #expect(trip.revisions.last?.version.boat.profile?.rate == 24)
      #expect(trip.revisions.first?.estimate?.summary.contains("€192") == true)
      #expect(trip.revisions.last?.estimate?.summary.contains("€192.24") == true)
      #expect(PassageVersion(trip).boat.profile == book.boats.first)
      try #require(!trip.outbound.isEmpty)
      book.discard()
      #expect(PassageVersion(book.current!).boat.fuel.rate == "24,03")
      try book.start("Another", points: [port])
      #expect(PassageVersion(book.current!).boat == TripBoat())
    default: Issue.record("Unknown replay mode")
    }
  }
}
