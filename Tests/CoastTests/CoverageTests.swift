import Foundation
import Testing

@testable import Coast

@Test func testCoverageCornerParity() {
  let start = Point(9, 44)
  let projection = ChartProjection(center: start, span: 0.25, width: 400, height: 300)
  var chart = Snapshot()
  var picker = ChartSelection()
  picker.start(&chart)
  picker.mark(&chart, at: start)
  picker.mark(&chart, at: Point(8.9, 43.9))
  #expect(chart.canDownload)
  let step = projection.step(start, .east)
  chart.move(first: true, to: step)
  let expected = chart.selection
  picker.reset(&chart, corner: .a)
  picker.mark(&chart, at: projection.point(x: 224, y: 150))
  #expect(chart.selection == expected)
  #expect(projection.handle(in: chart, x: 222, y: 150) == .a)
  chart.move(first: false, to: Point(38, 44.1))
  #expect(!chart.canDownload && chart.selection != nil)
  #expect(expected?.dimensions.contains("NM") == true)
  #expect(expected?.suggestedName.isEmpty == false)
}

private func coast(
  _ west: Double, _ east: Double, holes: [Bounds] = [], features: [Feature] = [],
  time: TimeInterval = 1
) -> SavedArea {
  var chart = Snapshot()
  chart.area = Bounds(Point(west, 40), Point(east, 41))
  chart.holes = holes
  chart.features = features
  chart.downloaded = Date(timeIntervalSince1970: time)
  return SavedArea(id: UUID(), name: "Coast", chart: chart)
}

@Test func testCoverageInteriorGapAndReturn() {
  let gap = Bounds(Point(8.49, 40.3), Point(8.5, 40.6))
  let a = coast(8, 9, holes: [gap])
  let b = coast(8.4, 8.7)
  let route = [Point(8.1, 40.45), Point(9.2, 40.45)]
  let proposal = Bounds(Point(8.5, 40), Point(9.1, 41))
  let out = coverage(path: route, areas: [a], proposal: proposal, replacing: nil)
  #expect(out.map(\.state) == [.saved, .uncovered, .saved, .proposed, .uncovered])
  #expect(out[1].end.lon == 8.5)
  let back = coverage(path: route.reversed(), areas: [a, b], proposal: proposal, replacing: a.id)
  #expect(back.map(\.state) == [.uncovered, .proposed, .saved, .uncovered])
  #expect(back.first?.leg == 1)
  #expect(
    coverage(path: route, areas: [a, b], proposal: nil, replacing: nil).map(\.state) == [
      .saved, .uncovered,
    ])
}

@Test func testCoverageVerifiedOverlap() {
  let mark = Point(8.45, 40.44)
  let pier = Feature(
    id: "x", kind: "pier", name: "Môle Δ", paths: [[Point(7, 40.44), Point(10, 40.44)]])
  let lost = Feature(id: "y", kind: "light", name: "Hidden", paths: [[mark]])
  let second = Feature(id: "z", kind: "light", name: "Môle Δ", paths: [[mark]])
  let gap = Bounds(Point(8.4, 40.4), Point(8.5, 40.5))
  let a = coast(8, 9, holes: [gap], features: [pier, lost])
  let b = coast(8.4, 8.7, features: [pier, second], time: 2)
  var chart = Snapshot()
  chart.combine([a])
  #expect(chart.matches(mark, tolerance: 0.001).isEmpty)
  #expect(chart.lookup("Hidden").isEmpty)
  chart.combine([b, a])
  #expect(chart.holes.isEmpty && a.chart.holes == [gap])
  #expect(chart.lookup("mole δ") == [pier, second])
  #expect(chart.matches(mark, tolerance: 0.001) == [pier, second])
  #expect(chart.detailDate("x") == b.chart.downloaded)
  #expect(chart.matches(Point(7.9, 40.44), tolerance: 0.001).isEmpty)
  #expect(chart.hasDetail(at: chart.anchor(pier)))
}

@Test func testCoverageShrinkIncludesOnlyUniqueDetail() {
  let overlap = coast(8.7, 9.2, time: 1)
  let a = coast(8, 9, time: 2)
  var chart = Snapshot()
  chart.combine([a, overlap])
  let new = Bounds(Point(8, 40), Point(8.4, 41))
  #expect(
    chart.lostDetail(replacing: a.id, proposal: new) == [Bounds(Point(8.4, 40), Point(8.7, 41))])
  #expect(
    chart.lostDetail(replacing: overlap.id, proposal: nil) == [Bounds(Point(9, 40), Point(9.2, 41))]
  )
}

@Test func testCoverageConflictsPreserveRestrictions() {
  let point = Point(8.6, 40.5)
  let old = Feature(id: "x", kind: "restricted_area", name: "Marine reserve", paths: [[point]])
  let new = Feature(id: "x", kind: "light", name: "Light", paths: [[point]])
  let original = coast(8, 9, features: [old])
  let update = coast(8.4, 9, features: [new], time: 2)
  var chart = Snapshot()
  chart.combine([original, update])
  #expect(chart.matches(point, tolerance: 0.001) == [new])
  #expect(chart.detail?.last?.restrictions == [old])
  #expect(chart.messages.contains { $0.contains("Marine reserve") })
  #expect(chart.lookup("Light") == [new])
}

@Test func testCoveragePreservesSelectionDuringEdits() {
  let mark = Point(8.45, 40.44)
  let light = Feature(id: "lamp", kind: "light", name: "Φάρος", paths: [[mark]])
  var chart = Snapshot()
  chart.combine([coast(8, 9, features: [light])])
  var editor = ChartSelection()
  editor.inspect(&chart, at: mark, tolerance: 0.00001)
  editor.start(&chart)
  #expect(chart.selected == light)
  editor.mark(&chart, at: Point(8, 40))
  editor.mark(&chart, at: Point(9, 41))
  editor.end(&chart)
  #expect(chart.selected == light && chart.center == mark)
}
