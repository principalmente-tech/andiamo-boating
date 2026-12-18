import Foundation

// Contacts include both ends. A bulletin is active at its start, but not
// at expiry. A nil result also keeps untimed and uncertain bans blocking.
struct CrossingWindow: Hashable, Sendable {
  let start: Date
  let end: Date?

  init(start: Date, end: Date?) {
    self.start = start
    self.end = end
  }

  init?(_ feature: Feature) {
    // Restriction validity needs an explicit time basis. Business opening
    // hours, a date alone or a device time zone cannot clear a prohibition.
    guard feature.prohibited, !feature.solid,
      let from = feature.tags["start_date"], let until = feature.tags["end_date"],
      let first = Self.instant(from), let last = Self.instant(until), first < last
    else { return nil }
    self.init(start: first, end: last)
  }

  private static func instant(_ value: String) -> Date? {
    let fields = String(value.prefix(19)) + "Z"
    guard
      value.wholeMatch(
        of:
          /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-](0[0-9]|1[0-3]):[0-5][0-9]|[+-]14:00)/
      )
        != nil,
      let civil = try? Date(fields, strategy: .iso8601), civil.ISO8601Format() == fields,
      let date = try? Date(value, strategy: .iso8601)
    else { return nil }
    return date
  }

  func separation(entry: Date?, exit: Date?) -> String? {
    guard let entry, let exit, (end ?? .distantFuture) > start else { return nil }
    func gap(_ seconds: Double) -> String {
      let value =
        seconds == 0 ? "0" : seconds < 60 ? "<1" : String(format: "%.0f", floor(seconds / 60))
      return " · " + value + " min "
    }
    if exit < start { return gap(start.timeIntervalSince(exit)) + "before start" }
    if let end, entry >= end { return gap(entry.timeIntervalSince(end)) + "after expiry" }
    return nil
  }
}
