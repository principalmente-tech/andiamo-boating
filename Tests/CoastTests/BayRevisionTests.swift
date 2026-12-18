import Foundation
import Testing

@testable import Coast

@MainActor @Test func stopBayRevisionRace() async throws {
  let start = Point(11.21, 40.2)
  let aim = Point(11.22, 40.21)
  let pin = Point(11.22, 40.22)
  var chart = Snapshot()
  chart.downloaded = Date()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]]),
    Feature(id: "r", kind: "restaurant", paths: [[pin]]),
  ]
  let book = Personal()
  let areas = [SavedArea(id: UUID(), name: "Local", chart: chart)]
  let board = WarningBoard()
  let panel = BayPanel(
    book: book, chart: chart, areas: areas, board: board, scope: BayScope(bounds: chart.area!))
  panel.setup.moveStart(start)
  panel.setup.speed = "8"
  await panel.settled()
  panel.checked = ["r"]
  panel.confirmChecked()
  await panel.settled()
  #expect(panel.water.isEmpty)
  panel.confirm("r", at: aim)
  await panel.settled()
  let edit = try panel.offer("r")
  panel.setup.speed = "9"
  #expect(throws: PlotError.self) {
    try edit.applying(to: book, name: "Changed", allowMissing: true, areas: areas, board: board)
  }
  panel.confirm("r", at: pin)
  await panel.settled()
  #expect(panel.water.isEmpty && panel.routes.isEmpty)
  panel.confirm("r", at: aim)
  var updated = board
  updated.incidents["1"] = Notice(
    authority: "Port", series: "Local", identifier: "1", issued: board.now - 60,
    start: board.now - 60, end: board.now + 1800, kind: .closure, title: "Closed", wording: "",
    scope: "", credit: "Port", shapes: [.point(aim)])
  panel.reload(book: book, chart: chart, areas: areas, board: updated)
  await panel.settled()
  #expect(panel.water.isEmpty && panel.routes.isEmpty)
  #expect(panel.failures["r"]?.contains("prohibited") == true)
  panel.close()
}
