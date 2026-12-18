import Foundation
import Testing

@testable import Coast

@Test func refreshCadence() {
  let start = Date(timeIntervalSince1970: 100000)
  for (layer, interval) in [(RefreshLayer.warning, 600.0), (.forecast, 3600), (.map, 86400)] {
    #expect(layer.due(last: nil, at: start))
    #expect(!layer.due(last: start, at: start + interval - 1))
    #expect(layer.due(last: start, at: start + interval))
    #expect(layer.due(last: start, at: start + 30, expiry: start + 30))
    #expect(!layer.due(last: start, at: start + 30, expiry: start - 1))
  }
}

@Test func refreshSwitch() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let first = Downloads(directory: folder)
  try await first.open()
  #expect(await first.automaticRefresh)
  try await first.setAutomaticRefresh(false)
  let next = Downloads(directory: folder)
  try await next.open()
  #expect(await !next.automaticRefresh)
  await next.refreshVisible(.beforeStart)
  #expect(await next.refreshStatus.isEmpty)
}

private func gusts(_ speed: Double, _ area: SavedArea) -> SavedArea {
  var copy = area
  copy.forecasts = area.forecasts.map { s in
    guard s.field == .gust else { return s }
    return ForecastSeries(
      field: .gust, cell: s.cell, grid: s.grid, start: s.start,
      values: Array(repeating: speed, count: s.values.count), retrieved: s.retrieved, issue: nil,
      expiry: s.expiry, revision: "Exercise", coarse: false)
  }
  return copy
}

@Test func refreshReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let mode = env["REFRESH_MODE"]
  let folder = URL(fileURLWithPath: env["REFRESH_ROOT"] ?? NSTemporaryDirectory())
    .appendingPathComponent(mode == nil ? UUID().uuidString : "outing")
  defer { if mode == nil { try? FileManager.default.removeItem(at: folder) } }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let file = RecordFile<Personal>(url: folder.appendingPathComponent("book"))
  let scene = try DepartureExercise(minute: 0)
  var clean = WarningBoard()
  clean.now = scene.board.now
  if mode == nil || mode == "write" {
    var book = scene.book
    for side in [Course.home, .out] {
      book.openPassage(book.passageID, side)
      let review = try PassageResult(book, areas: [gusts(15, scene.area)], board: clean)
      try book.approve(review, current: review)
    }
    try file.write(book)
    if mode != nil { return }
  }
  let saved = try #require(try file.read())
  let trip = try #require(saved.current)
  let original = try #require(trip.revisions.first)
  #expect(original.schedule.marginLabel == "+120 min spare")
  func value(_ entry: PassageRevision?) -> Double? {
    entry?.archive?.series.first { $0.field == .gust }?.values[0]
  }
  #expect(value(original) == 15)
  if mode == "reopen" {
    #expect(trip.revisions.count == 2 && value(trip.revisions.last) == 22)
    return
  }
  func offer(_ area: SavedArea) throws -> ComparisonSave {
    let row = try #require(try PassageResult(saved, areas: [area], board: clean).preview)
    return try ComparisonSave(trip: trip, row: row, areas: [area], board: clean, landmark: nil)
  }
  let latest = gusts(22, scene.area)
  let old = try offer(gusts(20, scene.area))
  #expect(throws: PlotError.stale) { try old.applying(to: saved, areas: [latest], board: clean) }
  let offer22 = try offer(latest)
  var closed = scene.board
  var closure = try #require(closed.incidents.values.first)
  closed.now += 5
  #expect(closure.kind == .closure)
  closure.start = clean.now
  closed.incidents[closure.id] = closure
  #expect(throws: PlotError.stale) {
    try offer22.applying(to: saved, areas: [latest], board: closed)
  }
  var edited = saved
  try edited.change([Point(8.92, 44.402), scene.area.chart.center], shared: .disconnect)
  #expect(throws: PlotError.stale) {
    try offer22.applying(to: edited, areas: [latest], board: clean)
  }
  let next = try offer22.applying(to: saved, areas: [latest], board: clean)
  #expect(next.current?.revisions.count == 2)
  #expect(next.current?.selectedTime == trip.selectedTime)
  #expect(value(next.current?.revisions.last) == 22)
  #expect(value(saved.current?.revisions.last) == 15)
  try file.write(next)
}

@MainActor @Test func refreshInspection() async throws {
  let exercise = try RefreshExercise()
  let panel = try DeparturePanel(exercise.book, areas: [exercise.first], board: exercise.board)
  let view = ChartProjection(
    center: exercise.first.chart.center, span: 0.004, width: 390, height: 300)
  panel.aim(view)
  await panel.wait()
  let comparison = try #require(panel.comparison)
  #expect(comparison.planned.map(\.part) == [.out, .stop, .back])
  #expect(comparison.limit.count == 1)
  #expect(panel.pair?.back?.readings[.gust]?.value == 20)
  let jump = try #require(comparison.planned.last)
  #expect(view.direction(to: jump.target.point) != nil)
  panel.choose(jump.target, home: true)
  await panel.wait()
  let mark = panel.landmark
  let instant = panel.pair?.back?.time
  panel.reload([exercise.second], board: exercise.board)
  await panel.wait()
  #expect(panel.landmark == mark && panel.pair?.back?.time == instant)
  #expect(panel.pair?.back?.readings[.gust]?.value == 22)
  let offer = try panel.comparisonSave()
  #expect(offer.summary?.contains("Gaps") == true)
  panel.inspectSaved(true)
  await panel.wait()
  #expect(!panel.canSaveComparison && panel.pair?.back?.readings[.gust]?.value == 15)
  panel.inspectSaved(false)
  let next = try offer.applying(to: exercise.book, areas: [exercise.second], board: exercise.board)
  panel.adopt(next)
  await panel.wait()
  #expect(panel.landmark == mark && panel.comparison?.planned.isEmpty == true)
  panel.clock.pick(exercise.board.now + 5400)
  await panel.wait()
  #expect(!panel.canSaveComparison && panel.comparison?.saved == nil)
  let first = try #require(next.current?.revisions.first)
  let history = try DeparturePanel(next, areas: [], board: exercise.board, revision: first)
  await history.wait()
  #expect(!history.canSaveComparison)
  #expect(history.comparison?.saved?.back.samples.first?.readings[.gust]?.value == 15)
}
