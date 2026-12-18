import Coast
import Foundation
import Testing

struct TripMeasurementTests {
  private let epoch = Date(timeIntervalSinceReferenceDate: 0)

  // Along the equator the ellipsoid has constant radius a, giving an independent metre reference.
  private func fix(_ seconds: Double, _ east: Double = 0, error: Double = 2) -> TripFix {
    TripFix(
      point: Point(east * 180 / (.pi * 6_378_137), 0),
      time: epoch.addingTimeInterval(seconds), error: error)
  }

  @Test func uncertaintyAndAge() {
    for error in [0.0, 30] {
      for age in [0.0, 10] {
        #expect(fix(-age, error: error).reliable(at: epoch, precise: true))
      }
    }
    for error in [-0.001, 30.001, .nan, .infinity] {
      #expect(!fix(0, error: error).reliable(at: epoch, precise: true))
    }
    for age in [-0.001, 10.001, .nan, .infinity] {
      #expect(!fix(-age).reliable(at: epoch, precise: true))
    }
    for point in [Point(0, 90.1), Point(-180.1, 0), Point(.nan, 0), Point(0, .infinity)] {
      let invalid = TripFix(point: point, time: epoch, error: 1)
      #expect(!invalid.reliable(at: epoch, precise: true))
    }
    #expect(!fix(0).reliable(at: epoch, precise: false))
    #expect(!fix(0).reliable(at: epoch, precise: true, clearance: 2))
    #expect(fix(0).reliable(at: epoch, precise: true, clearance: 2.001))
  }

  @Test func orderAndDiscontinuity() {
    let last = fix(-1)
    #expect(!last.reliable(at: epoch, precise: true, after: last))
    #expect(!fix(-2).reliable(at: epoch, precise: true, after: last))
    #expect(fix(0).reliable(at: epoch, precise: true, after: last))
    #expect(fix(0, 53.99).reliable(at: epoch, precise: true, after: last))
    #expect(!fix(0, 54.01).reliable(at: epoch, precise: true, after: last))
    #expect(fix(0, 5_000).reliable(at: epoch, precise: true, after: fix(-200)))
  }

  @Test func slowDepartureAfterScatter() throws {
    var track = TripMotion()
    for second in 0...120 {
      track.append(fix(Double(second), Double(second % 5 - 2)))
    }
    #expect(track.meters == 0 && track.moving == 0 && !track.progressing)
    track.append(fix(121, -2))
    for second in 1...20 {
      track.append(fix(121 + Double(second), -2 + Double(second) * 0.2))
    }
    #expect(track.meters == 0 && track.moving == 0)
    let data = try JSONEncoder().encode(track)
    var restored = try JSONDecoder().decode(TripMotion.self, from: data)
    for second in 21...40 {
      restored.append(fix(121 + Double(second), -2 + Double(second) * 0.2))
    }
    #expect(abs(restored.meters - 8) < 0.001)
    #expect(restored.moving == 40 && restored.progressing)
    restored.append(fix(162, 6))
    #expect(!restored.progressing && restored.moving == 40)
  }

  @Test func scatterImmediatelyAfterArrival() {
    var track = TripMotion()
    for i in 0...3 {
      track.append(fix(Double(i), 10 * Double(i)))
    }
    for i in 4...39 {
      track.append(fix(Double(i), i.isMultiple(of: 2) ? 31 : 29))
    }
    #expect(abs(track.meters - 30) < 0.001 && track.moving == 3)
  }

  @Test func twoHoursWithMissingInterval() {
    var first = TripMotion()
    var second = TripMotion()
    for t in stride(from: 0, through: 2700, by: 5) {
      first.append(fix(Double(t), Double(t) * 2))
    }
    for t in stride(from: 2705, through: 3900, by: 5) {
      first.append(fix(Double(t), 5400))
    }
    for t in stride(from: 4500, through: 7200, by: 5) {
      second.append(fix(Double(t), 8000 + Double(t - 4500) * 3))
    }
    #expect(abs(first.meters + second.meters - 13_500) < 0.01)
    #expect(first.moving + second.moving == 5400)
  }
}
