import Foundation

/// Evidence belongs to one continuous monitored interval. The confirmed state
/// belongs to the trip and survives breaks in this interval.
struct DeviationTimer {
  private var first, last: Date?

  static func innerMeters(_ widthNM: Double) -> Double {
    // Apply the 4/5 fraction before conversion to avoid widening the 74.08 m
    // default boundary by one floating point step.
    widthNM / 5 * 4 * 1852
  }

  mutating func observe(
    distance: Double, error: Double, widthNM: Double, time: Date, confirmed: Bool
  ) -> Bool {
    if let last {
      guard time > last else { return false }
      if time > last + 10 { first = nil }
    }
    last = time
    let qualifies =
      confirmed
      ? distance + error < Self.innerMeters(widthNM)
      : distance - error > widthNM * 1852
    guard qualifies, distance.isFinite, error.isFinite else {
      first = nil
      return false
    }
    guard let first else {
      self.first = time
      return false
    }
    guard time >= first + 10 else { return false }
    self.first = nil
    return true
  }
}
