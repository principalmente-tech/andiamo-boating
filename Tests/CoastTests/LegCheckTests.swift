import Foundation
import Testing

@testable import Coast

private let eastward = [Point(8, 40), Point(10, 40)]
private let testTime = Date(timeIntervalSince1970: 1_700_000_000)

private func message(_ action: NoticeAction = .issue) -> Notice {
  Notice(
    authority: "Harbor", series: "Exercise", identifier: action.rawValue,
    issued: testTime - (action == .issue ? 300 : 90),
    start: testTime + (action == .issue ? 0 : 1_000_000), end: nil,
    kind: action == .issue ? .navigation : .closure, title: "Notice", wording: "", scope: "",
    credit: "", shapes: [.line([Point(9, 39), Point(9, 41)])], action: action,
    references: action == .issue ? [] : ["issue"])
}

@Test func testLegCheckFutureIncidentWithoutMembership() throws {
  var log = WarningLog()
  log.events = [message(), message(.update)]
  func board() -> WarningBoard { log.board([:], windows: [:], now: testTime) }
  #expect(board().passageNotices.contains { $0.kind == .closure })
  var cancel = message(.cancel)
  cancel.issued = testTime - 1
  cancel.start = testTime
  log.events.append(cancel)
  #expect(board().passageNotices.isEmpty)
}

// GeographicLib WGS84 at the apex. Straight chart interpolation would
// miss the entire proposed area and report the wrong distance.
@Test func testLegCheckGeodesicPreview() throws {
  let proposal = Bounds(Point(8.9, 40.004), Point(9, 40.006))
  let pieces = coverage(path: eastward, areas: [], proposal: proposal, replacing: nil)
  #expect(pieces.map(\.state) == [.uncovered, .proposed, .uncovered])
  let proposed = try #require(pieces.first { $0.state == .proposed })
  #expect(proposed.end.lon == 9)
  #expect(abs(proposed.end.lat - 40.00431430452299) < 1e-8)
}

private let shoreEdge = Feature(
  id: "shore", kind: "coastline", paths: [[Point(7.9, 39), Point(7.9, 41)]])
private func harbor(_ extra: [Feature] = [], holes: [Bounds] = [], revision: String = "1")
  -> SavedArea
{
  var chart = Snapshot()
  chart.area = Bounds(Point(7.9, 39.9), Point(10.1, 40.1))
  chart.holes = holes
  chart.features = [shoreEdge] + extra
  chart.revisions = [revision]
  return SavedArea(id: UUID(), name: "Exercise", chart: chart)
}
private func check(
  _ extra: [Feature] = [], path: [Point] = eastward, holes: [Bounds] = [], notices: [Notice] = []
) throws -> LegCheck {
  try LegCheck(path: path, areas: [harbor(extra, holes: holes)], notices: notices, now: testTime)
}

@Test func testLegCheckThinTangencyEndpointGap() throws {
  let pier = Feature(id: "thin", kind: "pier", paths: [[Point(9, 40.003), Point(9, 40.01)]])
  let tangent = Feature(
    id: "tangent", kind: "groyne",
    paths: [[Point(8.99, 40.00431430452299), Point(9.01, 40.00431430452299)]])
  let tip = Feature(id: "end", kind: "breakwater", paths: [[eastward[1]]])
  let gap = Bounds(Point(9.0001, 40), Point(9.0002, 40.01))
  let result = try check([pier, tangent, tip], holes: [gap])
  #expect(!result.canReview)
  let stops = result.issues.filter(\.blocking)
  #expect(stops.map(\.kind) == [.stop, .stop, .gap, .stop])
  #expect(abs(stops.first!.lower - 85392.06555) < 0.2)
  #expect(stops.last?.start == eastward[1])
  let preview = coverage(
    path: eastward, areas: [harbor([pier], holes: [gap])], proposal: nil, replacing: nil,
    essential: true, now: testTime)
  #expect(preview[1].start == stops.first(where: { $0.kind == .gap })?.start)
}

private func ring(_ west: Double, _ east: Double) -> [Point] {
  [
    Point(west, 39.99), Point(east, 39.99), Point(east, 40.01), Point(west, 40.01),
    Point(west, 39.99),
  ]
}

@Test func testLegCheckIslandLagoonAndOrientedLand() throws {
  let island = Feature(id: "island", kind: "land", paths: [ring(8.5, 9.6), ring(8.9, 9.1)])
  let result = try check([island])
  let stops = result.issues.filter(\.blocking)
  #expect(stops.count == 2)
  #expect(abs(stops[0].end.lon - 8.9) < 1e-7)
  #expect(abs(stops[1].start.lon - 9.1) < 1e-7)
  let coast = Feature(id: "east", kind: "coastline", paths: [[Point(9.5, 41), Point(9.5, 39)]])
  let east = try check([coast]).issues.filter(\.blocking)
  #expect(east.count == 1)
  #expect(east.last?.end == eastward[1])
}

@Test func testLegCheckBearingAndUncertainty() throws {
  let p = Point(9, 40.00431430452299)
  let limit = Feature(
    id: "one", kind: "restriction", paths: [[p]],
    tags: ["navigation": "no", "bearing:from": "80", "bearing:to": "100", "uncertainty:m": "12"])
  let access = Feature(id: "other", kind: "rock", paths: [[p]], tags: ["access": "no"])
  let out = try check([limit, access])
  let block = try #require(out.issues.first { $0.blocking })
  #expect(abs(block.upper - block.lower - 24) < 0.1)
  let back = try check([limit, access], path: Array(eastward.reversed()))
  #expect(back.canReview)
  #expect(back.issues.contains { $0.reason.contains("Depth unchecked") })
  #expect(!out.equivalent(to: back))
}

@Test func testLegCheckClosureAndRefresh() throws {
  let base = try check()
  let refresh = try LegCheck(
    path: eastward, areas: [harbor(revision: "updated")], notices: [], now: testTime)
  #expect(base.canReview && base.equivalent(to: refresh))
  var notice = message(.update)
  let closure = try check(notices: [notice])
  #expect(!closure.canReview)
  #expect(closure.issues.contains { $0.reason.contains(notice.start.chartTime) })
  notice.end = testTime
  let expired = try check(notices: [notice])
  #expect(expired.equivalent(to: base))
  var chart = Snapshot()
  chart.area = Bounds(Point(7, 39), Point(11, 41))
  let blank = SavedArea(id: UUID(), name: "No original detail", chart: chart)
  let missing = try LegCheck(path: eastward, areas: [blank], notices: [], now: testTime)
  #expect(!missing.canReview)
}

@Test func testLegCheckIsolatedMissingBoundaryAndOverlap() throws {
  let apex = 40.00431430452299
  let hole = Bounds(Point(8.8, apex), Point(9.2, 40.1))
  let original = harbor(holes: [hole])
  let alternate = harbor()
  let blocked = try check(holes: [hole])
  let gap = try #require(blocked.issues.first { $0.kind == .gap })
  #expect(abs(gap.lower - 85392.06555) < 0.01)
  #expect(gap.lower == gap.upper)
  let cases = coverage(
    path: eastward, areas: [original, alternate], proposal: nil, replacing: alternate.id,
    essential: true, now: testTime)
  #expect(cases.map(\.state) == [.saved, .uncovered, .saved])
  let covered = try LegCheck(
    path: eastward, areas: [original, alternate], notices: [], now: testTime)
  #expect(covered.canReview)
}

@Test func testLegCheckStopsSurvivePartialCoverage() throws {
  var chart = Snapshot()
  chart.area = Bounds(Point(7, 39), Point(11, 41))
  chart.features = [Feature(id: "wall", kind: "pier", paths: [[Point(9, 39), Point(9, 41)]])]
  let partial = SavedArea(id: UUID(), name: "Missing land", chart: chart)
  let check = try LegCheck(path: eastward, areas: [partial], notices: [], now: testTime)
  #expect(check.issues.contains { $0.kind == .gap })
  #expect(check.issues.contains { $0.kind == .stop })
}

@Test func testLegCheckClosureSurvivesFailureThenCancellation() throws {
  let id = UUID()
  let area = Bounds(Point(8, 39), Point(10, 41))
  var log = WarningLog()
  var closure = message()
  closure.kind = .closure
  closure.start = testTime + 3600
  closure.end = testTime + 7200
  log.events = [closure]
  log.apply(
    Bulletin(notices: [], gap: .offline), family: .navigation, area: id, bounds: area, at: testTime)
  func checkAt(_ time: Date) throws -> LegCheck {
    let board = log.board([id: area], windows: [:], now: time)
    return try LegCheck(path: eastward, areas: [harbor()], notices: board.passageNotices, now: time)
  }
  let future = try checkAt(testTime)
  let active = try checkAt(testTime + 3600)
  let expired = try checkAt(testTime + 7200)
  #expect(!future.canReview && !active.canReview)
  #expect(expired.canReview)
  var cancel = message(.cancel)
  cancel.start = testTime + 4000
  log.events.append(cancel)
  var book = Personal()
  try book.start("Channel", points: eastward)
  func route(_ date: Date) throws -> Suggestion {
    try Suggestion(
      book, .whole, areas: [harbor()], board: log.board([id: area], windows: [:], now: date))
  }
  #expect(throws: SuggestionFailure.self) { try route(testTime) }
  #expect(throws: SuggestionFailure.self) { try route(testTime + 3999) }
  #expect(try route(testTime + 4000).proposal.active.path == eastward)
  let before = try checkAt(testTime + 3999)
  let after = try checkAt(testTime + 4000)
  #expect(!before.canReview && after.canReview)
}

@Test func testLegCheckTurnsAndContinuousUncertainty() throws {
  let line = Feature(
    id: "pier", kind: "pier", paths: [[Point(9, 39.99), Point(9, 40.01)]],
    tags: ["uncertainty:m": "3"])
  let result = try check([line], path: eastward + [eastward[0]])
  let stops = result.issues.filter(\.blocking)
  #expect(stops.map(\.leg) == [1, 2])
  #expect(stops.allSatisfy { abs($0.upper - $0.lower - 6) < 0.02 })
  let inspect = try #require(Geodesic(eastward[0], eastward[1]))
  for sheet in StripPosition.allCases {
    for span in [0.01, 5.0] {
      let map = ChartProjection(
        center: eastward[0], span: span, width: 390, height: 844 * sheet.chartFraction)
      let p = stops[0].start
      let restore = map.point(x: map.x(p), y: map.y(p))
      #expect(abs(inspect.project(restore).along - stops[0].lower) < 0.01)
    }
  }
}

@Test func testLegCheckPolygonOrientationAndClosure() throws {
  let clockwise = Feature(
    id: "island", kind: "coastline", paths: [Array(ring(8.95, 9.05).reversed())], parts: [1])
  let result = try check([clockwise])
  let blocked = result.issues.filter(\.blocking)
  #expect(blocked.count == 1)
  let item = try #require(blocked.first)
  #expect(abs(item.start.lon - 8.95) < 1e-8)
  #expect(abs(item.end.lon - 9.05) < 1e-8)
  var notice = message(.update)
  notice.shapes = [.polygon([Array(ring(8.95, 9.05).dropLast())])]
  let restricted = try check(notices: [notice])
  let closure = try #require(restricted.issues.first { $0.blocking })
  #expect(abs(closure.start.lon - 8.95) < 1e-8)
  #expect(abs(closure.end.lon - 9.05) < 1e-8)
}
