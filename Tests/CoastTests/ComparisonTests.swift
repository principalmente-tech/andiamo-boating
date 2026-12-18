import Foundation
import Testing

@testable import Coast

struct ComparisonTests {
  let start = Date(timeIntervalSince1970: 1_783_674_000)
  let a = Point(11.43, 40.05)
  let b = Point(11.47, 40.05)
  let cell = Point(11.45, 40.05)

  func series(
    _ field: ForecastField, _ amount: Double, shift: Double = 0, age: Double = 600, hole: Int? = nil
  ) -> ForecastSeries {
    var values = [Double?](repeating: amount, count: 12)
    if let hole { values[hole] = nil }
    return ForecastSeries(
      field: field, cell: cell, grid: Point(cell.lon + shift, cell.lat), start: start,
      values: values, retrieved: start - age, issue: start - age - 30,
      expiry: start + 39600, revision: "r\(age)", coarse: false)
  }

  func compare(
    _ old: [ForecastSeries], _ new: [ForecastSeries], repeated: Bool = false, now: Date? = nil,
    limits: TripBoat = TripBoat()
  ) throws -> CrossingComparison {
    var book = Personal()
    try book.start("Day", points: repeated ? [a, b, a, b] : [a, b])
    try book.addReturn(reverse: true)
    var chart = Snapshot()
    chart.downloaded = start - 3600
    chart.area = Bounds(Point(11, 39), Point(12, 41))
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    chart.revisions = ["first", "chart"]
    var area = SavedArea(id: UUID(), name: "Day", chart: chart)
    var board = WarningBoard()
    board.now = start
    let timing = TripTiming(
      homeZone: "Europe/Rome", departure: start, knots: Geodesic(a, b)!.nm, stay: 7200,
      deadline: start + 36000)
    var version = PassageVersion(book.current!)
    version.boat = limits
    let row = try DeparturePreview(
      book, version: version, timing: timing, areas: [area], board: board)
    area.forecasts = old
    let saved = CrossingArchive(row.version, areas: [area], now: start)
    area.forecasts = new
    return try CrossingComparison(
      row, areas: new.isEmpty ? [] : [area], archive: saved, now: now ?? start)
  }

  @Test func groupedChangesAndSameDisplay() throws {
    let old = [series(.gust, 15), series(.wind, 11)]
    for gust in [20.0, 22] {
      let result = try compare(old, [series(.wind, 8), series(.gust, gust)])
      #expect(result.planned.map(\.part) == [.out, .stop, .back])
      #expect(result.limit.count == 1)
      let sample = try #require(result.latest.out.samples.first)
      #expect(result.saved?.out.samples.first?.readings[.gust]?.value == 15)
      #expect(sample.readings[.gust]?.value == gust)
      #expect(result.planned.first?.fields == [.wind, .gust])
      #expect(result.summary != nil)
    }
    let identical = try compare(old, [series(.wind, 11), series(.gust, 15, age: 5)])
    #expect(identical.planned.isEmpty && identical.hasComparable)
    let fresh = try compare([series(.gust, 15, age: 21600)], [series(.gust, 15)])
    #expect(fresh.planned.isEmpty && fresh.limit.isEmpty)
    #expect(fresh.saved?.out.samples.first?.compact.contains("Stale") == true)
    let rounded = try compare([series(.gust, 21.1)], [series(.gust, 21.3)])
    #expect(rounded.planned.isEmpty)
  }

  @Test func changedSampleAndIndependentWater() throws {
    let old = [series(.wave, 1), series(.waveDirection, 90)]
    let shifted = try compare(old, [series(.wave, 1, shift: 0.04)])
    #expect(shifted.latest.out.samples.map(\.point) == shifted.saved?.out.samples.map(\.point))
    let first = try #require(shifted.latest.out.samples.last)
    #expect(shifted.details(first).joined().contains("Different sample"))
    let missing = try compare(old, [])
    #expect(missing.latest.out.samples.first?.readings.isEmpty == true)
    #expect(missing.saved?.out.samples.first?.readings[.wave]?.value == 1)
    #expect(missing.planned.first?.fields.contains(.waveDirection) == true)
    let new = try compare([], old)
    #expect(new.planned.isEmpty && !new.hasComparable)
    #expect(new.firstCoverage.count == 4)
  }

  @Test func repeatedPassAndLostHour() throws {
    let old = [series(.wave, 1), series(.waveDirection, 90)]
    let result = try compare(
      old, [series(.wave, 1, hole: 2), series(.waveDirection, 270)], repeated: true)
    let stretches = result.planned.filter { $0.part == .out }
    #expect(stretches.count == 3)
    #expect(stretches[1].target.nm >= Geodesic(a, b)!.nm - 0.00001)
    #expect(stretches[1].fields.contains(.wave))
    let expired = try compare(old, old, now: start + 39600)
    #expect(!expired.hasComparable)
    #expect(expired.details(expired.latest.out.samples[0]).joined().contains("Expired"))
  }
}

extension ComparisonTests {
  @MainActor @Test func preserveFocusAndBaseline() async throws {
    let outing = try DepartureExercise(minute: 0)
    var book = outing.book
    var board = WarningBoard()
    board.now = outing.board.now
    func area(_ gust: Double) -> SavedArea {
      var copy = outing.area
      copy.forecasts = copy.forecasts.map { source in
        guard source.field == .gust else { return source }
        return ForecastSeries(
          field: .gust, cell: source.cell, grid: source.grid,
          start: source.start, values: Array(repeating: gust, count: 13),
          retrieved: source.retrieved, issue: nil, expiry: source.expiry,
          revision: "Training", coarse: false)
      }
      return copy
    }
    for side in [Course.home, .out] {
      book.openPassage(book.passageID, side)
      let review = try PassageResult(book, areas: [area(15)], board: board)
      try book.approve(review, current: review)
    }
    let original = try #require(book.current?.revisions.first)
    let panel = try DeparturePanel(book, areas: [], board: board, revision: original)
    await panel.wait()
    panel.restore(Landmark(outing.area.chart.center, home: true))
    panel.showLimit(true)
    panel.inspectSaved(true)
    await panel.wait()
    let focus = try #require(panel.pair?.back)
    #expect(focus.readings[.gust]?.value == 15)
    for gust in [20.0, 22] {
      panel.reload([area(gust)], board: board)
      await panel.wait()
      #expect(panel.pair?.back?.time == focus.time && panel.pair?.back?.point == focus.point)
      #expect(panel.savedReadings && panel.atLimit)
      #expect(panel.comparison?.latest.limit.samples.first?.readings[.gust]?.value == gust)
      #expect(panel.pair?.back?.readings[.gust]?.value == 15)
      #expect(panel.comparison?.planned.count == 3 && panel.comparison?.limit.count == 1)
    }
    panel.inspectSaved(false)
    await panel.wait()
    #expect(panel.pair?.back?.readings[.gust]?.value == 22)
    panel.clock.pick(start + 1800)
    await panel.wait()
    #expect(panel.matchingRevision == nil && panel.comparison?.saved == nil)
    panel.close()
  }
}
