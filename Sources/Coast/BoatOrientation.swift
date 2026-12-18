import Foundation

public struct PhoneHeading: Sendable {
  public let time: Date
  public let label: String

  public init?(trueDegrees: Double, magnetic: Double, accuracy: Double, time: Date) {
    guard (0...25).contains(accuracy) else { return nil }
    let useTrue = (0..<360).contains(trueDegrees)
    let degrees = useTrue ? trueDegrees : magnetic
    guard (0..<360).contains(degrees) else { return nil }
    label = "Phone \(Int(degrees.rounded()) % 360)° " + (useTrue ? "true" : "magnetic")
    self.time = time
  }

  public func fresh(at now: Date) -> Bool { (0...10).contains(now.timeIntervalSince(time)) }
}

public struct BoatOrientation: Sendable {
  public var manualNorth = false
  public private(set) var panned: Point?
  public private(set) var tracking = false
  private var frozen = 0.0
  private var filtered: Double?
  private var candidate: Double?
  private var last: Date?
  public init() {}

  public var rotation: Double {
    if manualNorth { return 0 }
    return panned == nil ? filtered ?? 0 : frozen
  }

  public var label: String {
    if panned != nil { return "Panned" }
    if manualNorth { return "North up" }
    if tracking { return "Course up" }
    return filtered == nil ? "North held" : "Course held"
  }

  public mutating func pan(to center: Point) {
    frozen = rotation
    panned = center
  }
  public mutating func recenter() { panned = nil }

  /// Receives accepted, fresh fixes only. Repeated publications never count as motion.
  public mutating func observe(_ fix: TripFix?) {
    if let fix, let last {
      guard fix.time > last else { return }
      if fix.time.timeIntervalSince(last) > 10 { hold() }
    }
    last = fix?.time
    guard let speed = fix?.speedKnots, let course = fix?.courseTrue, speed >= 2 else {
      hold()
      return
    }
    if !tracking {
      guard speed > 3 else {
        hold()
        return
      }
      guard let previous = candidate, abs((course - previous).remainder(dividingBy: 360)) <= 50
      else {
        candidate = course
        return
      }
      tracking = true
      candidate = nil
      filtered = previous
    }
    if let filtered {
      let delta = (course - filtered).remainder(dividingBy: 360)
      self.filtered = (filtered + delta * 0.5 + 360).truncatingRemainder(dividingBy: 360)
    }
  }

  private mutating func hold() {
    tracking = false
    candidate = nil
  }
}
