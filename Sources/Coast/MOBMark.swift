import Foundation

public struct MOBMark: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let owner: UUID
  public let number: Int
  public let time: Date
  public let zone: String
  public let fix: TripFix?
  public let reliable: Bool
  public internal(set) var cleared: Date? = nil

  var valid: Bool {
    guard number > 0, TimeZone(identifier: zone) != nil,
      (Date.distantPast...Date.distantFuture).contains(time),
      (Date.distantPast...Date.distantFuture).contains(cleared ?? time)
    else { return false }
    guard let fix else { return !reliable }
    guard (Date.distantPast...Date.distantFuture).contains(fix.time),
      fix.reliable(at: fix.time, precise: true)
    else { return false }
    return !reliable || fix.reliable(at: time, precise: true)
  }

  public var quality: String {
    fix == nil ? "Position unavailable" : reliable ? "Reliable" : "Last known"
  }

  public var symbol: String {
    fix == nil ? "clock" : reliable ? "lifepreserver.fill" : "clock.arrow.circlepath"
  }

  private func format(_ date: Date, dated: Bool = true) -> String {
    let pattern: Date.FormatString =
      dated
      ? "\(day:.twoDigits) \(month:.abbreviated) \(year:.defaultDigits) \(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased)):\(minute:.twoDigits):\(second:.twoDigits) \(timeZone:.iso8601(.long))"
      : "\(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased)):\(minute:.twoDigits):\(second:.twoDigits)"
    return date.formatted(
      Date.VerbatimFormatStyle(
        format: pattern, locale: Locale(identifier: "en_GB"),
        timeZone: TimeZone(identifier: zone) ?? .gmt, calendar: Calendar(identifier: .gregorian)))
  }

  public var stamp: String { format(time, dated: false) }

  public var evidence: String {
    var rows = ["\(format(time)) · \(zone)", quality]
    if let fix {
      let age = time.timeIntervalSince(fix.time)
      rows.append(fix.point.minutes)
      rows.append("Measured \(format(fix.time))")
      rows.append("Age at tap \(display(age)) seconds · ±\(display(fix.error)) metres")
    }
    if let cleared { rows.append("Cleared \(format(cleared))") }
    return rows.joined(separator: "\n")
  }

  private func display(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...3)))
  }

  public func elapsed(at now: Date) -> String {
    let seconds = Int(max(0, now.timeIntervalSince(time)))
    return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
  }

  /// The coordinator supplies only accepted fixes. Check age again because a
  /// quiet receiver can go stale while this mark remains in view.
  public func reading(from boat: TripFix?, at now: Date) -> String {
    guard let fix, reliable, fix.reliable(at: time, precise: true) else {
      return "\(quality) at tap · No range or bearing"
    }
    guard let boat, boat.reliable(at: now, precise: true) else {
      return "Waiting for reliable boat GPS · No range or bearing"
    }
    let start = boat.point
    let end = fix.point
    let same =
      start.lat == end.lat
      && (abs(start.lat) == 90 || (start.lon - end.lon).remainder(dividingBy: 360) == 0)
    let leg = Geodesic(start, end)
    if same || (leg?.meters ?? .infinity) <= boat.error + fix.error {
      return
        "Within GPS uncertainty\nBoat ±\(display(boat.error)) metres · Mark ±\(display(fix.error)) metres"
    }
    guard let leg else { return "Couldn’t calculate range or bearing" }
    let distance = leg.nm < 0.0005 ? "<0.001" : String(format: "%.3f", leg.nm)
    let direction = String(format: "%03d", Int(leg.bearing.rounded()) % 360)
    return "\(distance) NM · \(direction) degrees true"
  }

  public func spokenReading(from boat: TripFix?, at now: Date) -> String {
    reading(from: boat, at: now).replacingOccurrences(of: " NM", with: " nautical miles")
      .replacingOccurrences(of: "<", with: "less than ")
  }
}
