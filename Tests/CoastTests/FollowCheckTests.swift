import Foundation
import Testing

@testable import Coast

private let start = Date(timeIntervalSince1970: 1_783_674_000)
private let a = Point(11.1, 40.1)
private let b = Point(11.2, 40.1)
private let c = Point(11.3, 40.1)

private func charts(_ extra: [Feature] = [], age: Double = 0) -> [SavedArea] {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = start - age
  chart.features =
    [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ] + extra
  return [SavedArea(id: UUID(), name: "Bay", chart: chart)]
}

private func board(_ date: Date = start) -> WarningBoard {
  var result = WarningBoard()
  result.now = date
  return result
}

@Test func followCheckPair() throws {
  var book = Personal()
  try book.start("Bay", points: [a, b, c])
  try book.addReturn(reverse: true)
  let clock = TripTiming(homeZone: "Europe/Rome", departure: start, knots: 9, stay: 3600)
  let areas = charts()
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.plans[0]), timing: clock, areas: areas, board: board())
  book = try preview.applying(to: book, areas: areas, board: board())
  func approve() throws {
    let review = try PassageResult(book, areas: areas, board: board())
    try book.approve(review, current: review)
  }
  try approve()
  #expect(FollowRoute(book.plans[0], direction: .home) == nil)
  book.openPassage(book.passageID, .out)
  try approve()
  let route = try #require(FollowRoute(book.plans[0], direction: .out))
  let back = try #require(FollowRoute(book.plans[0], direction: .home))
  let late = start + 1800
  let check = try FollowCheck(route: route, at: late, areas: areas, board: board(late))
  #expect(check.difference == 1800)
  #expect(check.accepted() != nil)
  #expect(
    try FollowCheck(route: back, at: late, areas: areas, board: board(late)).accepted()?.path == [
      c, b, a,
    ])
  var warnings = board(late)
  let closure = Notice(
    authority: "Port", series: "Test", identifier: "Gate", issued: start,
    start: check.arrival! + 3600, end: start + 30000, kind: .closure, title: "Channel",
    wording: "Closed", scope: "Port", credit: "Test", shapes: [.point(c)])
  warnings.incidents[closure.id] = closure
  let blocked = try FollowCheck(route: route, at: late, areas: areas, board: warnings)
  #expect(!check.sameEvidence(as: blocked))
  #expect(blocked.summary.hasPrefix("Return blocked"))
  #expect(blocked.accepted(reviewed: true) == nil)
  #expect(blocked.accepted(reviewed: true, outwardOnly: true)?.returnBlocked == true)
  let faster = try #require(route.speed(12, zone: "Europe/Rome"))
  #expect(try !FollowCheck(route: faster, at: late, areas: areas, board: warnings).returnBlocked)
  #expect(book.plans[0].selectedTime == clock)
  try book.change([a, Point(11.21, 40.1), c])
  #expect(!route.current(in: book))
  #expect(FollowRoute(book.plans[0], direction: .out) == nil)
}

@Test func followCheckMovingOriginAndStale() throws {
  let initial = try #require(FollowRoute(path: [a, b, c]))
  let first = try FollowCheck(route: initial, at: start, areas: charts(), board: board())
  #expect(first.accepted() == nil)
  let reviewed = try #require(first.accepted(reviewed: true))
  let saved = try JSONDecoder().decode(FollowRoute.self, from: JSONEncoder().encode(reviewed))
  let later = start + 8 * 86400
  let stale = try FollowCheck(route: saved, at: later, areas: charts(), board: board(later))
  #expect(stale.needsReview)
  let renewed = try #require(stale.accepted(reviewed: true))
  #expect(
    try FollowCheck(route: renewed, at: later, areas: charts(), board: board(later)).accepted()
      != nil)
  #expect(
    try FollowCheck(route: renewed, at: later, areas: charts(age: 1), board: board(later))
      .needsReview)
  let pier = Feature(id: "wall", kind: "pier", paths: [[Point(11.25, 40), Point(11.25, 41)]])
  let blocked = try FollowCheck(route: saved, at: start, areas: charts([pier]), board: board())
  #expect(blocked.heldLegs == [2])
  #expect(blocked.accepted(reviewed: true) == nil)
  let boat = Point(11.15, 40.1)
  let draft = try #require(saved.fromBoat(boat, retaining: 1))
  #expect(draft.path == [boat, b, c])
  #expect(saved.path == [a, b, c])
  #expect(draft.requiresReview)
  #expect(
    try FollowCheck(route: draft, at: start, areas: [], board: board()).accepted(reviewed: true)
      == nil)
}

@Test func followCheckSelectiveConsent() throws {
  var book = Personal()
  try book.start("Bay", points: [a, b, c])
  var edits = BoatReview(book.plans[0], proposed: nil)
  edits.edit(.airDraft, "4")
  book.plans[0].work?.draftBoat = edits.boat
  let review = try PassageResult(book, areas: charts(), board: board())
  try book.approve(review, current: review)
  let route = try #require(FollowRoute(book.plans[0], direction: .out))
  func spans(_ revision: String) -> [SavedArea] {
    charts(
      [11.15, 11.25].enumerated().map { i, x in
        Feature(
          id: "span-\(i)", kind: "opening", paths: [[Point(x, 40), Point(x, 41)]], parts: [0],
          clearance: ClearanceRecord(
            kind: .overhead, id: "span-\(i)", revision: i == 0 ? "a" : revision, reference: "LAT",
            metres: 3, uncertainty: 0, adjustments: []))
      })
  }
  let first = try FollowCheck(route: route, at: start, areas: spans("a"), board: board())
  #expect(first.pending.count == 2)
  #expect(first.accepted(reviewed: true, estimates: Set(first.pending.keys.prefix(1))) == nil)
  let approved = try #require(first.accepted(reviewed: true, estimates: Set(first.pending.keys)))
  let second = try FollowCheck(route: approved, at: start, areas: spans("b"), board: board())
  #expect(second.pending.count == 1)
  #expect(second.heldLegs == [2])
  #expect(second.changes.contains { $0.contains("Leg 2") })
}

@Test func followCheckUnknownTiming() throws {
  let route = try #require(FollowRoute(path: [a, b, c]))
  var warnings = board()
  let notice = Notice(
    authority: "Port", series: "Test", identifier: "Gate", issued: start, start: start + 18000,
    end: start + 30000, kind: .closure, title: "Channel", wording: "Closed", scope: "Port",
    credit: "Test", shapes: [.point(c)])
  warnings.incidents[notice.id] = notice
  let areas = charts()
  let untimed = try FollowCheck(route: route, at: start, areas: areas, board: warnings)
  #expect(!untimed.active.canReview)
  #expect(untimed.accepted(reviewed: true) == nil)
  let fast = try #require(route.speed(9, zone: "Europe/Rome"))
  let before = try FollowCheck(route: fast, at: start, areas: areas, board: warnings)
  let later = try FollowCheck(route: fast, at: start + 1, areas: areas, board: warnings)
  #expect(before.active.canReview)
  #expect(before.sameEvidence(as: later))
  let slow = try #require(route.speed(8, zone: "Europe/Rome"))
  let changed = try FollowCheck(route: slow, at: start, areas: areas, board: warnings)
  #expect(!before.sameEvidence(as: changed))
}

@Test func followCheckProjectedDeparture() throws {
  let route = try #require(FollowRoute(path: [a, b, c]))
  let timed = try #require(route.speed(9, zone: "Europe/Rome"))
  let effective = start - 20
  let projected = try FollowCheck(route: timed, at: effective, areas: charts(), board: board())
  let accepted = try #require(projected.accepted(reviewed: true))
  #expect(accepted.acceptedAt == start)
  #expect(accepted.projectedDeparture == effective)
  let gap = try FollowCheck(route: accepted, at: effective, areas: [], board: board())
  #expect(gap.arrival == nil)
  #expect(gap.summary.contains("ETA unavailable"))
}
