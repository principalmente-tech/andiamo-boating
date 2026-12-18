import Foundation
import Testing

@testable import Coast

struct MOBReadingTests {
  private let time = Date(timeIntervalSince1970: 0)

  private func fix(_ point: Point, age: Double = 0, error: Double = 6) -> TripFix {
    TripFix(point: point, time: time - age, error: error)
  }

  private func mark(_ fix: TripFix?, reliable: Bool = true) -> MOBMark {
    MOBMark(
      id: UUID(), owner: UUID(), number: 3, time: time, zone: "Europe/Rome", fix: fix,
      reliable: reliable)
  }

  @Test func evidenceSurvivesTimeAndRecovery() throws {
    let point = Point(-4.45, 36.7)
    let fresh = mark(fix(point, age: 10))
    var stale = mark(fix(point, age: 30), reliable: false)
    let missing = mark(nil, reliable: false)
    #expect(fresh.stamp == "01:00:00")
    #expect(fresh.quality == "Reliable")
    #expect(stale.quality == "Last known")
    #expect(missing.quality == "Position unavailable")
    #expect(fresh.symbol != stale.symbol)
    #expect(fresh.evidence.contains(point.minutes))
    #expect(fresh.evidence.contains("10 seconds"))
    #expect(stale.evidence.contains("30 seconds"))
    #expect(!missing.evidence.contains("°"))
    #expect(fresh.elapsed(at: time + 90061) == "25:01:01")
    #expect(fresh.elapsed(at: time - 1) == "0:00:00")
    let boat = fix(Point(0, 0), age: -300)
    #expect(fresh.reading(from: boat, at: time + 300).contains("true"))
    for event in [stale, missing] {
      #expect(!event.reading(from: boat, at: time + 300).contains("true"))
      #expect(event.reading(from: boat, at: time + 300).contains(event.quality))
    }
    stale.cleared = time + 65
    let decoded = try JSONDecoder().decode(MOBMark.self, from: JSONEncoder().encode(stale))
    #expect(decoded == stale)
    #expect(decoded.evidence.contains("01:01:05"))
  }

  @Test func replayRejectsInconsistentEvidence() {
    let point = Point(0, 0)
    #expect(!mark(nil).valid)
    #expect(!mark(fix(point, age: 10.001)).valid)
    #expect(!mark(fix(point, error: 30.001), reliable: false).valid)
    #expect(!mark(fix(Point(181, 0)), reliable: false).valid)
    #expect(mark(fix(point, age: 10)).valid)
    #expect(mark(fix(point, age: 11), reliable: false).valid)
    #expect(mark(nil, reliable: false).valid)
    #expect(
      mark(fix(point)).spokenReading(from: fix(Point(1, 0)), at: time).contains("nautical miles"))
  }

  @Test func boatToMarkAndSilentExpiry() {
    // At the equator one degree spans aπ/180 metres on WGS84.
    let west = fix(Point(0, 0))
    let east = fix(Point(1, 0))
    let target = mark(east)
    let forward = target.reading(from: west, at: time + 10)
    #expect(forward.contains("60.108 NM"))
    #expect(forward.contains("090 degrees true"))
    #expect(mark(west).reading(from: east, at: time).contains("270 degrees true"))
    for reading in [
      target.reading(from: nil, at: time),
      target.reading(from: west, at: time + 10.001),
      target.reading(from: fix(Point(0, 0), error: 30.001), at: time),
      target.reading(from: fix(Point(-179, 0)), at: time),
    ] {
      #expect(!reading.contains("NM") && !reading.contains("true") && !reading.isEmpty)
      #expect(!reading.contains("Within GPS uncertainty"))
    }
    #expect(target.reading(from: fix(west.point, age: -20), at: time + 20) == forward)
  }

  @Test func uncertaintyBeforeRounding() {
    let target = mark(fix(Point(0, 0)))
    func reading(_ metres: Double) -> String {
      target.reading(from: fix(Point(metres * 180 / (.pi * 6_378_137), 0)), at: time)
    }
    for metres in [0.0, 8, 12] {
      let text = reading(metres)
      #expect(text.contains("Within GPS uncertainty"))
      #expect(text.components(separatedBy: "6 metres").count == 3)
      #expect(!text.contains("NM") && !text.contains("true"))
    }
    #expect(reading(12.001).contains("270 degrees true"))
    #expect(reading(12.001).contains("0.006 NM"))
  }
}
