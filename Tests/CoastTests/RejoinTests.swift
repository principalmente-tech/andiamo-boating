import Foundation
import Testing

@testable import Coast

private let time = Date(timeIntervalSince1970: 1_780_000_000)
private let boat = Point(8.78, 40)
private let fix = TripFix(point: boat, time: time, error: 5)
private let start = Point(9.22, 39.99)
private let bend = Point(9.22, 40.01)
private let final = Point(9.4, 40.01)
private let pier = Feature(id: "pier", kind: "pier", paths: [[Point(9, 39.98), Point(9, 40.02)]])

private func sea(_ features: [Feature] = [pier]) -> [SavedArea] {
  var chart = Snapshot()
  chart.area = Bounds(Point(8, 39), Point(10, 41))
  chart.downloaded = time
  chart.features =
    [
      Feature(id: "coast", kind: "coastline", paths: [[Point(8, 39), Point(8, 41)]])
    ] + features
  return [SavedArea(id: UUID(), name: "Local", chart: chart)]
}

private func board() -> WarningBoard {
  var value = WarningBoard()
  value.now = time
  return value
}

private func active(withDraft: Bool = false) throws -> GuidedSection {
  var book = Personal()
  try book.start("Bay", points: [start, bend, final])
  try book.addReturn(reverse: true)
  let clock = TripTiming(
    homeZone: "Europe/Rome", departure: time, knots: 9, stay: 60, deadline: time + 86_400)
  let areas = sea()
  let preview = try DeparturePreview(
    book, version: PassageVersion(book.plans[0]), timing: clock, areas: areas, board: board())
  book = try preview.applying(to: book, areas: areas, board: board())
  if withDraft {
    var edits = BoatReview(book.plans[0], proposed: nil)
    edits.edit(.airDraft, "4")
    book.plans[0].work?.draftBoat = edits.boat
  }
  book.plans[0].work?.generated = [.out: [1]]
  for side in [Course.home, .out] {
    book.openPassage(book.passageID, side)
    let review = try PassageResult(book, areas: areas, board: board())
    try book.approve(review, current: review)
  }
  let route = try #require(FollowRoute(book.plans[0], direction: .out))
  let approved = try FollowCheck(route: route, at: time, areas: areas, board: board())
  return GuidedSection(
    route: try #require(approved.accepted()), start: TripFix(point: start, time: time, error: 2),
    estimates: [], originalEditions: [:], initialLeg: 0)
}

@Test func testRejoinPierAndRetainedBends() throws {
  let section = try active()
  var join = try #require(Rejoin(section: section, near: boat))
  #expect(join.target == "Turn 1")
  #expect(join.along > 0 && join.along < join.line.meters)
  for atEnd in [false, true] {
    if atEnd { join.along = join.line.meters }
    let check = try join.check(section: section, fix: fix, areas: sea(), board: board())
    #expect(check.active.canReview)
    #expect(check.route.path.first == boat)
    let index = try #require(check.route.path.firstIndex(of: join.point))
    #expect(index >= 2)
    #expect(check.route.generated.contains(1))
    let retained = atEnd ? index : index + 1
    #expect(check.route.generated.contains(retained))
    #expect(
      Array(check.route.path[index...]) == (atEnd ? [bend, final] : [join.point, bend, final]))
    #expect(check.route.direction == .out && check.route.destination == section.route.destination)
    #expect(check.back?.path == [final, bend, start])
    #expect(check.schedule.margin != nil)
    #expect(check.accepted() == nil)
    #expect(check.accepted(reviewed: true) != nil)
  }
}

@Test func testRejoinEditAndRetimedClosure() throws {
  let section = try active()
  var join = try #require(Rejoin(section: section, near: final))
  join.select(Point(9.21, 40))
  #expect(join.point != final && join.line.project(join.point).along < join.line.meters)
  let edit = Point(8.85, 40.05)
  join.via = [edit]
  let old = try join.check(section: section, fix: fix, areas: sea(), board: board())
  #expect(old.route.path.contains(edit))
  var warnings = board()
  let notice = Notice(
    authority: "Port", series: "Test", identifier: "Gate", issued: time,
    start: time + 6000, end: time + 20000, kind: .closure, title: "Channel", wording: "Closed",
    scope: "", credit: "Test", shapes: [.point(final)])
  warnings.incidents[notice.id] = notice
  let changed = try join.check(section: section, fix: fix, areas: sea(), board: warnings)
  #expect(!changed.active.canReview)
  #expect(changed.accepted(reviewed: true, outwardOnly: true) == nil)
  #expect(section.route.path == [start, bend, final])
}

@Test func testRejoinStaleCoincidentAndMissing() throws {
  var section = try active()
  let join = try #require(Rejoin(section: section, near: boat))
  for invalid in [
    TripFix(point: join.point, time: time, error: 2),
    TripFix(point: boat, time: time - 11, error: 5),
  ] {
    #expect(throws: RejoinFailure.self) {
      try join.check(section: section, fix: invalid, areas: sea(), board: board())
    }
  }
  #expect(throws: RejoinFailure.self) {
    try join.check(section: section, fix: fix, areas: [], board: board())
  }
  section.transitions.append(GuidedTurn(leg: 1, fix: fix, confirmed: true, passed: false))
  #expect(throws: RejoinFailure.self) {
    try join.check(section: section, fix: fix, areas: sea(), board: board())
  }
}

@Test func testRejoinSeparateReturnConsent() throws {
  let section = try active(withDraft: true)
  var join = try #require(Rejoin(section: section, near: boat))
  join.along = join.line.meters
  func areas(_ revision: String) -> [SavedArea] {
    sea([
      pier,
      Feature(
        id: "bridge", kind: "opening", paths: [[Point(9.3, 39), Point(9.3, 41)]], parts: [0],
        clearance: ClearanceRecord(
          kind: .overhead, id: "bridge", revision: revision, reference: "LAT", metres: 3,
          uncertainty: 0, adjustments: [])),
    ])
  }
  let check = try join.check(section: section, fix: fix, areas: areas("A"), board: board())
  #expect(check.pending.count == 1)
  #expect(check.pendingBack.count == 1)
  let out = Set(check.pending.keys)
  let both = out.union(check.pendingBack.keys)
  #expect(check.accepted(reviewed: true, estimates: out) == nil)
  let route = try #require(check.accepted(reviewed: true, estimates: both))
  let same = try FollowCheck(route: route, at: time, areas: areas("A"), board: board())
  #expect(same.pending.isEmpty && same.pendingBack.isEmpty)
  let updated = try FollowCheck(route: route, at: time, areas: areas("B"), board: board())
  #expect(updated.pending.count == 1 && updated.pendingBack.count == 1)
  #expect(updated.accepted(reviewed: true, estimates: both) == nil)
}

@Test func testRejoinReturnGapRequiresApproachOnly() throws {
  let section = try active()
  var join = try #require(Rejoin(section: section, near: boat))
  join.along = join.line.meters
  let area = sea()[0]
  var chart = area.chart
  chart.holes = [Bounds(Point(9.21, 39.98), Point(9.23, 39.995))]
  let maps = [SavedArea(id: area.id, name: area.name, chart: chart)]
  let check = try join.check(section: section, fix: fix, areas: maps, board: board())
  #expect(check.active.canReview)
  #expect(check.summary.hasPrefix("Return unavailable"))
  #expect(check.schedule.margin == nil)
  #expect(check.accepted(reviewed: true) == nil)
  #expect(check.accepted(reviewed: true, outwardOnly: true) != nil)
}
