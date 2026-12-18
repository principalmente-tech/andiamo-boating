import Foundation
import Testing

@testable import Coast

extension SeaPassageTests {
  @Test func compareVisitShelterIntervals() throws {
    let rule = ShelterSector(
      field: .wind, fromTrue: 358, untilTrue: 2, meaning: .protection, point: a,
      valid: DateInterval(start: start, duration: 7200), revision: "Controlled v1",
      credit: "Fixture")
    let timing = TripTiming(homeZone: "UTC", departure: start, knots: 9, stopZone: "UTC")
    func compare(_ rules: [ShelterSector], coarse: Bool = false, at point: Point? = nil) throws
      -> VisitShelter
    {
      var feature = Feature(id: "one", kind: "anchorage", paths: [[a]])
      feature.sectors = rules
      let reopened = try JSONDecoder().decode(Feature.self, from: JSONEncoder().encode(feature))
      let stop = Stop(reopened, point: a, downloaded: start)
      let fields = [
        forecast(.windDirection, [359, 1, 5, nil], coarse: coarse),
        forecast(.wind, [7, 8, 9, 9], coarse: coarse),
        forecast(.swell, [1, 1, 1, 1]), forecast(.swellDirection, [nil, 1, nil, nil]),
        forecast(.waveDirection, [1, 1, 1, 1]),
      ]
      let samples = (0...6).map { index in
        let time = start + Double(index) * 1800
        let mark = SeaMark(point: a, nm: 0, time: time, courses: [], singleTime: false)
        var values = [ForecastField: SeaReading]()
        for field in fields { values[field.field] = field.reading(at: time) }
        return SeaSample(mark: mark, readings: values)
      }
      return VisitShelter(
        stop: stop, point: point ?? a, timing: timing, visit: SeaLeg(samples, timing: timing))
    }
    let result = try compare([rule])
    #expect(result.summary[0].contains(timing.label(start + 4500)))
    #expect(result.summary[0].contains("Outside documented protection"))
    #expect(result.summary[1].contains("Forecast gap"))
    #expect(
      result.details.contains { $0.contains("from 000° true") && $0.contains("Protected sector") })
    #expect(
      result.details.contains {
        $0.contains(timing.label(start + 7200)) && $0.contains("Forecast gap")
          && $0.contains("9 kn")
      })
    #expect(try compare([]).summary.allSatisfy { $0.contains("Local shelter unknown") })
    #expect(try compare([rule], at: b).summary[0].contains("Local shelter unknown"))
    #expect(try compare([rule], coarse: true).summary[0].contains("Regional"))
    #expect(try compare([rule], coarse: true).summary[0].contains("Local shelter unknown"))
    var exposed = rule
    exposed.meaning = .exposure
    #expect(try compare([exposed]).summary[0].contains("Exposed sector"))
    #expect(try compare([rule, exposed]).summary[0].contains("Local shelter unknown"))
    exposed.valid = DateInterval(start: start - 3600, duration: 3400)
    #expect(try compare([exposed]).summary[0].contains("Local shelter unknown"))
  }
}

extension SeaPassageTests {
  @Test func stopIndexReplayVisitShelter() throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["STOP_REPLAY"], let mode = env["REPLAY_MODE"],
      ["seed", "replace", "updated"].contains(mode)
    else { return }
    try #require(env["ANDIAMO_DENY_NETWORK"] == "1")
    let store = LocalStore(directory: URL(fileURLWithPath: path).appendingPathComponent("sectors"))
    let pin = Point(7.51, 43.78)
    var feature = Feature(
      id: "first", kind: "anchorage", paths: [[pin]], tags: ["wind": "protected"])
    var chart = Snapshot()
    chart.area = Bounds(Point(7.50, 43.77), Point(7.52, 43.79))
    chart.revisions = ["base", "2" + listingRevision]
    chart.downloaded = start
    if mode == "seed" {
      feature.sectors = [
        ShelterSector(
          field: .wind, fromTrue: 358, untilTrue: 2, meaning: .protection,
          point: pin, valid: DateInterval(start: start, duration: 7200), revision: "Controlled v1",
          credit: "Fixture")
      ]
      chart.features = [feature]
      try store.promote(chart, id: UUID(), name: "Visit", pinned: false)
      return
    }
    let area = try #require(store.library(now: start, permitted: true).first)
    let stop = try #require(
      StopIndex(snapshot: area.chart, gems: [], now: start).stops.first { $0.id == "first" })
    let timing = TripTiming(homeZone: "UTC", departure: start, knots: 9, stopZone: "UTC")
    let samples = (0...4).map { index in
      let time = start + Double(index) * 1800
      let mark = SeaMark(point: pin, nm: 0, time: time, courses: [], singleTime: false)
      var values = [ForecastField: SeaReading]()
      values[.wind] = forecast(.wind, [8, 8, 8]).reading(at: time)
      values[.windDirection] = forecast(.windDirection, [359, 1, 5]).reading(at: time)
      return SeaSample(mark: mark, readings: values)
    }
    let result = VisitShelter(
      stop: stop, point: pin, timing: timing, visit: SeaLeg(samples, timing: timing))
    if mode == "replace" {
      #expect(result.summary[0].contains("Protected sector"))
      #expect(result.summary[0].contains(timing.label(start + 4500)))
      chart.features = [feature]
      chart.revisions = ["base", "3" + listingRevision]
      chart.downloaded = start + 60
      try store.promote(chart, id: area.id, name: "Visit", pinned: false)
    } else {
      #expect(stop.feature?.sectors == nil)
      #expect(result.summary.allSatisfy { $0.contains("Local shelter unknown") })
      #expect(!result.details.joined().contains("Protected sector"))
    }
  }
}
