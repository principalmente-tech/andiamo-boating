import Foundation
import Testing

@testable import Coast

extension SeaPassageTests {
  @Test func gapAndCoarseStop() throws {
    let t = TripTiming(homeZone: "UTC", departure: start, knots: 9)
    let times = [0.0, 600, 1200, 1800, 2400, 3000, 3600]
    let marks = times.map {
      SeaMark(point: a, nm: $0 / 400, time: start + $0, courses: [(1, 90)], singleTime: false)
    }
    let samples = marks.map { mark in
      var fields = [ForecastField: SeaReading]()
      for field in ForecastField.allCases {
        if field == .wave && mark.nm > 3 && mark.nm < 6 { continue }
        fields[field] = forecast(field, [1, 1]).reading(at: mark.time!)
      }
      return SeaSample(mark: mark, readings: fields)
    }
    let leg = SeaLeg(samples, timing: t)
    let gap = try #require(leg.gaps.first)
    #expect(abs((gap.end - gap.start) * 3600 - 1200) < 0.001)
    #expect(samples[0].missing.isEmpty)
    #expect(samples[gap.index].missing == [.wave])
    #expect(leg.coverage.contains { "66.7% · Waves" == $0 })
    let stopped = times.map { offset in
      let visit = SeaMark(point: a, nm: 0, time: start + offset, courses: [], singleTime: false)
      return SeaSample(
        mark: visit,
        readings: [.wave: forecast(.wave, [2, 3], coarse: true).reading(at: start + offset)!])
    }
    #expect(stopped.first?.details(t).joined().contains("Nearby water · coarse") == true)
    let stop = SeaLeg(stopped, timing: t)
    #expect(stop.coverage.count == 1)
    #expect(stop.coverage.first?.hasPrefix("0%") == true)
    #expect(!stop.jumps.contains { $0.label.contains("Peak") })
  }

  @Test func disjointAndSingleTime() throws {
    let p = Point(12.01, 39.5)
    let q = Point(12.41, 39.5)
    let line = Geodesic(p, q)!
    let buoy = line.point(at: line.meters / 2)
    var book = Personal()
    try book.start("Test", points: [p, q])
    func inspect(_ knots: Double? = 9, _ stay: Double? = 0) throws -> SeaPassage {
      let timing = TripTiming(
        homeZone: "Europe/Athens", departure: start, knots: knots, stay: stay,
        deadline: start + 32400)
      let row = try DeparturePreview(
        book, version: PassageVersion(book.current!), timing: timing, areas: [],
        board: WarningBoard())
      return try SeaPassage(row, series: [], areas: [], now: start)
    }
    let out = try inspect()
    #expect(out.stop.samples.count == 1)
    #expect(out.pair(at: buoy).back == nil)
    try book.addReturn(reverse: true)
    try book.change([q, line.point(at: 2000), p])
    #expect(try inspect().pair(at: buoy).shared)
    #expect(try inspect(9, nil).pair(at: buoy).back?.time == nil)
    #expect(try inspect(9, nil).pair(at: buoy, limit: true).back?.time != nil)
    let single = try inspect(nil)
    #expect(single.out.samples.allSatisfy { $0.singleTime && $0.time == start })
    #expect(single.stop.samples.isEmpty && single.out.coverage.isEmpty && single.out.rain.isEmpty)
    try book.change([q, Point(buoy.lon, buoy.lat + 0.0000001), p])
    let shifted = try inspect().pair(at: buoy)
    #expect(!shifted.shared)
    #expect(shifted.out?.point != shifted.back?.point)
    try book.change([q, Point(p.lon + 0.001, p.lat)], shared: .disconnect)
    let disconnected = try inspect()
    #expect(disconnected.pair(at: buoy).out?.time != nil)
    #expect(disconnected.pair(at: buoy).back?.time == nil)
  }

  @Test func stopClockFold() throws {
    let p = Point(12.01, 39.5)
    let q = Point(12.41, 39.5)
    var book = Personal()
    try book.start("Test", points: [p, q])
    let day = ISO8601DateFormatter().date(from: "2026-10-24T21:30:00Z")!
    let timing = TripTiming(
      homeZone: "Europe/Rome", departure: day, knots: Geodesic(p, q)!.nm, stay: 14400,
      stopZone: "Europe/Athens")
    let row = try DeparturePreview(
      book, version: PassageVersion(book.current!), timing: timing, areas: [], board: WarningBoard()
    )
    let stop = try SeaPassage(row, series: [], areas: [], now: start).stop
    let labels = stop.samples.compactMap { $0.details(timing).first }
    #expect(labels.contains { $0.contains("02:00 +02:00") && $0.contains("Europe/Athens") })
    #expect(labels.contains { $0.contains("02:00 +01:00") && $0.contains("Europe/Athens") })
  }
}
