import Foundation

public struct TripFix: Codable, Equatable, Sendable {
  public let point: Point
  public let time: Date
  public let error: Double

  public let speedKnots, courseTrue: Double?

  public init(
    point: Point, time: Date, error: Double, speedKnots: Double? = nil,
    speedAccuracy: Double? = nil, courseTrue: Double? = nil, courseAccuracy: Double? = nil
  ) {
    if let speedKnots, speedKnots.isFinite, speedKnots >= 0, let speedAccuracy,
      speedAccuracy.isFinite, speedAccuracy >= 0
    {
      self.speedKnots = speedKnots
    } else {
      self.speedKnots = nil
    }
    if let courseTrue, (0..<360).contains(courseTrue), let courseAccuracy,
      (0...25).contains(courseAccuracy)
    {
      self.courseTrue = courseTrue
    } else {
      self.courseTrue = nil
    }
    self.point = point
    self.time = time
    self.error = error
  }

  /// Clearance is the nearest known relevant boundary or obstacle in metres.
  public func reliable(
    at now: Date, precise: Bool, after previous: TripFix? = nil, clearance: Double? = nil
  ) -> Bool {
    guard precise, point.valid, (0...30).contains(error),
      (0...10).contains(now.timeIntervalSince(time))
    else { return false }
    if let clearance, !(error < clearance) { return false }
    guard let previous else { return true }
    let seconds = time.timeIntervalSince(previous.time)
    guard seconds > 0 else { return false }
    if previous.point == point { return true }
    guard let leg = Geodesic(previous.point, point) else { return false }
    return leg.meters <= 50 * seconds + previous.error + error
  }
}

/// One accumulator per continuous segment. Pending travel is credited only after
/// an aligned run has escaped both endpoint uncertainty circles.
public struct TripMotion: Codable, Sendable {
  public private(set) var meters = 0.0
  public private(set) var moving = 0.0
  public private(set) var progressing = false

  private var last: TripFix?
  private var origin: TripFix?
  private var bearing: Double?
  private var lastRate = 0.0
  private var pending = 0.0

  public init() {}

  public mutating func append(_ fix: TripFix) {
    guard let previous = last else {
      last = fix
      return
    }
    guard fix.time > previous.time else { return }
    last = fix
    guard let step = Geodesic(previous.point, fix.point) else {
      progressing = false
      bearing = nil
      origin = nil
      pending = 0
      return
    }
    let duration = fix.time.timeIntervalSince(previous.time)
    let rate = step.meters / duration
    defer {
      bearing = step.bearing
      lastRate = rate
    }
    // At arrival, the first noise step may still point along the course.
    let possibleStop = rate * 3 < lastRate && step.meters <= max(1, previous.error + fix.error)
    guard !possibleStop, let bearing, abs((step.bearing - bearing).remainder(dividingBy: 360)) < 90,
      let origin
    else {
      progressing = false
      origin = previous
      pending = step.meters
      return
    }
    if progressing {
      meters += step.meters
      moving += duration
      return
    }
    pending += step.meters
    guard let displacement = Geodesic(origin.point, fix.point),
      displacement.meters > max(1, origin.error + fix.error)
    else { return }
    progressing = true
    meters += pending
    moving += fix.time.timeIntervalSince(origin.time)
    pending = 0
  }
}
