import Foundation
import Testing

@testable import Coast

@Test func departureVisibleLandmark() throws {
  let p = ChartProjection(center: Point(9, 44), span: 0.1, width: 390, height: 320)
  let track = [Point(8.8, 44), Point(9.1, 44)]
  let hit = try #require(p.landmark(out: [], back: track))
  #expect(hit.home)
  #expect(abs(hit.point.lon - 9) < 0.001)
  #expect(p.landmark(out: [Point(8, 44), Point(8.2, 44)], back: []) == nil)
  #expect(p.following(hit.point) == nil)
  let center = try #require(p.following(track[1]))
  #expect(center.lon > 9.05 && center.lon < 9.1)
  #expect(p.direction(to: track[0]) == "West")
  #expect(p.direction(to: hit.point) == nil)
}

@MainActor @Test func departureLandmarkReplay() async throws {
  let scene = try DepartureExercise(minute: 0)
  let mode = ProcessInfo.processInfo.environment["CROSSING_REPLAY"]
  let folder = URL(fileURLWithPath: mode ?? NSTemporaryDirectory()).appendingPathComponent(
    mode == nil ? UUID().uuidString : "crossing")
  defer { if mode == nil { try? FileManager.default.removeItem(at: folder) } }
  let store = RecordFile<Personal>(url: folder.appendingPathComponent("personal"))
  let anchor = Landmark(scene.area.chart.center, home: false)
  if mode == nil || ProcessInfo.processInfo.environment["REPLAY_MODE"] == "write" {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var book = scene.book
    let row = try #require(try PassageResult(book, areas: [scene.area], board: scene.board).preview)
    book = try row.applying(to: book, areas: [scene.area], board: scene.board, landmark: anchor)
    for side in [Course.home, .out] {
      book.openPassage(book.passageID, side)
      let review = try PassageResult(book, areas: [scene.area], board: scene.board)
      try book.approve(review, current: review)
    }
    try store.write(book)
    if mode != nil { return }
  }
  let book = try #require(try store.read())
  let revision = try #require(book.current?.revisions.last)
  #expect(revision.landmark == anchor)
  let panel = try DeparturePanel(book, areas: [], board: scene.board, revision: revision)
  await panel.wait()
  panel.inspectSaved(true)
  await panel.wait()
  let pair = try #require(panel.pair)
  #expect(pair.shared)
  #expect(pair.out?.compact.contains("head") == true)
  #expect(pair.back?.compact.contains("following") == true)
  #expect(panel.current?.headline != nil)
  panel.inspectSaved(false)
  panel.clock.pick(scene.board.now + 5400)
  panel.clock.pick(scene.board.now + 4620)
  await panel.wait()
  #expect(panel.landmark == anchor)
  #expect(panel.current?.schedule.marginLabel == "+103 min spare")
  #expect(panel.pair?.out?.compact.contains("head") == false)
  panel.close()
}

@Test func departureScrubEquivalence() throws {
  let scene = try DepartureExercise(minute: 0)
  let row = try #require(
    try PassageResult(scene.book, areas: [scene.area], board: scene.board).preview)
  let sea = try SeaPassage(
    row, series: scene.area.forecasts, areas: [scene.area], now: scene.board.now)
  for leg in [sea.out, sea.back, sea.limit] {
    for (index, sample) in leg.samples.enumerated() {
      let fraction = sample.nm / leg.samples.last!.nm
      #expect(leg.index(at: fraction) == index)
      #expect(
        leg.step(from: sample.nm - 2e-9, forward: true) == leg.step(from: sample.nm, forward: true))
      #expect(
        leg.step(from: sample.nm, forward: true)
          == (index + 1 < leg.samples.count ? index + 1 : nil))
      #expect(leg.step(from: sample.nm, forward: false) == (index == 0 ? nil : index - 1))
    }
  }
}

@MainActor @Test func departureComparisonControls() async throws {
  let scene = try DepartureExercise(minute: 0)
  let panel = try DeparturePanel(scene.book, areas: [scene.area], board: scene.board)
  let view = ChartProjection(center: scene.area.chart.center, span: 0.015, width: 390, height: 500)
  panel.aim(view)
  await panel.wait()
  let anchor = try #require(panel.landmark)
  let outward = try #require(panel.pair?.out)
  #expect(panel.timing.crossingTime(outward.time) == "12:00")
  #expect(outward.spoken(panel.timing).contains("knots"))
  #expect(outward.details(panel.timing).contains { $0.contains("Regional current with") })
  #expect(
    panel.pair?.back?.details(panel.timing).contains { $0.contains("Regional current against") }
      == true)
  #expect(panel.timing.crossingTime(panel.pair?.back?.time) == "17:00")
  panel.showLimit(true)
  await panel.wait()
  #expect(panel.timing.crossingTime(panel.pair?.back?.time) == "19:00")
  #expect(panel.current?.limit?.canReview == false)
  panel.showLimit(false)
  panel.clock.pick(scene.board.now + 5400)
  await panel.wait()
  #expect(panel.timing.crossingTime(panel.pair?.back?.time) == "17:30")
  #expect(panel.current?.back.canReview == false)
  #expect(panel.landmark == anchor)
  panel.clock.pick(scene.board.now + 3600)
  panel.search(.out)
  await panel.wait()
  let suggestion = try #require(panel.detour?.version)
  panel.clock.pick(scene.board.now + 4620)
  await panel.wait()
  #expect(panel.showingDetour && panel.current?.version == suggestion)
  panel.showSuggestion(false)
  await panel.wait()
  #expect(panel.landmark == anchor)
  #expect(panel.current?.version == PassageVersion(scene.book.current!))
  #expect(panel.current?.schedule.marginLabel == "+103 min spare")
  panel.close()
}

@MainActor @Test func departureSavedNeverBorrows() async throws {
  let scene = try DepartureExercise(minute: 0)
  var book = scene.book
  let gate = scene.area.chart.center
  let target = Landmark(gate, home: false)
  let original = try #require(
    try PassageResult(book, areas: [scene.area], board: scene.board).preview)
  book = try original.applying(to: book, areas: [scene.area], board: scene.board, landmark: target)
  for side in [Course.home, .out] {
    book.openPassage(book.passageID, side)
    let review = try PassageResult(book, areas: [scene.area], board: scene.board)
    try book.approve(review, current: review)
  }
  let revision = try #require(book.current?.revisions.last)
  var update = scene.area
  var board = scene.board
  board.now += 10
  update.forecasts = [.wave, .visibility].map { field in
    ForecastSeries(
      field: field, cell: MeteoBatch.cell(gate), grid: gate, start: board.now + 3590,
      values: Array(repeating: field == .wave ? 2.5 : 1000, count: 12), retrieved: board.now,
      issue: nil,
      expiry: board.now + 90000, revision: "updated", coarse: false)
  }
  let panel = try DeparturePanel(book, areas: [update], board: board)
  await panel.wait()
  #expect(panel.pair?.out?.readings[.wave]?.value == 2.5)
  panel.inspectSaved(true)
  await panel.wait()
  #expect(panel.pair?.out?.readings[.wave]?.value == 1.1)
  #expect(panel.pair?.out?.readings[.visibility] == nil)
  #expect(panel.pair?.out?.readings[.wave]?.source.revision == "Training")
  #expect(panel.matchingRevision?.id == revision.id)
  board.now += 86400 + 3600
  panel.reload([update], board: board)
  await panel.wait()
  #expect(panel.pair?.out?.readings.isEmpty == true)
  panel.close()
}

@Test func departureDivergingReplay() throws {
  let scene = try DepartureExercise(minute: 0, diverging: true)
  let row = try #require(
    try PassageResult(scene.book, areas: [scene.area], board: scene.board).preview)
  let pair = SeaPassage.pair(
    row, series: scene.area.forecasts, areas: [scene.area], now: scene.board.now,
    at: scene.area.chart.center)
  #expect(!pair.shared && pair.out != nil && pair.back != nil)
}

@Test func departureConflictingModelRuns() throws {
  let scene = try DepartureExercise(minute: 0)
  let gate = scene.area.chart.center
  let row = try #require(
    try PassageResult(scene.book, areas: [scene.area], board: scene.board).preview)
  let series = scene.area.forecasts
  let later = ForecastSeries(
    field: .wave, cell: MeteoBatch.cell(gate), grid: gate,
    start: scene.board.now + 3600, values: [2, 2], retrieved: scene.board.now + 5, issue: nil,
    expiry: scene.board.now + 10000, revision: "second", coarse: false)
  let result = SeaPassage.pair(
    row, series: series + [later], areas: [scene.area], now: scene.board.now + 10, at: gate)
  #expect(result.out?.readings[.wave]?.value == 2)
  #expect(result.out?.readings[.waveDirection] == nil)
  #expect(result.back?.readings[.waveDirection]?.value == 90)
}

@Test func departureSummaryFollowsInspectedLeg() throws {
  for diverging in [false, true] {
    let scene = try DepartureExercise(minute: 0, diverging: diverging)
    let anchor = try #require(scene.book.current?.work?.landmark)
    #expect(anchor.point == scene.area.chart.center)
    let row = try #require(
      try PassageResult(scene.book, areas: [scene.area], board: scene.board).preview)
    let sea = try SeaPassage(
      row, series: scene.area.forecasts, areas: [scene.area], now: scene.board.now)
    let pair = sea.pair(at: anchor.point)
    let summary = sea.summary(pair, timing: row.timing, limit: false)
    #expect(summary.home.contains("1.1 m"))
    #expect(summary.home.contains("following seas"))
    #expect(summary.home.contains("NM") == diverging)
    #expect(summary.gaps.contains { $0.hasPrefix("Outward elsewhere") && $0.contains("Gusts") })
    #expect(summary.gaps.contains { $0.hasPrefix("Home here") && $0.contains("Wind") })
    if !diverging {
      #expect(summary.home.contains("17:00"))
      let limit = sea.summary(
        sea.pair(at: anchor.point, limit: true), timing: row.timing, limit: true)
      #expect(limit.home.contains("At limit") && limit.home.contains("19:00"))
      #expect(limit.gaps.contains { $0.hasPrefix("At limit here") })
    }
  }
}
