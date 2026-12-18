import Foundation
import Testing

@testable import Coast

struct ClearanceCoverageTests {
  let a = Point(9, 40)
  let b = Point(9, 40.01)
  let clock = Date(timeIntervalSince1970: 1_700_000_000)

  func chart(west: Double = 8.999, adjustments: [ClearanceAdjustment] = [], other: [Feature] = [])
    -> SavedArea
  {
    var chart = Snapshot()
    chart.area = Bounds(Point(8.99, 39.99), Point(9.01, 40.02))
    let ring = [
      Point(west, 40.004), Point(9.001, 40.004), Point(9.001, 40.006), Point(west, 40.006),
      Point(west, 40.004),
    ]
    let depth = ClearanceRecord(
      kind: .depth, id: "sill", revision: "1", reference: "LAT", metres: 1, uncertainty: 0,
      adjustments: adjustments)
    chart.features =
      [
        Feature(id: "shore", kind: "coastline", paths: [[Point(8.99, 39), Point(8.99, 41)]]),
        Feature(id: "sill", kind: "least_depth", paths: [ring], parts: [1], clearance: depth),
      ] + other
    return SavedArea(id: UUID(), name: "Training", chart: chart)
  }
  var boat: TripBoat {
    var value = TripBoat()
    var profile = BoatProfile()
    profile.loadedDraft = 1.1
    value.profile = profile
    return value
  }
  @Test func clearancePartialFootprint() throws {
    let water = chart(west: 9.00001)
    let wide = try PassageWidth(beam: 4, extra: 2)
    let route = try LegCheck(
      path: [a, b], areas: [water], notices: [], now: clock, width: wide, boat: boat)
    #expect(route.conflicts.count == 1)
    #expect(route.issues.contains { $0.clearanceGap && $0.start == a && $0.end == b })
    let narrow = try LegCheck(path: [a, b], areas: [water], notices: [], now: clock, boat: boat)
    #expect(narrow.encounters.isEmpty)
    let repeatVisit = try LegCheck(
      path: [a, b, a, b], areas: [water], notices: [], now: clock, width: wide, boat: boat)
    #expect(repeatVisit.conflicts.count == 3)
  }

  @Test func clearanceMixedHoursAndLateReturn() throws {
    let seconds = Geodesic(a, b)!.nm * 3600
    func rise(_ from: Double, _ through: Double) -> ClearanceAdjustment {
      ClearanceAdjustment(
        start: clock + from * seconds, end: clock + through * seconds, rise: 0.4, uncertainty: 0.1,
        revision: "table", reference: "LAT", constraint: "sill")
    }
    let mixed = chart(adjustments: [rise(0.47, 0.53)])
    let partial = try LegCheck(
      path: [a, b], areas: [mixed], notices: [], now: clock, departure: clock, knots: 1, boat: boat)
    #expect(partial.conflicts.count == 1)
    #expect(
      partial.conflicts[0].indices.map { partial.issues[$0].clearance?.remaining } == [
        -0.1, 0.2, -0.1,
      ])
    var book = Personal()
    try book.start("Tidal", points: [a, b])
    try book.addReturn(reverse: true)
    book.openPassage(book.passageID, .out)
    book.plans[0].work?.draftBoat = boat
    book.plans[0].work?.draftTime = TripTiming(
      homeZone: "Europe/Rome", departure: clock, knots: 1, stay: 0, deadline: clock + seconds * 3)
    var board = WarningBoard()
    board.now = clock - 1
    let mapped = chart(adjustments: [rise(1, 1.601)])
    let preview = try Suggestion(book, .whole, areas: [mapped], board: board)
    let before = try #require(preview.previous.preview)
    let after = try #require(preview.proposal.preview)
    #expect(before.back.conflicts.isEmpty)
    #expect(before.out.conflicts.count == 1)
    #expect(after.out.conflicts.isEmpty)
    #expect(after.back.path == before.back.path)
    #expect(after.back.conflicts.count == 1)
    #expect(after.limit?.conflicts.count == 1)
    #expect(after.schedule.limit == before.schedule.limit)
    let router = WaterRouter(
      areas: [mapped], notices: [], now: clock, width: PassageWidth(), boat: boat, searchLimit: 0)
    let limited = try router.search(through: [a, b], offsetMetres: 0)
    #expect(limited.incomplete && limited.points == [a, b])
  }
}

extension ClearanceCoverageTests {
  @Test func clearanceCrossingOutsideEdition() throws {
    var data = chart().chart
    data.issue = clock - 600
    data.expires = clock + 60
    let district = SavedArea(id: UUID(), name: "Expired at crossing", chart: data)
    let later = try LegCheck(
      path: [a, b], areas: [district], notices: [], now: clock, departure: clock, knots: 1,
      boat: boat)
    #expect(later.encounters.isEmpty)
    #expect(later.issues.contains { $0.reason.contains("outside chart validity") })
    let sketch = try LegCheck(path: [a, b], areas: [district], notices: [], now: clock, boat: boat)
    #expect(sketch.conflicts.count == 1)
  }
}
