import Foundation
import Testing

@testable import Coast

private let noon = Date(timeIntervalSince1970: 43_200)
private let corner = Point(14, 40)
private let east = Geodesic(Point(13, 40), corner)!
private let north = Geodesic(corner, Point(14, 41))!

private func incoming(_ distance: Double) -> Point { east.point(at: east.meters - distance) }
private func outgoing(_ distance: Double) -> Point { north.point(at: distance) }
private func sample(_ point: Point, _ seconds: Double = 0, error: Double = 1) -> TripFix {
  TripFix(point: point, time: noon + seconds, error: error)
}

@Test func testHelmReadings() throws {
  let start = incoming(1852)
  let path = [start, corner, outgoing(8 * 1852)]
  func read(_ point: Point, speed: Double? = 9, hold: String? = nil) -> HelmReadings {
    HelmReadings(
      path: path, leg: 0, fix: sample(point), now: noon, knots: speed,
      homeZone: "UTC", names: [2: "Σύμη"], hold: hold, destinationZone: "Europe/Athens")
  }
  let helm = read(start)
  #expect(helm.target == "Turn 1")
  #expect(helm.destination == "Σύμη")
  #expect(helm.range == "1.00 NM")
  #expect(helm.turnTime == "12:06")
  #expect(helm.eta.contains("13:00"))
  #expect(helm.eta.contains("15:00"))
  #expect(helm.nextStop.contains("Σύμη"))
  let middle = incoming(926)
  let port = read(Point(middle.lon, middle.lat + 0.0003))
  #expect(port.deviation.contains("−") && port.deviation.contains("port"))
  let starboard = read(Point(middle.lon, middle.lat - 0.0003))
  #expect(starboard.deviation.contains("+") && starboard.deviation.contains("starboard"))
  #expect(read(middle).deviation.contains("uncertain"))
  #expect(read(incoming(1882)).deviation.contains("Before start"))
  #expect(read(incoming(-30)).deviation.contains("Beyond end"))
  #expect(read(incoming(1000), speed: nil).eta.contains("speed"))
  #expect(read(incoming(1000), hold: "Reference only").eta == "Reference only")
  #expect(read(outgoing(500)).remainingNM == nil)
  let moved = read(middle)
  let remaining = try #require(moved.remainingNM)
  #expect(abs(remaining - 8.5) < 0.000001)
}

@Test func testHelmStartAndRecovery() {
  let path = [incoming(1852), corner, outgoing(1852)]
  #expect(TurnTracker.matches(path: path, fix: sample(path[0])))
  #expect(!TurnTracker.matches(path: path, fix: sample(incoming(1800))))
  #expect(TurnTracker.matches(path: path, fix: sample(incoming(1800)), moving: true))
  #expect(!TurnTracker.matches(path: path, fix: sample(incoming(3), error: 6), moving: true))
  #expect(!TurnTracker.matches(path: path, fix: sample(outgoing(500)), moving: true))
  #expect(TurnTracker.consistent(path: path, leg: 0, fix: sample(incoming(100))))
  #expect(!TurnTracker.consistent(path: path, leg: 0, fix: sample(outgoing(100))))
  #expect(!TurnTracker.consistent(path: path, leg: 0, fix: sample(corner)))
  #expect(!TurnTracker.matches(path: [path[0], corner, path[0]], fix: sample(path[0])))
}

@Test func testHelmTurns() {
  for nm in [1.0, 0.04] {
    let radius = (nm == 1 ? 0.03 : 0.01) * 1852
    let path = [incoming(1852), corner, outgoing(nm * 1852)]
    for delta in [-0.1, 0.1] {
      var tracker = TurnTracker()
      func observe(_ point: Point, _ time: Double) -> TurnDecision {
        tracker.observe(path: path, leg: 0, fix: sample(point, time, error: 0.01))
      }
      #expect(observe(incoming(radius + 25), 0) == .hold)
      #expect(observe(incoming(radius + delta), 2) == .hold)
      #expect(observe(outgoing(radius + 2), 5) != .advance)
      let transition = observe(outgoing(radius + 12), 6)
      #expect(transition == (delta < 0 ? .advance : .ambiguous))
    }
  }
}

@Test func testHelmUncertaintyAndGaps() {
  let path = [incoming(1852), corner, outgoing(1852)]
  for fixes in [
    [sample(incoming(90)), sample(incoming(54), 2, error: 5)],
    [sample(incoming(90)), sample(incoming(20), 2), sample(incoming(80), 4)],
    [sample(incoming(90)), sample(incoming(20), 2), sample(outgoing(30), 14)],
    [sample(incoming(90)), sample(incoming(20), 0)],
    [sample(incoming(10), error: 15), sample(incoming(8), 1, error: 15)],
  ] {
    var tracker = TurnTracker()
    let t = fixes.last!.time.timeIntervalSince(noon)
    let run = fixes + [sample(outgoing(60), t + 3), sample(outgoing(80), t + 5)]
    for fix in run {
      let result = tracker.observe(path: path, leg: 0, fix: fix)
      #expect(result != .advance)
    }
    #expect(TurnTracker.canConfirm(path: path, leg: 0, fix: run.last!))
    #expect(!TurnTracker.canConfirm(path: path, leg: 0, fix: sample(incoming(50))))
  }
}

@Test func testHelmReciprocalAndPassed() {
  let path = [incoming(1852), corner, incoming(1852)]
  var tracker = TurnTracker()
  for fix in [
    sample(incoming(90)), sample(incoming(20), 2), sample(incoming(30), 3), sample(incoming(70), 6),
  ] {
    let decision = tracker.observe(path: path, leg: 0, fix: fix)
    #expect(decision != .advance)
  }
  var last = TurnTracker()
  let leg = Array(path.prefix(2))
  let close = last.observe(path: leg, leg: 0, fix: sample(incoming(-5), error: 10))
  #expect(close == .hold)
  let passed = last.observe(path: leg, leg: 0, fix: sample(incoming(-20), 1, error: 2))
  #expect(passed == .passed)
  let readings = HelmReadings(
    path: leg, leg: 0, fix: sample(incoming(-20)), now: noon, knots: 9, homeZone: "UTC",
    passed: true)
  #expect(readings.eta == "Passed" && readings.range != "—")
}

@Test func testHelmClockAndFixExpiry() {
  let path = [incoming(1852), corner]
  func read(_ time: Date, age: Double = 0, zone: String = "UTC") -> HelmReadings {
    let fix = TripFix(point: path[0], time: time - age, error: 30)
    return HelmReadings(
      path: path, leg: 0, fix: fix, now: time, knots: 1, homeZone: zone,
      names: [1: "La Spezia"], destinationZone: zone)
  }
  #expect(read(noon, age: 10).eta == "13:00")
  #expect(read(noon, age: 10.01).range == "—")
  #expect(read(noon, zone: "unset").eta == "Choose home clock")
  #expect(read(noon + 11 * 3600).eta.contains("02 Jan"))
  let fold = ISO8601DateFormatter().date(from: "2025-10-26T00:30:00Z")!
  let reading = read(fold, zone: "Europe/Rome")
  #expect(reading.eta.contains("02:30") && reading.eta.contains("+01:00"))
  #expect(reading.target == "La Spezia")
}

@Test func testHelmParallelSuccessor() {
  let near = Point(corner.lon + 0.00004, corner.lat)
  let far = Point(near.lon, outgoing(1852).lat)
  let path = [incoming(1852), corner, outgoing(1852), far, near]
  var tracker = TurnTracker()
  for fix in [
    sample(incoming(90)), sample(incoming(20), 2), sample(outgoing(30), 3, error: 5),
    sample(outgoing(70), 6, error: 5),
  ] {
    let decision = tracker.observe(path: path, leg: 0, fix: fix)
    #expect(decision != .advance)
  }
}

@Test func testHelmCloserLaterLeg() {
  let near = Point(corner.lon + 0.00012, corner.lat)
  let far = Point(near.lon, outgoing(1852).lat)
  let path = [incoming(1852), corner, outgoing(1852), far, near]
  let p = Point(corner.lon + 0.00009, outgoing(30).lat)
  let q = Point(p.lon, outgoing(70).lat)
  var tracker = TurnTracker()
  for fix in [sample(incoming(90)), sample(incoming(20), 2), sample(p, 3), sample(q, 6)] {
    let decision = tracker.observe(path: path, leg: 0, fix: fix)
    #expect(decision != .advance)
  }
  #expect(!TurnTracker.consistent(path: path, leg: 1, fix: sample(q)))
}
