import Foundation
import Testing

@testable import Coast

private let noon = Date(timeIntervalSince1970: 12 * 3600)
private let gate = Point(9, 40)
private let west = Point(8.95, 40)
private let east = Point(9.05, 40)
private let speed = Geodesic(west, gate)!.nm
private let coast = Feature(id: "coast", kind: "coastline", paths: [[Point(8, 39), Point(8, 41)]])
private func chart(_ features: [Feature] = []) -> SavedArea {
  var snapshot = Snapshot()
  snapshot.area = Bounds(Point(8, 39), Point(10, 41))
  snapshot.features = [coast] + features
  return SavedArea(id: UUID(), name: "Exercise", chart: snapshot)
}

private func closure() -> Notice {
  Notice(
    authority: "Harbour", series: "Test", identifier: "A", issued: noon - 300, start: noon + 3600,
    end: noon + 7200,
    kind: .closure, title: "Gate", wording: "Do not enter.", scope: "Gate", credit: "Exercise",
    shapes: [.point(gate)])
}

@Test func testLegCheckTimeAtContacts() throws {
  let notice = closure()
  let area = chart()
  func check(_ seconds: Double, _ line: [Point] = [west, gate]) throws -> LegCheck {
    try LegCheck(
      path: line, areas: [area], notices: [notice], now: noon - 240, departure: noon + seconds,
      knots: speed)
  }
  let early = try check(-60)
  let contact = try #require(early.issues.first { $0.source == notice.id })
  #expect(contact.entry == noon + 3540 && contact.exit == contact.entry)
  #expect(
    early.canReview && contact.reason.contains("1 min") && contact.reason.contains("Do not enter."))
  #expect(try ReviewProof(early).equivalent(to: check(-120)))
  #expect(try !check(0).canReview)
  #expect(try check(3600).canReview)
  let back = try check(0, [west, gate, east, gate])
  let last = try #require(back.issues.last { $0.source == notice.id })
  #expect(last.entry == noon + 10800 && !last.blocking)
}

@Test func testLegCheckScheduledCancellationAndMove() throws {
  let area = chart()
  let notice = closure()
  var log = WarningLog()
  log.events = [notice]
  log.apply(
    Bulletin(notices: [], gap: .offline), family: .navigation, area: area.id,
    bounds: area.chart.area!, at: noon)
  func check(_ delay: Double) throws -> LegCheck {
    let board = log.board([area.id: area.chart.area!], windows: [:], now: noon)
    return try LegCheck(
      path: [west, gate], areas: [area], notices: board.passageNotices, now: board.now,
      departure: noon + delay, knots: speed, checks: board.navigationChecks)
  }
  let stale = try check(100)
  #expect(!stale.canReview)
  #expect(stale.issues.contains { $0.reason.contains("Offline") })
  var change = notice
  change.issued = noon - 120
  change.start = noon + 3700
  change.action = .update
  change.identifier = "B"
  change.references = ["A"]
  change.shapes = [.point(east)]
  log.events.append(change)
  #expect(try !check(99).canReview)
  #expect(try check(100).canReview)
  change.action = .cancel
  change.shapes = []
  log.events[1] = change
  #expect(try !check(99).canReview)
  #expect(try check(100).canReview)
  change.issued = noon + 1
  log.events[1] = change
  #expect(try !check(100).canReview)
}

@Test func testLegCheckTimedCorridorAndRestriction() throws {
  let area = chart()
  let width = try PassageWidth(beam: 20, extra: 1)
  let notice = closure()
  let wide = try LegCheck(
    path: [west, gate], areas: [area], notices: [notice], now: noon, width: width,
    departure: noon + 4, knots: speed)
  let hit = try #require(wide.issues.first { $0.blocking })
  #expect(hit.entry! < notice.start && hit.exit! > notice.start)
  let unknown = try LegCheck(
    path: [west, gate], areas: [area], notices: [notice], now: noon, departure: noon - 60, knots: 0)
  #expect(!unknown.canReview)
  func check(_ tags: [String: String]) throws -> LegCheck {
    let restriction = Feature(id: "gate", kind: "restriction", paths: [[gate]], tags: tags)
    return try LegCheck(
      path: [west, gate], areas: [chart([restriction])], notices: [], now: noon, departure: noon,
      knots: speed)
  }
  var tags = ["opening_hours": "12:00-13:00"]
  #expect(try check(tags).canReview)
  tags["navigation"] = "no"
  #expect(try !check(tags).canReview)
  tags["start_date"] = "1970-01-01T14:01:00+01:00"
  tags["end_date"] = "1970-01-01T15:01:00+01:00"
  #expect(try check(tags).canReview)
  tags["start_date"] = "1970-01-01T14:01:00"
  #expect(try !check(tags).canReview)
}

@Test func testLegCheckDistinctVisitsAndSupplementalReports() throws {
  let chart = chart()
  let closure = closure()
  var unplaced = closure
  unplaced.identifier = "Unplaced"
  unplaced.shapes = []
  var regional = closure
  regional.identifier = "Weather"
  regional.kind = .regional
  var advisory = closure
  advisory.identifier = "Advisory"
  advisory.kind = .navigation
  func check(_ notices: [Notice], _ delay: Double = 0) throws -> LegCheck {
    try LegCheck(
      path: [west, gate, east, gate, west], areas: [chart], notices: notices, now: noon,
      departure: noon + delay, knots: speed)
  }
  let visit = try check([closure])
  #expect(visit.issues.filter { $0.source == closure.id }.count == 2)
  let local = try check([unplaced, regional, advisory])
  #expect(local.canReview && local.unplaced.count == 1)
  #expect(try !local.equivalent(to: check([unplaced, regional, advisory], -60)))
  var unpublished = closure
  unpublished.issued = noon + 60
  #expect(try check([unpublished]).canReview)
}

@Test func testLegCheckMalformedValidity() {
  let invalid = Feature(
    id: "gate", kind: "restriction", paths: [[gate]],
    tags: [
      "navigation": "no", "start_date": "1970-02-30T15:00:00Z", "end_date": "1970-03-12T15:00:00Z",
    ])
  #expect(CrossingWindow(invalid) == nil)
}
