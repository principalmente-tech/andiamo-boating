import XCTest

@testable import Coast

final class StopSceneTests: XCTestCase {
  let tip = Point(8.924, 44.407)
  func testCoincidentAndAdjacentMarks() {
    let marks = (0..<35).map { i in
      StopSymbol(
        id: String(i), point: Point(tip.lon + Double(i % 3) * 0.0001, tip.lat), marine: true,
        personal: i == 0)
    }
    for level in StripPosition.allCases {
      let p = ChartProjection(
        center: tip, span: 0.02, width: 390, height: 840 * level.chartFraction - 108)
      let scene = StopScene(marks, projection: p)
      XCTAssertEqual(scene.groups.count, 1)
      XCTAssertEqual(scene.members(at: tip), marks.map(\.id))
      XCTAssertEqual(
        scene.members(at: p.point(x: 195, y: p.height / 2)), scene.members(at: p.center))
      XCTAssertTrue(scene.groups[0].personal)
      XCTAssertEqual(StopScene(marks, projection: p, hidePrivate: true).members(at: tip).count, 34)
      XCTAssertEqual(p.footprint.center.lon, tip.lon, accuracy: 0.000001)
      XCTAssertTrue(p.footprint.contains(tip))
    }
  }

  func testScaleAndDualUse() {
    let p = ChartProjection(center: tip, span: 0.5, width: 390, height: 300)
    let shop = StopSymbol(id: "r", point: tip, marine: false, personal: false)
    XCTAssertTrue(StopScene([shop], projection: p).groups.isEmpty)
    XCTAssertEqual(StopScene([shop], projection: p, searching: true).members(at: tip), ["r"])
    for kind in ["light", "buoy_lateral", "pier", "danger", "restricted_area"] {
      let dual = Feature(id: kind, kind: kind, paths: [[tip]], tags: ["amenity": "restaurant"])
      XCTAssertFalse(dual.plainListing)
    }
    XCTAssertTrue(Feature(id: "r", kind: "restaurant", paths: [[tip]]).plainListing)
  }
}

extension StopSceneTests {
  @MainActor func testSearchContextRejectsLateEdits() async throws {
    var chart = Snapshot()
    chart.area = Bounds(Point(8, 44), Point(10, 45))
    chart.features = (0..<36).map { i in
      Feature(
        id: "r\(i)", kind: "restaurant", name: "Café \(i)", paths: [[tip]],
        tags: ["amenity": "restaurant"])
    }
    let p = ChartProjection(center: tip, span: 0.03, width: 390, height: 322)
    let browser = StopBrowser()
    browser.replace(chart, gems: [])
    browser.capture(p)
    browser.query = "none"
    browser.query = "cafe"
    await browser.settled()
    XCTAssertEqual(browser.hits.count, 36)
    browser.anchor = "r25"
    let pan = ChartProjection(
      center: Point(9, 44.5), span: p.span, width: p.width, height: p.height)
    XCTAssertTrue(browser.changed(pan))
    XCTAssertEqual(browser.hits.first?.section, "In view")
    XCTAssertEqual(browser.anchor, "r25")
    browser.capture(pan)
    await browser.settled()
    XCTAssertEqual(browser.hits.first?.section, "Elsewhere on this phone")
    XCTAssertNil(browser.anchor)
    browser.capture(p)
    browser.replace(Snapshot(), gems: [])
    XCTAssertTrue(browser.hits.isEmpty)
    await browser.settled()
    XCTAssertFalse(browser.hits.contains { $0.id == "r25" })
  }
}

extension StopSceneTests {
  func testPrivateHighlightSurvivesChartReplacement() {
    let pin = Gem(name: "Cala", point: tip)
    var chart = Snapshot()
    let key = "gem/" + pin.id.uuidString
    chart.selectedID = key
    chart.combine([])
    XCTAssertEqual(chart.selectedID, key)
    chart.validateGemSelection([pin])
    XCTAssertEqual(chart.selectedID, key)
    chart.validateGemSelection([])
    XCTAssertNil(chart.selectedID)
  }
}
