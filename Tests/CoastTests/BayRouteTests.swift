import Foundation
import Testing

@testable import Coast

private let port = Point(11.3, 40.2)
private let eleven = Date(timeIntervalSince1970: 1_735_729_200)
private let stop = Geodesic(port, Point(11.3, 40.5))!.point(at: 4.5 * 1852)
private let target = StopLink(id: "visit", label: "Cala", place: stop, water: stop)
private let day = TripTiming(
  homeZone: "UTC", departure: eleven, knots: 9, stay: 10800, deadline: eleven + 18000)

private func saved(_ blocks: [Feature] = []) -> [SavedArea] {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = eleven - 3600
  chart.features =
    [Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])] + blocks
  return [SavedArea(id: UUID(), name: "Bay", chart: chart)]
}

private func board(_ closure: Notice? = nil) -> WarningBoard {
  var result = WarningBoard()
  result.now = eleven - 3600
  if let closure { result.incidents[closure.id] = closure }
  return result
}

private func version(_ turn: Point) throws -> PassageVersion {
  var draft = Personal()
  try draft.start("Original", points: [port, stop])
  try draft.addReturn(reverse: false)
  try draft.change([stop, turn, port])
  return PassageVersion(try #require(draft.current))
}

@Test func bayRouteLimitAndDiversion() throws {
  var lo = 11.3
  var hi = 11.5
  for _ in 0..<52 {
    let p = Point((lo + hi) / 2, (stop.lat + port.lat) / 2)
    if Geodesic(port, p)!.nm + Geodesic(p, stop)!.nm < 9 { lo = p.lon } else { hi = p.lon }
  }
  let turn = Point(hi, (stop.lat + port.lat) / 2)
  let gate = Notice(
    authority: "Port", series: "Local", identifier: "1", issued: eleven - 4000,
    start: eleven + 15000, end: eleven + 18000, kind: .closure, title: "Closed", wording: "",
    scope: "", credit: "Port", shapes: [.point(turn)])
  let old = try version(turn)
  func compare(_ start: Point, home: Point?, fresh: Bool = false) throws -> BayRoute {
    try BayRoute(
      start: start, home: home, stop: target, original: old, fresh: fresh, timing: day,
      width: PassageWidth(), boat: TripBoat(), areas: saved(), board: board(gate))
  }
  let row = try compare(port, home: port)
  #expect(row.back.path == [stop, turn, port])
  #expect(row.out.path == [port, stop])
  #expect(row.back.canReview)
  #expect(row.limit?.canReview == false)
  #expect(abs(try #require(row.schedule.margin) - 1800) < 0.00001)
  #expect(abs(try #require(row.schedule.leave).timeIntervalSince(eleven) - 12600) < 0.00001)
  #expect(row.summary.contains { $0.contains("blocked at limit") })
  #expect(row.timing.label(row.schedule.arrival).contains("11:30"))
  #expect(row.timing.label(row.schedule.leave).contains("14:30"))
  #expect(row.timing.label(row.schedule.home).contains("15:30"))
  #expect(row.timing.label(row.schedule.limit).contains("15:00"))
  #expect(row.schedule.marginLabel == "+30 min spare")
  #expect(row.visit?.samples.first?.time == row.schedule.arrival)
  let fresh = try compare(port, home: port, fresh: true)
  #expect(fresh.back.path == [stop, port])
  let other = Point(11.4, 40.1)
  let diversion = try compare(other, home: port)
  #expect(diversion.back.path == [stop, port])
  #expect(diversion.schedule.home != nil)
  #expect(Schedule(out: diversion.out.path, home: diversion.back.path, timing: day).home == nil)
  let unknown = try compare(port, home: nil)
  #expect(unknown.schedule.margin == nil && unknown.schedule.outSeconds != nil)
}

@Test func bayRouteOneWayMissingReturnAndSpeed() throws {
  let barrier = Feature(
    id: "gate", kind: "restriction", paths: [[Point(10.9, 40.24), Point(12.1, 40.24)]],
    tags: ["bearing:from": "90", "bearing:to": "270", "navigation": "no"])
  func compare(_ timing: TripTiming) throws -> BayRoute {
    try BayRoute(
      start: port, home: port, stop: target, original: nil, fresh: false, timing: timing,
      width: PassageWidth(), boat: TripBoat(), areas: saved([barrier]), board: board())
  }
  let row = try compare(day)
  #expect(row.out.path == [port, stop])
  #expect(row.schedule.outSeconds != nil)
  #expect(row.back.path.isEmpty)
  #expect(row.schedule.margin == nil)
  #expect(row.schedule.limit == nil)
  #expect(row.backFailure?.contains("Return blocked") == true)
  let untimed = try compare(TripTiming(homeZone: "UTC", departure: eleven, knots: nil))
  #expect(untimed.out.path == row.out.path)
  #expect(untimed.schedule.outSeconds == nil)
  #expect(untimed.summary.contains { $0.contains("Time unknown") })
}

@Test func bayRouteInvalidPoints() throws {
  let width = try PassageWidth(beam: 3, extra: 2)
  let pier = Feature(
    id: "pier", kind: "breakwater",
    paths: [[Point(11.299, stop.lat + 0.00001), Point(11.301, stop.lat + 0.00001)]])
  #expect(throws: StopError.self) {
    try BayRoute.checkWater(stop, width: width, areas: saved([pier]), board: board())
  }
  #expect(throws: StopError.self) {
    try BayRoute.checkWater(stop, width: width, areas: [], board: board())
  }
}

@Test func bayRouteRetimesAndRebuildsBothWays() throws {
  let gate = Notice(
    authority: "Port", series: "Local", identifier: "1", issued: eleven - 4000,
    start: eleven + 3600, end: eleven + 7200, kind: .closure, title: "Closed", wording: "",
    scope: "", credit: "Port", shapes: [.line([Point(11.24, 40.24), Point(11.36, 40.24)])])
  let old = try version(Point(11.4, 40.2))
  func compare(_ departure: Date) throws -> BayRoute {
    let timing = TripTiming(
      homeZone: "UTC", departure: departure, knots: 9, stay: 10800, deadline: eleven + 18000,
      stopZone: "Europe/London", stop: Point(12, 41))
    return try BayRoute(
      start: port, home: port, stop: target, original: old, fresh: true, timing: timing,
      width: PassageWidth(), boat: TripBoat(), areas: saved(), board: board(gate))
  }
  let early = try compare(eleven)
  let late = try compare(eleven + 3600)
  #expect(early.timing.stopZone != "Europe/London")
  #expect(early.out.path == [port, stop])
  #expect(late.out.path.count > 2)
  #expect((late.schedule.outSeconds ?? 0) > 2700)
  #expect(late.turns[.out]?.isEmpty == false)
  #expect(late.back.path == [stop, port])
  #expect((late.schedule.margin ?? 0) < 0)
  #expect(old.back.count == 3)
  #expect(late.paired(at: late.out.path[1]).first == "Separate positions")
}

@Test func bayRouteRetainsOnlyManualTurnsInOrder() throws {
  let bend = Point(11.29, 40.22)
  let manual = Point(11.31, 40.24)
  let first = Point(11.32, 40.235)
  let second = Point(11.32, 40.23)
  var draft = Personal()
  try draft.start("Original", points: [port, bend, manual, stop])
  try draft.addReturn(reverse: false)
  try draft.change([stop, first, bend, second, port])
  draft.plans[0].work?.generated = [.out: [1], .home: [2]]
  let version = PassageVersion(try #require(draft.current))
  let row = try BayRoute(
    start: port, home: port, stop: target, original: version, fresh: false, timing: day,
    width: PassageWidth(), boat: TripBoat(), areas: saved(), board: board())
  #expect(row.out.path == [port, manual, stop])
  #expect(row.back.path == [stop, first, second, port])
  #expect(version.out == [port, bend, manual, stop])
  #expect(row.turns[.out]?.isEmpty == true)
}

@Test func bayRouteUnknownCoverageAndHomeDoNotSuppressOutward() throws {
  let row = try BayRoute(
    start: port, home: Point(12.1, 40.5), stop: target, original: nil, fresh: false, timing: day,
    width: PassageWidth(), boat: TripBoat(), areas: saved(), board: board())
  #expect(row.backFailure?.contains("Missing detail") == true)
  #expect(row.schedule.outSeconds != nil)
  #expect(row.schedule.margin == nil)
  #expect(row.summary.contains("Forecast gaps"))
  #expect(row.summary.contains { $0.contains("Width unchecked") })
  #expect(row.details.contains { $0.contains("Depth unchecked") })
  #expect(row.paired(at: port).contains("Return path unavailable"))
}
