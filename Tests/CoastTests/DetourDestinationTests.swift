import Foundation
import Testing

@testable import Coast

private let time = Date(timeIntervalSince1970: 1_783_674_000)
private let port = Point(11.3, 40.2)
private let boat = Point(11.31, 40.215)
private let bay = Point(11.3, 40.27)
private let stop = StopLink(id: "picked", label: "Water point", place: bay, water: bay)

private func maps(_ blocks: [Feature] = []) -> [SavedArea] {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = time
  chart.features =
    [Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])] + blocks
  return [SavedArea(id: UUID(), name: "Bay", chart: chart)]
}

private func board() -> WarningBoard {
  var result = WarningBoard()
  result.now = time
  return result
}

private func original(_ direction: Course) throws -> FollowRoute {
  var book = Personal()
  let areas = maps()
  try book.start("Original", points: [port, Point(11.4, 40.2), Point(11.5, 40.25)])
  try book.addReturn(reverse: true)
  let clock = TripTiming(
    homeZone: "Europe/Rome", departure: time, knots: 9, stay: 3600, deadline: time + 18000)
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.plans[0]), timing: clock, areas: areas, board: board())
  book = try preview.applying(to: book, areas: areas, board: board())
  for side in [Course.home, .out] {
    book.openPassage(book.passageID, side)
    let review = try PassageResult(book, areas: areas, board: board())
    try book.approve(review, current: review)
  }
  return try #require(FollowRoute(book.plans[0], direction: direction))
}

@Test func detourDestinationBay() throws {
  let base = try original(.out)
  let setup = DetourDestination(route: base, recordedHome: boat, start: boat, now: time)
  let row = try setup.route(stop, areas: maps(), board: board())
  #expect(row.out.path == [boat, bay])
  #expect(row.back.path == [bay, port])
  #expect(row.timing.knots == 9 && row.timing.stay == 3600)
  #expect(row.timing.deadline == time + 18000)
  #expect(row.schedule.margin != nil)
  let route = try #require(setup.proposal(row))
  #expect(route.back == row.back.path)
  #expect(route.path == row.out.path)
  #expect(route.zone == base.zone && route.boat == base.boat)
  #expect(route.requiresReview)
  #expect(base.path.first == port)
}

@Test func detourDestinationHomeward() throws {
  let base = try original(.home)
  var setup = DetourDestination(route: base, recordedHome: boat, start: boat, now: time)
  #expect(!setup.ready)
  setup.purpose = .stop
  let untimed = try setup.route(stop, areas: maps(), board: board())
  #expect(untimed.schedule.home == nil)
  #expect(setup.proposal(untimed) == nil)
  setup.minutes = "0"
  let row = try setup.route(stop, areas: maps(), board: board())
  #expect(row.schedule.home != nil && row.schedule.margin != nil)
  #expect(row.back.path == [bay, port])
  #expect(setup.proposal(row)?.direction == .out)
  setup.purpose = .endpoint
  let final = try setup.route(stop, areas: maps(), board: board())
  #expect(final.schedule.home == nil && final.schedule.margin == nil)
  #expect(final.schedule.arrival != nil && final.timing.deadline == nil)
  #expect(final.back.path.isEmpty && final.backFailure == nil)
  #expect(setup.proposal(final)?.direction == .home)
}

@Test func detourDestinationApproachOnly() throws {
  let barrier = Feature(
    id: "gate", kind: "restriction", paths: [[Point(10.9, 40.24), Point(12.1, 40.24)]],
    tags: ["bearing:from": "90", "bearing:to": "270", "navigation": "no"])
  let base = try original(.out)
  var setup = DetourDestination(route: base, recordedHome: port, start: boat, now: time)
  for blocked in [true, false] {
    if !blocked { setup.home = Point(12.2, 40.3) }
    let areas = maps(blocked ? [barrier] : [])
    let row = try setup.route(stop, areas: areas, board: board())
    #expect(row.schedule.margin == nil)
    let route = try #require(setup.proposal(row))
    #expect(route.returnFailure == (blocked ? "Return blocked" : "Return unavailable"))
    let check = try FollowCheck(route: route, at: time, areas: areas, board: board())
    #expect(check.accepted(reviewed: true) == nil)
    #expect(check.accepted(reviewed: true, outwardOnly: true) != nil)
  }
}

@MainActor @Test func detourDestinationUnlistedAndSuperseded() async throws {
  let route = try #require(FollowRoute(path: [port, Point(11.5, 40.7)])?.speed(9, zone: "UTC"))
  let setup = DetourDestination(route: route, recordedHome: port, start: boat, now: time)
  #expect(setup.home == port)
  let areas = maps([Feature(id: "far", kind: "anchorage", paths: [[Point(11.6, 40.32)]])])
  let chart = areas[0].chart
  var book = Personal()
  try book.start("Independent draft", points: [port, boat])
  let panel = BayPanel(
    book: book, chart: chart, areas: areas, board: board(),
    scope: BayScope(bounds: Bounds(boat, bay)))
  defer { panel.close() }
  panel.setup = BaySetup(setup)
  panel.scope.all = true
  panel.scope.maximum = 45
  await panel.settled()
  #expect(panel.hits.map(\.id) == ["far"])
  panel.confirm("far", at: Point(11.6, 40.32))
  let first = try #require(panel.pick(boat))
  #expect(panel.routes[first.id] == nil)
  panel.confirm(first.id, at: bay)
  let second = try #require(panel.pick(bay))
  panel.confirm(second.id, at: bay)
  await panel.settled()
  #expect(panel.routes[first.id] == nil)
  #expect(panel.routes[second.id]?.back.path == [bay, port])
  #expect(panel.group("far") == .outside && panel.group(second.id) == .matches)
  #expect(throws: PlotError.self) { try panel.offer(second.id) }
  panel.reload(book: Personal(), chart: chart, areas: [], board: board())
  await panel.settled()
  #expect(panel.routes.isEmpty && panel.setup.diversion?.start == boat)
  #expect(book.current?.path(.out) == [port, boat])
  #expect(book.gems.isEmpty)
}

private func channel(_ shape: NoticeShape) -> WarningBoard {
  var evidence = board()
  let closure = Notice(
    authority: "Test port", series: "Local", identifier: "Gate", issued: time,
    start: time, end: time + 86400, kind: .closure, title: "Gate", wording: "Closed",
    scope: "", credit: "Fixture", shapes: [shape])
  evidence.incidents[closure.id] = closure
  return evidence
}

@Test func testDetourReplanSameDestinationAroundClosure() throws {
  let base = try original(.out)
  let areas = maps()
  let evidence = channel(.line([Point(11.38, 40.19), Point(11.38, 40.25)]))
  let fix = TripFix(point: boat, time: time, error: 4)
  let before = try FollowCheck(route: base, at: time, areas: areas, board: evidence)
  #expect(!before.active.canReview)
  let preview = try base.replan(from: fix, areas: areas, board: evidence)
  #expect(preview.active.canReview && preview.route.path.first == boat)
  #expect(!preview.route.generated.isEmpty)
  #expect(
    preview.route.path.last == base.path.last && preview.route.destination == base.destination)
  #expect(preview.route.back == base.back && preview.returnBlocked)
  #expect(preview.route.width == base.width && preview.route.boat == base.boat)
  #expect(preview.route.knots == base.knots && preview.route.deadline == base.deadline)
  #expect(preview.arrival != nil && preview.schedule.home == nil)
  #expect(preview.accepted(outwardOnly: true) == nil)
  #expect(preview.accepted(reviewed: true) == nil)
  #expect(preview.accepted(reviewed: true, outwardOnly: true) != nil)
  #expect(base.path.first == port && base.generated.isEmpty)
}

@Test func testDetourReplanRefusesUncheckedStart() throws {
  let base = try original(.home)
  let fix = TripFix(point: boat, time: time, error: 4)
  let areas = maps()
  #expect(throws: RejoinFailure.self) {
    try base.replan(from: fix, areas: areas, board: channel(.point(Point(11.31002, 40.215))))
  }
  #expect(throws: RejoinFailure.self) {
    try base.replan(from: fix, areas: [], board: board())
  }
  #expect(throws: RejoinFailure.self) {
    try base.replan(
      from: TripFix(point: boat, time: time - 11, error: 4), areas: areas, board: board())
  }
  let result = try base.replan(from: fix, via: [bay], areas: areas, board: board())
  #expect(result.route.path == [boat, bay, port] && result.route.direction == .home)
  #expect(result.route.generated.isEmpty && result.back == nil)
}
