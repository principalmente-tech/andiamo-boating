import Foundation

public struct TideClock: Sendable {
  private let zone: TimeZone?
  public init(_ identifier: String?) { zone = identifier.flatMap(TimeZone.init(identifier:)) }
  public var name: String { zone?.identifier ?? "UTC" }

  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone ?? .gmt
    return calendar
  }

  public func day(_ date: Date) -> DateInterval {
    let start = calendar.startOfDay(for: date)
    return DateInterval(
      start: start, end: calendar.date(byAdding: .day, value: 1, to: start) ?? start + 86400)
  }

  public func label(_ date: Date) -> String {
    guard let zone else { return date.chartTime }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = zone
    format.dateFormat = "dd MMM yyyy HH:mm xxx"
    return format.string(from: date) + " · " + date.chartTime
  }

  // A UTC editor for the civil fields avoids DatePicker silently normalising
  // a skipped minute or discarding one occurrence of a repeated minute.
  public func wall(_ date: Date) -> Date {
    date + Double(zone?.secondsFromGMT(for: date) ?? 0)
  }

  public func instants(for fields: Date) -> [Date] {
    let minute = Date(timeIntervalSince1970: floor(fields.timeIntervalSince1970 / 60) * 60)
    guard let zone else { return [minute] }
    let offsets = Set(
      [minute - 86400, minute, minute + 86400].map { zone.secondsFromGMT(for: $0) })
    return offsets.map { minute - Double($0) }.filter { wall($0) == minute }.sorted()
  }
}
