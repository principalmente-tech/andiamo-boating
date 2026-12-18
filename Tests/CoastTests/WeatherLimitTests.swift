import Foundation
import Testing

@testable import Coast

extension ComparisonTests {
  private func limits(_ value: String, boat: TripBoat = TripBoat()) -> TripBoat {
    var editor = BoatReview(boat: boat, speed: "", width: PassageWidth(), proposed: boat.profile)
    editor.edit(.windLimit, value)
    editor.edit(.gustLimit, value)
    editor.edit(.waveLimit, "1")
    return editor.boat
  }

  @Test func weatherLimitAcrossPassage() throws {
    let old = [series(.wind, 20), series(.gust, 20), series(.swell, 2)]
    let latest = [series(.wind, 20), series(.gust, 20.2), series(.swell, 2)]
    let comparison = try compare(old, latest, limits: limits("20"))
    #expect(comparison.planned.map(\.part) == [.out, .stop, .back])
    #expect(comparison.limit.count == 1)
    for part in CrossingPart.allCases {
      let report = comparison.latest[part].weather
      // The two-hour stay has two distinct gust windows.
      #expect(report.over == (part == .stop ? 2 : 1))
      #expect(
        report.findings.contains { $0.label.contains("At personal limit") && $0.field == .wind })
      #expect(report.findings.contains { $0.label.contains("20.2 kn") && $0.field == .gust })
      #expect(report.gaps.contains(.wave))
      #expect(comparison.saved?[part].weather.over == 0)
    }
    let unchanged = [series(.gust, 22)]
    for limit in ["25", "20"] {
      let same = try compare(unchanged, unchanged, limits: limits(limit))
      #expect(same.planned.isEmpty && same.limit.isEmpty)
      for sea in [same.saved, same.latest] {
        #expect(sea?.out.weather.over == (limit == "20" ? 1 : 0))
      }
    }
    let unset = try compare(old, latest)
    #expect(unset.latest.out.weather.summary.contains("No limit set"))
    #expect(unset.latest.out.weather.findings.isEmpty)
  }

  @Test func weatherLimitLocalityAndGustWindows() throws {
    let timing = TripTiming(homeZone: "Europe/Rome", departure: start, knots: 4)
    func sample(_ i: Int, _ gust: Double, coarse: Bool = false, single: Bool = false) throws
      -> SeaSample
    {
      let time = start + Double(i) * 1800
      let mark = SeaMark(
        point: a, nm: 0, time: time, courses: single ? [(1, 10)] : [], singleTime: single)
      let reading = try #require(series(.gust, gust).reading(at: time, nearshore: coarse))
      return SeaSample(mark: mark, readings: [.gust: reading])
    }
    let past = try sample(0, 25)
    let lower = try sample(1, 16)
    let end = try sample(2, 16)
    let boat = limits("20")
    let stay = SeaLeg([past, lower, end], timing: timing, boat: boat)
    #expect(stay.weather.over == 0)
    let regional = try sample(1, 25, coarse: true)
    let missing = SeaLeg([past, regional, end], timing: timing, boat: boat)
    #expect(missing.weather.over == 0 && missing.weather.gaps.contains(.gust))
    let clock = try sample(0, 20.01, single: true)
    let preview = SeaLeg([clock], timing: timing, boat: boat)
    #expect(preview.weather.over == 1)
    #expect(preview.weather.summary.contains("Single time"))
    #expect(preview.weather.findings.first?.spoken.contains("20.01 knots") == true)
    let expired = try compare(
      [series(.gust, 23)], [series(.gust, 23)], now: start + 39600, limits: boat)
    #expect(expired.latest.out.weather.gaps.contains(.gust))
    #expect(expired.saved?.out.weather.over == 0)
  }

  @MainActor @Test func weatherLimitOnlyProfileUpdate() async throws {
    let outing = try DepartureExercise(minute: 0, fuel: true)
    var book = outing.book
    var board = WarningBoard()
    board.now = outing.board.now
    for side in [Course.home, .out] {
      book.openPassage(book.passageID, side)
      let review = try PassageResult(book, areas: [outing.area], board: board)
      try book.approve(review, current: review)
    }
    let panel = try DeparturePanel(book, areas: [outing.area], board: board)
    await panel.wait()
    var updated = try #require(panel.version.boat.profile)
    updated.gustLimit = 20
    let review = BoatReview(
      boat: panel.version.boat, speed: panel.speed, width: panel.version.width, proposed: updated)
    #expect(review.boat.fuel == panel.version.boat.fuel)
    panel.applyBoat(review.boat, speed: panel.speed, width: panel.version.width)
    await panel.wait()
    let request = try panel.weatherCorrection()
    let next = try request.applying(to: book, areas: [outing.area], board: board)
    #expect(next.current?.revisions.last?.version.boat.inherited(.gustLimit) == true)
    #expect(next.current?.revisions.first?.version.boat.value(.gustLimit) == nil)
    panel.close()
  }

  @MainActor @Test func weatherLimitCorrection() async throws {
    let outing = try DepartureExercise(minute: 0)
    var book = outing.book
    var board = WarningBoard()
    board.now = outing.board.now
    for side in [Course.home, .out] {
      book.openPassage(book.passageID, side)
      let review = try PassageResult(book, areas: [outing.area], board: board)
      try book.approve(review, current: review)
    }
    let original = try #require(book.current?.revisions.first)
    var path = book.path
    path.insert(Point(11.44, 40.04), at: 1)
    try book.change(path)
    let panel = try DeparturePanel(book, areas: [outing.area], board: board)
    panel.switchToSelected(true)
    await panel.wait()
    let previous = panel.version.boat
    panel.applyBoat(limits("20", boat: previous), speed: panel.speed, width: panel.version.width)
    await panel.wait()
    let row = try #require(panel.current)
    let day = await panel.dayWeather(row)
    #expect(day.count == 3 && day.first?.hasPrefix("Outward") == true)
    #expect(day[1].hasPrefix("Stop") && day[2].hasPrefix("Home"))
    #expect(day.allSatisfy { !$0.contains("At limit") })
    #expect(!panel.canSaveComparison)
    let save = try panel.weatherCorrection()
    #expect(panel.stillMatches(save))
    panel.fuel.rate = "22"
    #expect(!panel.stillMatches(save))
    #expect(throws: PlotError.self) { try panel.weatherCorrection() }
    let next = try save.applying(to: book, areas: [outing.area], board: board)
    #expect(next.current?.revisions.count == 2)
    #expect(next.current?.revisions.last?.archive?.series == original.archive?.series)
    #expect(next.current?.revisions.last?.version.boat.value(.windLimit) == 20)
    #expect(next.current?.revisions.first?.version == original.version)
    #expect(next.path == path)
    #expect(PassageVersion(next.current!).boat == previous)
    #expect(throws: PlotError.self) {
      try save.applying(to: next, areas: [outing.area], board: board)
    }
    panel.close()
  }
}
