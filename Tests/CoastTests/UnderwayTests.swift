import Foundation
import Testing

@testable import Coast

private struct UnderwayFixture {
  let start = Date(timeIntervalSince1970: 1_800_010_800)
  let a = Point(11.1, 40.1), b = Point(11.3, 40.1), c = Point(11.3, 40.3)
  let area: SavedArea
  var book = Personal()
  var board = WarningBoard()

  init() throws {
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 40), Point(12, 41))
    chart.downloaded = start
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    area = SavedArea(id: UUID(), name: "Bay", chart: chart)
    board.now = start
    try book.start("Bay", points: [a, b, c])
    try book.addReturn(reverse: true)
    let clock = TripTiming(
      homeZone: "Europe/Rome", departure: start, knots: 9, stay: 10800, deadline: start + 9 * 3600)
    let preview = try DeparturePreview(
      book, version: PassageVersion(book.plans[0]), timing: clock, areas: [area], board: board)
    book = try preview.applying(to: book, areas: [area], board: board)
    for course in [Course.home, .out] {
      book.openPassage(book.passageID, course)
      let review = try PassageResult(book, areas: [area], board: board)
      try book.approve(review, current: review)
    }
  }

  func projection(_ route: FollowRoute, hold: String? = nil, closure: Bool = false) throws
    -> Underway
  {
    let now = start + 3600
    let point = Geodesic(route.path[0], route.path[1])!.point(at: 4.5 * 1852)
    let helm = HelmReadings(
      path: route.path, leg: 0, fix: TripFix(point: point, time: now, error: 1),
      now: now, knots: route.knots, homeZone: route.zone!, hold: hold)
    var updated = board
    updated.now = now
    if closure {
      let notice = Notice(
        authority: "Port", series: "Test", identifier: "Gate", issued: now,
        start: start + 5 * 3600, end: start + 10 * 3600, kind: .closure, title: "Channel",
        wording: "Closed", scope: "Port", credit: "Test", shapes: [.point(b)])
      updated.incidents[notice.id] = notice
    }
    let check = try FollowCheck(route: route, at: now - 1800, areas: [area], board: updated)
    return Underway(
      route: route, helm: helm, check: check, now: now, areas: [area], blocked: check.returnBlocked)
  }
}

@Test func guidanceUnderwayElapsedOnce() throws {
  var fixture = try UnderwayFixture()
  let route = try #require(FollowRoute(fixture.book.plans[0], direction: .out))
  let saved = try #require(route.savedSchedule)
  let preserved = try JSONDecoder().decode(FollowRoute.self, from: JSONEncoder().encode(route))
  try fixture.book.change([fixture.a, fixture.c])
  let live = try fixture.projection(preserved)
  #expect(abs(try #require(live.arrival).timeIntervalSince(saved.arrival!) - 1800) < 0.001)
  #expect(abs(try #require(live.leave).timeIntervalSince(saved.leave!) - 1800) < 0.001)
  #expect(abs(try #require(live.home).timeIntervalSince(saved.home!) - 1800) < 0.001)
  #expect(abs(try #require(live.margin) - saved.margin! + 1800) < 0.001)
  #expect(preserved.savedSchedule == saved)
  let held = try fixture.projection(route, hold: "Off course")
  #expect(held.arrival == nil && held.home == nil && held.margin == nil)
  let blocked = try fixture.projection(route, closure: true)
  #expect(blocked.arrival == live.arrival && blocked.status == "Return blocked")
  #expect(blocked.changes.contains { $0.label.contains("Channel") })
}

@Test func guidanceUnderwayHomeCountsRemainingOnly() throws {
  let fixture = try UnderwayFixture()
  let route = try #require(FollowRoute(fixture.book.plans[0], direction: .home))
  let live = try fixture.projection(route)
  let home = try #require(live.home)
  let duration = try #require(route.savedSchedule?.homeSeconds)
  #expect(abs(home.timeIntervalSince(fixture.start) - duration - 1800) < 0.001)
  #expect(live.leave == nil)
  #expect(live.margin == route.deadline?.timeIntervalSince(home))
}
