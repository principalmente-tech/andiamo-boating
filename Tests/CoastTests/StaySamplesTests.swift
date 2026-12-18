import Foundation
import Testing

@testable import Coast

struct StaySamplesTests {
  let start = Date(timeIntervalSince1970: 1_783_674_000)
  let a = Point(11.11, 40.05)
  let b = Point(11.19, 40.05)

  @Test func pairedClockBoundariesAndRevisitedWater() throws {
    let speed = try #require(Geodesic(a, b)).nm
    let now = start + 317
    let timing = TripTiming(
      homeZone: "Europe/Rome", departure: now, knots: speed, deadline: now + 10800)
    let pair = try StaySamples(
      path: [a, b, a], timing: timing, now: now, areas: [], limit: now + 2310, saved: nil,
      boat: TripBoat())
    let limit = try #require(pair.limit)
    for leg in [pair.leave, pair.stay, limit] {
      #expect(leg.samples.contains { $0.time == start + 3600 })
      for (l, r) in zip(leg.samples, leg.samples.dropFirst()) {
        #expect(r.nm - l.nm <= 1.000001)
        #expect(r.time!.timeIntervalSince(l.time!) <= 900.00001)
      }
      #expect(!leg.gaps.isEmpty)
      #expect(leg.samples.contains { $0.turn && $0.mark.courses.count == 2 })
    }
    #expect(pair.leave.samples.map(\.point) == pair.stay.samples.map(\.point))
    #expect(pair.leave.samples.map(\.point) == limit.samples.map(\.point))
    for (l, r) in zip(pair.leave.samples, pair.stay.samples) {
      #expect(r.time!.timeIntervalSince(l.time!) == 1800)
    }
    #expect(pair.index(near: a, selectedNM: nil) == 0)
    #expect(pair.index(near: a, selectedNM: speed * 2) == pair.leave.samples.count - 1)
    let selected = pair.stay.samples.first { $0.time == start + 3600 }!.nm
    let next = try StaySamples(
      path: [a, b, a], timing: timing, now: now + 720, areas: [], limit: nil, saved: nil,
      boat: TripBoat(), selectedNM: selected)
    #expect(abs(next.leave.samples[next.index(near: a, selectedNM: selected)].nm - selected) < 1e-9)
  }
}

extension StaySamplesTests {
  @Test func changedSeasPerReadingGapsAndExpiry() throws {
    let cell = MeteoBatch.cell(a)
    func forecast(_ field: ForecastField, _ values: [Double?]) -> ForecastSeries {
      ForecastSeries(
        field: field, cell: cell, grid: cell, start: start, values: values, retrieved: start - 60,
        issue: nil, expiry: start + 10800, revision: "r2", coarse: false)
    }
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 39), Point(12, 41))
    chart.downloaded = start
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    chart.revisions = ["chart", "detail"]
    var area = SavedArea(id: UUID(), name: "Bay", chart: chart)
    area.forecasts = [
      forecast(.gust, [10, 15, 21]), forecast(.wave, [1, 2, 1]),
      forecast(.waveDirection, [90, 90, nil]),
      forecast(.swell, [2, 2, 2]), forecast(.swellDirection, [270, 270, 270]),
      forecast(.visibility, [1000, 600, 800]), forecast(.rain, [1, 3, 6]),
    ]
    let speed = try #require(Geodesic(a, b)).nm
    let clock = TripTiming(homeZone: "Europe/Rome", departure: start, knots: speed)
    let samples = try StaySamples(
      path: [a, b], timing: clock, now: start, areas: [area], limit: nil, saved: nil,
      boat: TripBoat())
    let end = try #require(samples.stay.samples.last)
    #expect(end.readings[.wave]?.value == 1.5)
    #expect(end.readings[.waveDirection] == nil)
    #expect(end.readings[.gust]?.value == 21)
    #expect(samples.leave.samples[0].compact.contains("following swell"))
    #expect(samples.stay.rain.count == 2)
    #expect(samples.stay.jumps.contains { $0.label.contains("Minimum Visibility") })
    #expect(samples.stay.gaps.contains { $0.label.contains("Waves from") })
    #expect(
      samples.changes.contains { $0.label.contains("Waiting 30 min") && $0.label.contains("Waves") }
    )
    let first = samples.leave.samples[0]
    #expect(first.revision(from: samples.stay.samples[0], boat: TripBoat()) == "Different sample")
    let old = SeaSample(
      mark: first.mark, readings: [.wave: forecast(.wave, [1.8]).reading(at: start)!])
    #expect(first.revision(from: old, boat: TripBoat()).contains("Waves"))
    let expired = try StaySamples(
      path: [a, b], timing: clock, now: start + 10800, areas: [area], limit: nil, saved: nil,
      boat: TripBoat())
    #expect(expired.stay.samples.allSatisfy { $0.readings.isEmpty })
  }
}

extension StaySamplesTests {
  @Test func archivedReadingsRequireSameTimeCourseAndPosition() throws {
    let cell = MeteoBatch.cell(a)
    func waves(_ height: Double) -> ForecastSeries {
      ForecastSeries(
        field: .wave, cell: cell, grid: cell, start: start,
        values: Array(repeating: height, count: 7), retrieved: start, issue: nil,
        expiry: start + 36000, revision: "\(height)", coarse: false)
    }
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 39), Point(12, 41))
    chart.downloaded = start
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    chart.revisions = ["chart", "detail"]
    var area = SavedArea(id: UUID(), name: "Bay", chart: chart)
    area.forecasts = [waves(1)]
    let speed = try #require(Geodesic(a, b)).nm
    let timing = TripTiming(
      homeZone: "Europe/Rome", departure: start, knots: speed, stay: 3600, deadline: start + 18000)
    var book = Personal()
    try book.start("Bay", points: [b, a])
    try book.addReturn(reverse: true)
    var board = WarningBoard()
    board.now = start
    let preview = try DeparturePreview(
      book, version: PassageVersion(book.plans[0]), timing: timing, areas: [area], board: board)
    book = try preview.applying(to: book, areas: [area], board: board)
    for course in [Course.home, .out] {
      book.openPassage(book.passageID, course)
      let review = try PassageResult(book, areas: [area], board: board)
      try book.approve(review, current: review)
    }
    let route = try #require(FollowRoute(book.plans[0], direction: .out))
    let now = try #require(route.savedSchedule?.leave)
    area.forecasts = [waves(1.5)]
    let samples = try StaySamples(
      path: route.back, timing: timing, now: now, areas: [area], limit: route.savedSchedule?.limit,
      saved: route, boat: route.boat)
    let leave = samples.details(samples.leave, index: 0)
    #expect(leave.contains("Against Saved · Updated · Waves"))
    #expect(leave.contains { $0.contains("Waves 1 m") })
    #expect(leave.contains { $0.contains("Waves 1.5 m") })
    #expect(samples.details(samples.stay, index: 0).contains("Against Saved · Different sample"))
    #expect(samples.changes.contains { $0.label.contains("Leave now vs Saved") })
    #expect(samples.changes.contains { $0.label.contains("At limit vs Saved") })
    #expect(!samples.changes.contains { $0.label.contains("Waiting") })
    #expect(route.savedArchive?.series == [waves(1)])
    let mark = samples.leave.samples[0]
    let reverse = SeaMark(
      point: mark.point, nm: mark.nm, time: mark.time, courses: [(1, 270)], singleTime: false)
    #expect(
      mark.revision(from: SeaSample(mark: reverse, readings: mark.readings), boat: route.boat)
        == "Different sample")
    let diversion = try StaySamples(
      path: [a, Point(11.15, 40.06), b], timing: timing, now: now, areas: [area], limit: nil,
      saved: route, boat: route.boat)
    #expect(
      diversion.details(diversion.leave, index: 0).first?.contains("Return path changed") == true)
  }
}
