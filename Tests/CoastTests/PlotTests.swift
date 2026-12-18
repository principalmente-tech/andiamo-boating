import XCTest

@testable import Coast

final class PlotTests: XCTestCase {
  func testLayers() {
    var chart = Snapshot()
    chart.center = Point(12, 40)
    chart.span = 0.003
    XCTAssertEqual(chart.detailLabel(width: 400), "Missing detail")
    chart.area = Bounds(Point(11, 39), Point(13, 41))
    XCTAssertEqual(chart.detailLabel(width: 400), "Resolution unknown")
    chart.revisions = ["pm/1/edition/z12/hash"]
    XCTAssertEqual(chart.detailLabel(width: 400), "Overzoom")
    chart.holes = [chart.area!]
    XCTAssertEqual(chart.detailLabel(width: 400), "Missing detail")
    let hidden = Set(ChartLayer.allCases)
    for kind in ["danger", "restriction", "pier", "light"] {
      XCTAssertEqual(
        Feature(id: kind, kind: kind, paths: [[chart.center]]).visible(hiding: hidden),
        kind != "light")
    }
  }
}

extension PlotTests {
  func testWaypoint() throws {
    for invalid in [
      "90 0.1 N 001 00 E", "12 60 N 001 01 E", "-1 2 S 1 2 W", "1 0 1 0", "41 0 N 181 0 E",
      "nan 0 N 0 0 E",
    ] {
      XCTAssertNil(Point(minutes: invalid))
    }
    let p = try XCTUnwrap(Point(minutes: "40° 30.5′ N 014° 59.99999′ E"))
    XCTAssertEqual(p.minutes, "40° 30.500′ N 015° 00.000′ E")
    var book = Personal()
    try book.mark(name: "Île", position: p)
    let id = book.waypoints[0].id
    try book.mark(
      id: id, name: "Λιμάνι", position: try XCTUnwrap(Point(minutes: p.minutes, original: p)))
    XCTAssertEqual(book.waypoints[0].position, p)
    XCTAssertEqual(book.waypoints[0].id, id)
    XCTAssertEqual(book.waypoints.count, 1)
  }
}

extension PlotTests {
  func testDraftHistory() throws {
    let a = Point(11, 41)
    let b = Point(11.1, 41)
    let c = Point(11.2, 41)
    var book = Personal()
    book.notes[UUID()] = "kept"
    try book.start("Θάλασσα", points: [a, b])
    try book.change([a, c, b])
    XCTAssertThrowsError(try book.change([a, a]))
    let data = try JSONEncoder().encode(book)
    var copy = try JSONDecoder().decode(Personal.self, from: data)
    XCTAssertEqual(copy.path, [a, c, b])
    copy.undo()
    XCTAssertEqual(copy.path, [a, b])
    copy.discard()
    XCTAssertTrue(copy.plans.isEmpty)
    XCTAssertEqual(copy.notes, book.notes)
    copy.plans = [Voyage(name: "Old", outbound: [a, b], home: [b, a])]
    copy.openPassage(copy.plans[0].id)
    XCTAssertThrowsError(try copy.change([a, c]))
    try copy.change([a, c], shared: .both)
    XCTAssertEqual(copy.current?.path(.home), [c, a])
    XCTAssertEqual(copy.current?.home, [b, a])
    copy.undo()
    XCTAssertEqual(copy.path, [a, b])
    XCTAssertEqual(copy.current?.path(.home), [b, a])
    try copy.change([a, c], shared: .disconnect)
    XCTAssertEqual(copy.current?.connected, false)
    copy.discard()
    XCTAssertEqual(copy.current?.connected, true)
  }
}

extension PlotTests {
  func testLocalScaleAndWalkBack() throws {
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 40), Point(12, 41))
    chart.center = Point(11.5, 40.5)
    chart.span = 0.04
    var profile = EditionProfile()
    profile.resolutionMetres = 20
    chart.editionProfile = profile
    chart.combine([SavedArea(id: UUID(), name: "Coast", chart: chart)])
    XCTAssertEqual(chart.detailLabel(width: 400), "Overzoom")
    chart.span = 0.2
    XCTAssertEqual(chart.detailLabel(width: 400), "20 m detail")
    let saved = chart
    let focus = WarningFocus(chart)
    chart.center = Point(12, 41)
    chart.span = 0.002
    focus.restore(&chart)
    XCTAssertEqual(saved.center, chart.center)
    XCTAssertEqual(saved.span, chart.span)
  }
}
