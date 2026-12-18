import Foundation
import Testing

@testable import Coast

extension SeaPassageTests {
  @Test func visitChanges() {
    let samples = [0.0, 1800, 3600].map { offset in
      let mark = SeaMark(point: a, nm: 0, time: start + offset, courses: [], singleTime: false)
      let fields = [
        forecast(.wave, [1.1, 2.2], coarse: true), forecast(.current, [0.2, 0.5]),
        forecast(.wind, [8, 12]),
      ]
      var values = [ForecastField: SeaReading]()
      for field in fields { values[field.field] = field.reading(at: start + offset) }
      return SeaSample(mark: mark, readings: values)
    }
    let timing = TripTiming(homeZone: "UTC", departure: start, knots: 9)
    let changes = SeaLeg(samples, timing: timing).changes
    #expect(changes.contains { $0.contains("Nearby water · coarse") && $0.contains("2.2 m") })
    #expect(changes.contains { $0.contains("Regional current") && $0.contains("0.5 kn") })
    #expect(changes.contains { $0.contains("Wind") && $0.contains("12 kn") })
  }
}
