import Foundation
import Testing

@testable import Coast

struct SeaPassageTests {
  let a = Point(0, 0)
  let b = Point(18 * 1852 / 6_378_137.0 * 180 / .pi, 0)
  let start = Date(timeIntervalSince1970: 1_783_674_000)

  @Test func spacingAndPasses() throws {
    let buoy = Geodesic(a, b)!.point(at: 9 * 1852)
    for speed in [2.0, 40] {
      let track = SeaTrack([a, b, a], start: start, knots: speed)
      let marks = try track.marks()
      for (l, r) in zip(marks, marks.dropFirst()) {
        #expect(r.nm - l.nm <= 1.000001)
        #expect(r.time!.timeIntervalSince(l.time!) <= 900.00001)
      }
      let passes = track.nearest(buoy)
      #expect(passes.count == 2)
      #expect(abs(passes[0].nm - 9) < 0.000001)
      #expect(abs(passes[1].nm - 27) < 0.000001)
      #expect(track.nearest(b).first?.courses.count == 2)
    }
  }

  @Test func compass() {
    #expect(SeaBearing.seas(22.499) == "head")
    #expect(SeaBearing.seas(22.5) == "starboard bow")
    #expect(SeaBearing.seas(-90) == "port beam")
    #expect(SeaBearing.seas(135) == "starboard quartering")
    #expect(SeaBearing.seas(180) == SeaBearing.seas(-180))
    #expect(SeaBearing.interpolate(359, 1, 0.5) == 0)
    #expect(SeaBearing.interpolate(1, 181, 0.5) == nil)
  }
}

extension SeaPassageTests {
  func forecast(
    _ field: ForecastField, _ values: [Double?], cell: Point = Point(0.05, 0.05),
    coarse: Bool = false
  ) -> ForecastSeries {
    ForecastSeries(
      field: field, cell: cell, grid: cell, start: start, values: values, retrieved: start - 400,
      issue: nil, expiry: start + 36000, revision: "r1", coarse: coarse)
  }

  @Test func readings() throws {
    let wave = forecast(.wave, [1.1, 2.0, nil])
    #expect(abs(try #require(wave.reading(at: start + 1200)?.value) - 1.4) < 0.00001)
    #expect(wave.reading(at: start + 4800) == nil)
    #expect(wave.reading(at: start - 60) == nil)
    let gust = forecast(.gust, [9, 18, nil])
    #expect(gust.reading(at: start + 1)?.value == 18)
    #expect(gust.reading(at: start + 3600)?.value == 18)
    #expect(gust.reading(at: start + 3601) == nil)
    let turn = try #require(SeaTrack([a, b, a], start: start, knots: 18).nearest(b).first)
    var fields = [ForecastField: SeaReading]()
    for (field, value) in [
      (ForecastField.wave, 1.1), (.waveDirection, 90), (.swellDirection, 270),
      (.currentDirection, 90),
    ] {
      fields[field] = forecast(field, [value, value]).reading(at: start + 3600)
    }
    let s = SeaSample(mark: turn, readings: fields)
    #expect(s.turn)
    #expect(s.compact.contains("head seas"))
    #expect(s.compact.contains("following seas"))
    #expect(s.compact.contains("swell"))
    let details = s.details(TripTiming(homeZone: "UTC", departure: start, knots: 18)).joined()
    #expect(details.contains("with"))
    #expect(details.contains("against"))
    #expect(details.contains("Grid") && details.contains(MeteoProduct.marine.resolution))
    #expect(details.contains("Expires"))
  }

  @Test func timesAndCells() throws {
    let path = SeaTrack([Point(0.0999, 40), Point(0.1001, 40)], start: start, knots: 40)
    #expect(try path.marks().contains { abs($0.point.lon - 0.1) < 1e-9 })
    let dense = SeaTrack([a, Point(0.01, 0), Point(0.02, 0), b], start: start, knots: 9)
    let samples = try dense.marks().map { mark in
      let t = mark.time!
      let i = min(2, Int(mark.nm / 3))
      let rain = [1.0, 4, 2][i]
      let cell = Point(Double(i), 0)
      var fields = [ForecastField: SeaReading]()
      fields[.rain] = forecast(.rain, [0, rain, 0], cell: cell).reading(at: t)
      fields[.visibility] = forecast(.visibility, [80, 90, nil]).reading(at: t)
      fields[.gust] = forecast(.gust, [10, 28, 12]).reading(at: t)
      return SeaSample(mark: mark, readings: fields)
    }
    let summary = SeaLeg(samples, timing: TripTiming(homeZone: "UTC", departure: start, knots: 9))
    #expect(
      summary.coverage.contains { $0.contains("50%") && $0.lowercased().contains("visibility") })
    #expect(summary.rain.contains { $0.contains("1–4 mm") })
    #expect(summary.jumps.contains { $0.label.contains("28") })
  }
}

extension SeaPassageTests {
  @Test func passage() throws {
    let origin = Point(11.1, 40)
    let stop = Point(11.499, 40)
    let line = Geodesic(origin, stop)!
    let buoy = line.point(at: line.meters / 2)
    var book = Personal()
    try book.start("Sea", points: [origin, line.point(at: 5000), stop])
    try book.addReturn(reverse: true)
    var chart = Snapshot()
    chart.downloaded = start - 3600
    chart.area = Bounds(Point(11, 39), Point(12, 41))
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    chart.revisions = ["first", "chart"]
    let area = SavedArea(id: UUID(), name: "Sea", chart: chart)
    var board = WarningBoard()
    board.now = start - 60
    let t = TripTiming(
      homeZone: "Europe/Rome", departure: start, knots: line.nm / 2, stay: 10800,
      deadline: start + 32400)
    let row = try DeparturePreview(
      book, version: PassageVersion(book.current!), timing: t, areas: [area], board: board)
    let cell = MeteoBatch.cell(buoy)
    let fields = [
      forecast(.wave, Array(repeating: 1.1, count: 10), cell: cell),
      forecast(.waveDirection, Array(repeating: 90, count: 10), cell: cell),
    ]
    let still = forecast(.wave, Array(repeating: 0, count: 10), cell: cell)
    let calm = SeaPassage.pair(
      row, series: [still, fields[1]], areas: [area], now: start, at: buoy)
    #expect(calm.out?.readings[.waveDirection] == nil)
    let sea = try SeaPassage(row, series: fields, areas: [area], now: start)
    let pair = sea.pair(at: buoy)
    #expect(pair.shared)
    #expect(abs(try #require(pair.out?.time).timeIntervalSince(start + 3600)) < 0.001)
    #expect(abs(try #require(pair.back?.time).timeIntervalSince(start + 21600)) < 0.001)
    #expect(pair.out?.compact.contains("head seas") == true)
    #expect(pair.back?.compact.contains("following seas") == true)
    #expect(sea.stop.samples.first?.time == row.schedule.arrival)
    #expect(sea.stop.samples.last?.time == row.schedule.leave)
    #expect(sea.stop.samples.allSatisfy { $0.mark.courses.isEmpty })
    #expect(
      SeaPassage.pair(row, series: fields, areas: [area], now: start + 40000, at: buoy).out?
        .readings.isEmpty == true)
  }
}
