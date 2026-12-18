import XCTest

@testable import Coast

final class SceneTests: XCTestCase {
  func testContrastIncludingPatterns() {
    for theme in [ChartColors.day, .night] {
      for surface in [theme.land, theme.water] {
        for stroke in [theme.ink, theme.track, theme.unknown, theme.danger] {
          XCTAssertGreaterThanOrEqual(contrast(stroke, surface), 4.5)
        }
      }
    }
  }

  private func contrast(_ a: Int, _ b: Int) -> Double {
    func luminance(_ rgb: Int) -> Double {
      func linear(_ shift: Int) -> Double {
        let value = Double((rgb >> shift) & 255) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }
    let x = luminance(a)
    let y = luminance(b)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
  }

  func testDistinctMarksAndReadingOrder() {
    let symbols = ["pier", "light", "marina", "breakwater"].map(MarkShape.init)
    XCTAssertEqual(Set(symbols).count, 4)
    XCTAssertEqual(symbols[1], .star)
    XCTAssertGreaterThan(ReadingPriority.leg, ReadingPriority.nearby)
    XCTAssertGreaterThan(ReadingPriority.nearby, ReadingPriority.alert)
    XCTAssertGreaterThan(ReadingPriority.alert, ReadingPriority.instrument)
  }

  func testSingleAnnouncementPerChange() {
    var strip = StripState()
    XCTAssertNil(strip.show(.collapsed))
    XCTAssertEqual(strip.show(.inspection), "Inspector")
    XCTAssertNil(strip.show(.inspection))
    XCTAssertEqual(strip.show(.list), "Full list")
    XCTAssertEqual(strip.show(.collapsed), "Collapsed")
    XCTAssertEqual(strip.position.chartFraction, 0.67, accuracy: 0.01)
  }
}

extension SceneTests {
  func testFocusAndInputEquivalence() {
    let center = Point(8.95, 44.3)
    for level in StripPosition.allCases {
      let height = 800 * level.chartFraction
      let camera = ChartProjection(center: center, span: 0.2, width: 400, height: height)
      let atCenter = camera.point(x: 200, y: height / 2)
      XCTAssertEqual(center, atCenter)
      let east = camera.point(x: 300, y: height / 2)
      XCTAssertEqual(east, camera.move(.east))
      XCTAssertEqual(east, camera.pan(dx: -100, dy: 0))
      XCTAssertEqual(camera.x(east), 300, accuracy: 0.001)
      XCTAssertEqual(camera.y(east), height / 2, accuracy: 0.001)
      XCTAssertEqual(camera.zoom(by: 2), 0.1)
      XCTAssertEqual(camera.zoom(by: 0.5), 0.4)
      XCTAssertGreaterThan(camera.scaleNM, 0)
      XCTAssertLessThan(camera.scalePoints, 140)
    }
  }
}

extension SceneTests {
  func testEditAndResetCornersByTapAndCrosshair() {
    var state = ChartSelection()
    var chart = Snapshot()
    state.start(&chart)
    state.mark(&chart, at: chart.center)
    state.mark(&chart, at: chart.center)
    XCTAssertFalse(chart.canDownload)
    state.reset(&chart, corner: .b)
    state.mark(&chart, at: Point(9, 42))
    XCTAssertTrue(chart.canDownload)
    state.reset(&chart, corner: .a)
    state.mark(&chart, at: Point(-9, 44))
    XCTAssertFalse(chart.canDownload)
    state.end(&chart)
    XCTAssertNil(chart.first)
    XCTAssertNil(chart.second)
  }
}

extension SceneTests {
  func testCrowdedSelectionThenInspectOne() {
    var chart = Snapshot()
    let tip = Point(8.924, 44.407)
    chart.area = Bounds(Point(8.914, 44.401), Point(8.934, 44.414))
    chart.features = [
      Feature(id: "pier", kind: "pier", paths: [[Point(8.90, 44.407), Point(8.95, 44.407)]]),
      Feature(id: "light", kind: "light", name: "Fanale", paths: [[tip]]),
    ]
    var state = ChartSelection()
    state.inspect(&chart, at: tip, tolerance: 0.00001)
    XCTAssertNil(chart.selected)
    XCTAssertEqual(state.matches.count, 2)
    state.choose(&chart, feature: chart.features[0])
    XCTAssertTrue(chart.area?.contains(chart.center) == true)
    XCTAssertEqual(chart.selected?.id, "pier")
    XCTAssertTrue(state.matches.isEmpty)
    chart.features.removeFirst()
    state.inspect(&chart, at: tip, tolerance: 0.00001)
    XCTAssertEqual(chart.selected?.name, "Fanale")
    XCTAssertEqual(chart.center, tip)
  }
}
