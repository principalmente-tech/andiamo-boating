import Foundation
import Testing

@testable import Coast

@Test func testDeviationBoundaries() {
  for confirmed in [false, true] {
    let boundary = confirmed ? 69.08 : 97.60
    let qualifies = boundary + (confirmed ? -0.00001 : 0.00001)
    var timer = DeviationTimer()
    func observe(_ seconds: Double, _ distance: Double) -> Bool {
      timer.observe(
        distance: distance, error: 5, widthNM: 0.05,
        time: Date(timeIntervalSinceReferenceDate: seconds), confirmed: confirmed)
    }
    #expect(!observe(0, boundary))
    #expect(!observe(10, boundary))
    #expect(!observe(20, qualifies))
    #expect(!observe(27, boundary))
    #expect(!observe(29, qualifies))
    #expect(!observe(29, qualifies))
    #expect(!observe(28, qualifies))
    #expect(!observe(38.99, qualifies))
    #expect(observe(39, qualifies))
    #expect(!observe(45, qualifies))
    #expect(!observe(55.125, qualifies))
    #expect(observe(65.125, qualifies))
  }
}

@Test func testDeviationNarrowAndWide() {
  let now = Date()
  let boat = TripFix(point: Point(14.01, 40.0004), time: now, error: 5)
  let path = [Point(14, 40), Point(14.02, 40)]
  for width in [0.02, 0.05, 0.1] {
    let reading = HelmReadings(
      path: path, leg: 0, fix: boat, now: now, knots: 8, homeZone: "UTC", deviationNM: width)
    #expect((reading.remainingNM != nil) == (width >= 0.05))
    #expect(
      TurnTracker.consistent(path: path, leg: 0, fix: boat, deviationNM: width) == (width >= 0.05))
  }
  let distant = TripFix(point: Point(14.01, 40.001), time: now, error: 5)
  #expect(!TurnTracker.consistent(path: path, leg: 0, fix: distant, deviationNM: 0.1))
  let wide = HelmReadings(
    path: path, leg: 0, fix: distant, now: now, knots: 8, homeZone: "UTC", deviationNM: 0.1)
  #expect(wide.remainingNM == nil && wide.eta.contains("0.05"))
}

@Test func testDeviationCompetingTrack() {
  let now = Date()
  let path = [
    Point(14, 40), Point(14.02, 40), Point(14.02, 40.0004), Point(14, 40.0004),
  ]
  let boat = TripFix(point: Point(14.01, 40.00038), time: now, error: 5)
  let helm = HelmReadings(
    path: path, leg: 0, fix: boat, now: now, knots: 8, homeZone: "UTC")
  #expect(helm.remainingNM == nil && helm.target == "Turn 1")
  #expect(helm.range != "—" && helm.turnTime == "—")
}
