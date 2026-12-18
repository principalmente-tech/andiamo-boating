import Foundation
import Testing

@testable import Coast

struct OrientationTests {
  let boat = Point(8.92, 44.41)
  let time = Date(timeIntervalSince1970: 100)
  func fix(
    _ seconds: Double, _ speed: Double = 4, _ course: Double = 90, quality: Double = 25,
    speedQuality: Double = 0
  ) -> TripFix {
    TripFix(
      point: boat, time: time + seconds, error: 10, speedKnots: speed, speedAccuracy: speedQuality,
      courseTrue: course, courseAccuracy: quality)
  }
  @Test func independentSensorsAndLegacy() throws {
    for value in [Double.nan, .infinity, -1] {
      let invalidSpeed = fix(0, value)
      #expect(invalidSpeed.speedKnots == nil && invalidSpeed.courseTrue == 90)
      #expect(invalidSpeed.reliable(at: time, precise: true))
      #expect(fix(0, speedQuality: value).speedKnots == nil)
      #expect(fix(0, 0, value).courseTrue == nil)
      #expect(fix(0, quality: value).courseTrue == nil)
    }
    #expect(fix(0, 0, 360).speedKnots == 0)
    #expect(fix(0, 0, 360).courseTrue == nil)
    #expect(fix(0, quality: 25.01).courseTrue == nil)
    let legacy = TripFix(point: boat, time: time, error: 0)
    let bytes = try JSONEncoder().encode(legacy)
    #expect(try JSONDecoder().decode(TripFix.self, from: bytes) == legacy)
  }

  @Test func hysteresisAndHandset() {
    var view = BoatOrientation()
    view.observe(fix(0, 3))
    view.observe(fix(1, 3))
    #expect(view.rotation == 0 && !view.tracking)
    view.observe(fix(2, 3.01, 359))
    view.observe(fix(2, 3.01, 359))
    #expect(!view.tracking)
    view.observe(fix(3, 3.01, 1))
    #expect(view.tracking && abs(view.rotation.remainder(dividingBy: 360)) < 1)
    view.observe(fix(4, 3, 2))
    view.observe(fix(5, 2, 3))
    #expect(view.tracking)
    let angle = view.rotation
    view.observe(fix(6, 1.99))
    view.observe(fix(7, 2))
    view.observe(fix(8, 3))
    #expect(view.rotation == angle && !view.tracking)
    view.observe(fix(9))
    view.observe(fix(10))
    #expect(view.tracking)
    view.pan(to: boat)
    let panned = view.rotation
    view.observe(fix(11, 4, 120))
    #expect(view.rotation == panned && view.panned == boat)
    view.recenter()
    #expect(view.rotation != panned && view.panned == nil)
    view.manualNorth = true
    view.pan(to: boat)
    view.recenter()
    #expect(view.rotation == 0 && view.manualNorth)
    view.manualNorth = false
    let filtered = view.rotation
    view.observe(fix(12, quality: 25.01))
    #expect(!view.tracking && view.rotation == filtered)
    for angle in [0.0, 90, 180, 359] {
      let phone = PhoneHeading(trueDegrees: -1, magnetic: angle, accuracy: 7, time: time)
      #expect(phone?.label.contains("magnetic") == true)
      #expect(phone?.fresh(at: time + 10.1) == false)
      #expect(view.rotation == filtered)
    }
    #expect(PhoneHeading(trueDegrees: 2, magnetic: 4, accuracy: -1, time: time) == nil)
    #expect(
      PhoneHeading(trueDegrees: 2, magnetic: 4, accuracy: 0, time: time)?.label.contains("true")
        == true)
  }

  @Test func projection() {
    for angle in [0.0, 45, 90, 127, 270, 359] {
      let p = ChartProjection.following(boat, span: 0.04, width: 400, height: 320, rotation: angle)
      #expect(abs(p.x(boat) - 200) < 0.01 && abs(p.y(boat) - 230.4) < 0.01)
      for (x, y) in [(0.0, 0.0), (400.0, 0.0), (400.0, 320.0), (0.0, 320.0), (62.0, 117.0)] {
        let mark = p.point(x: x, y: y)
        #expect(abs(p.x(mark) - x) < 0.00001 && abs(p.y(mark) - y) < 0.00001)
        #expect(p.viewport.contains(mark) && p.footprint.contains(mark))
      }
      #expect(p.hitBox(at: boat).contains(boat))
      #expect(p.move(.east).lon > p.center.lon)
      if angle == 90 {
        #expect(p.x(Point(boat.lon, boat.lat + 0.001)) < p.x(boat))
        #expect(p.y(Point(boat.lon + 0.001, boat.lat)) < p.y(boat))
      }
    }
  }
}
