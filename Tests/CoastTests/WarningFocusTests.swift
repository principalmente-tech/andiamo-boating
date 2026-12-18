import XCTest

@testable import Coast

final class WarningFocusTests: XCTestCase {
  func testReturnUsesCurrentChartAndOriginalView() {
    var chart = Snapshot()
    chart.center = Point(8.924, 44.407)
    chart.span = 0.022
    chart.features = [Feature(id: "pier", kind: "pier", paths: [[chart.center]])]
    chart.selectedID = "pier"
    let focus = WarningFocus(chart)
    let a = Point(8.942, 44.405)
    let b = Point(8.951, 44.419)
    for level in StripPosition.allCases {
      let height = 780 * level.chartFraction - 108
      let projection = ChartProjection(
        center: chart.center, span: chart.span, width: 390, height: height)
      let original = chart
      focus.frame(Bounds(a, b), projection: projection, chart: &chart)
      XCTAssertNil(chart.selected)
      let framed = ChartProjection(
        center: chart.center, span: chart.span, width: 390, height: height)
      XCTAssertTrue(framed.viewport.contains(a))
      XCTAssertTrue(framed.viewport.contains(b))
      XCTAssertEqual(framed.hitBox(at: chart.center).center.lon, chart.center.lon, accuracy: 1e-8)
      focus.restore(&chart)
      XCTAssertEqual(chart, original)
    }
    chart.features = []
    focus.restore(&chart)
    XCTAssertNil(chart.selectedID)
    XCTAssertTrue(chart.features.isEmpty)
  }
}

extension WarningFocusTests {
  func testBulletinKeepsOffscreenScopeAndOverlap() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let center = Point(8.924, 44.407)
    let board = WarningBoard.busy(at: center, now: now)
    let view = ChartProjection(center: center, span: 0.022, width: 390, height: 200)
    XCTAssertEqual(board.nextBoundary, now + 1140)
    let bulletin = ChartBulletin(board: board, scope: nil, projection: view)
    XCTAssertEqual(bulletin.lead, "Closure")
    XCTAssertEqual(bulletin.count, "1 now · 3 upcoming")
    XCTAssertEqual(bulletin.gap, "Coverage incomplete")
    XCTAssertTrue(bulletin.detail.contains("Location uncertain"))
    XCTAssertTrue(bulletin.detail.contains("Regional"))
    let tap = view.hitBox(at: view.point(x: 195, y: 100))
    let hits = bulletin.matches(tap)
    XCTAssertEqual(hits, bulletin.matches(view.hitBox(at: center)))
    XCTAssertEqual(hits.first?.kind, .closure)
    XCTAssertEqual(hits.count, 2)
    XCTAssertTrue(bulletin.summary.upcoming.contains { !$0.intersects(view.viewport) })
    let away = ChartProjection(center: Point(12, 40), span: view.span, width: 390, height: 200)
    XCTAssertEqual(
      ChartBulletin(board: board, scope: bulletin.areaIDs, projection: away).count, bulletin.count)
    XCTAssertEqual(
      ChartBulletin(board: board, scope: nil, projection: away).gap, "Warnings unavailable")
    let notice = try XCTUnwrap(hits.first)
    XCTAssertNil(notice.announcement(after: notice, from: now, to: now + 1))
    let end = try XCTUnwrap(notice.end)
    XCTAssertTrue(
      notice.announcement(after: notice, from: end - 1, to: end)?.contains("Ended") == true)
    XCTAssertNil(notice.announcement(after: notice, from: end, to: end + 1))
  }
}

extension WarningFocusTests {
  func testInspectorKeepsCancellationAtEffectiveBoundary() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let box = Bounds(Point(7, 42), Point(8, 43))
    let id = UUID()
    let first = Notice(
      authority: "Harbor", series: "A", identifier: "1", issued: now - 600, start: now - 30,
      end: nil, kind: .closure, title: "Closed", wording: "Entry prohibited", scope: "Entrance",
      credit: "Test", shapes: [.point(box.center)])
    let cancel = Notice(
      authority: "Harbor", series: "A", identifier: "2", issued: now, start: now + 10, end: nil,
      kind: .closure, title: "Cancellation", wording: "Cancellation of 1", scope: "Entrance",
      credit: "Test", action: .cancel, references: ["1"])
    var log = WarningLog()
    log.apply(
      Bulletin(notices: [first, cancel]), family: .navigation, area: id, bounds: box, at: now)
    let board = log.board([id: box], windows: [:], now: now)
    XCTAssertEqual(board.nextBoundary, now + 10)
    XCTAssertEqual(board.summary([id]).current.count, 1)
    let after = log.board([id: box], windows: [:], now: now + 10)
    XCTAssertTrue(after.summary([id]).current.isEmpty)
    let selected = try XCTUnwrap(after.notice(first.id))
    XCTAssertEqual(selected.phase(at: after.now), "Cancelled " + (now + 10).chartTime)
    XCTAssertNotNil(selected.announcement(after: first, from: now, to: after.now))
    XCTAssertNil(selected.announcement(after: selected, from: after.now, to: after.now + 1))
  }
}
