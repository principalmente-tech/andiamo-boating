import Foundation

public struct TripTiming: Codable, Hashable, Sendable {
  public let homeZone, stopZone: String?
  public let departure, deadline: Date?
  public let knots, stay: Double?
  public let origin, stop: Point?

  public init(
    homeZone: String?, departure: Date?, knots: Double?, stay: Double? = nil, deadline: Date? = nil,
    stopZone: String? = nil, origin: Point? = nil, stop: Point? = nil
  ) {
    self.homeZone = homeZone.flatMap { TimeZone(identifier: $0) == nil ? nil : $0 }
    self.stopZone = stopZone
    self.departure = self.homeZone == nil ? nil : departure
    self.deadline = self.homeZone == nil ? nil : deadline
    self.knots = knots.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    self.stay = stay.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    self.origin = origin
    self.stop = stop
  }

  public func label(_ time: Date?, atStop: Bool = false) -> String {
    guard let time, let homeZone else { return "—" }
    let home = TideClock(homeZone).reading(time)
    guard atStop else { return home }
    guard let stopZone else { return home + " · Stop time unknown" }
    return homeZone == stopZone
      ? home : home + " · " + stopZone + " " + TideClock(stopZone).reading(time)
  }

  public var summary: String {
    let speed = knots.map { "\($0) kn" } ?? "Speed unknown"
    let pause = stay.map { String(format: "%.2f min stay", $0 / 60) } ?? "Stay unknown"
    return (homeZone ?? "Choose home clock") + " · " + label(departure) + " · " + speed + " · "
      + pause + " · Deadline " + label(deadline)
  }
}

extension TideClock {
  public func reading(_ instant: Date) -> String {
    instant.formatted(
      Date.VerbatimFormatStyle(
        format:
          "\(day:.twoDigits) \(month:.abbreviated) \(year:.defaultDigits) \(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased)):\(minute:.twoDigits) \(timeZone:.iso8601(.long))",
        locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: name) ?? .gmt,
        calendar: Calendar(identifier: .gregorian)))
  }
}

// Wall fields use a UTC picker. Only an explicit offset choice turns a fold into an instant.
public struct DepartureEntry: Equatable, Sendable {
  public var zone: String? {
    didSet {
      if oldValue != zone {
        chosen = nil
        due = nil
      }
    }
  }
  public var departure: Date {
    didSet { if oldValue != departure { chosen = nil } }
  }
  public var deadline: Date? {
    didSet { if oldValue != deadline { due = nil } }
  }
  private var chosen, due: Date?

  public init(_ timing: TripTiming?, now: Date) {
    zone = timing?.homeZone
    let clock = TideClock(zone)
    departure = clock.wall(
      timing?.departure ?? Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 60) * 60))
    deadline = timing?.deadline.map(clock.wall)
    chosen = timing?.departure
    due = timing?.deadline
  }

  public func resolve(_ wall: Date) -> [Date] {
    guard zone != nil else { return [] }
    return TideClock(zone).instants(for: wall)
  }

  private func resolved(_ wall: Date, _ choice: Date?) -> Date? {
    let options = resolve(wall)
    // An explicitly captured instant can include seconds. Only the wall picker
    // works in whole minutes. Preserve the instant and its side of a fold.
    if let choice, options.contains(where: { choice >= $0 && choice < $0 + 60 }) { return choice }
    return options.count == 1 ? options.first : nil
  }
  public var instant: Date? { resolved(departure, chosen) }
  public var limit: Date? { deadline.flatMap { resolved($0, due) } }

  public mutating func pick(_ time: Date, deadline isDue: Bool = false) {
    let fields = TideClock(zone).wall(time)
    if isDue {
      deadline = fields
      due = time
    } else {
      departure = fields
      chosen = time
    }
  }

  public var day: Date { TideClock(nil).day(departure).start }
  public mutating func changeDay(_ fields: Date) {
    let shift = TideClock(nil).day(fields).start.timeIntervalSince(day)
    departure += shift
    deadline = deadline.map { $0 + shift }
  }

  public var rows: [Date] {
    guard zone != nil else { return [] }
    let midnight = day
    var values = (0..<48).flatMap { resolve(midnight + Double($0) * 1800) }
    if let instant, !values.contains(instant) { values.append(instant) }
    return values.sorted()
  }
}

public struct Schedule: Codable, Hashable, Sendable {
  public let outNM, homeNM, outSeconds, homeSeconds: Double?
  public let arrival, leave, home, limit: Date?
  public let repair: String?
  public var margin: Double? {
    guard let home else { return nil }
    return deadline?.timeIntervalSince(home)
  }
  private let deadline: Date?
  public var marginLabel: String { margin.map(Self.marginText) ?? "Margin unknown" }
  public static func marginText(_ seconds: Double) -> String {
    if seconds == 0 { return "0 min" }
    let sign = seconds < 0 ? "−" : "+"
    let magnitude = abs(seconds) < 60 ? "<1" : sign + String(format: "%.0f", abs(seconds) / 60)
    return magnitude + (seconds < 0 ? " min late" : " min spare")
  }
  public init(out: [Point], home back: [Point], timing: TripTiming?) {
    self.init(out: out, home: back, timing: timing, designatedHome: out.first)
  }

  // A diversion compares only the remaining travel. Ordinary passages
  // still require a return to their original outward start.
  init(out: [Point], home back: [Point], timing: TripTiming?, designatedHome: Point?) {
    func distance(_ path: [Point]) -> Double? {
      guard path.count >= 2 else { return nil }
      var metres = 0.0
      for (a, b) in zip(path, path.dropFirst()) {
        guard let leg = Geodesic(a, b) else { return nil }
        metres += leg.meters
      }
      return metres / 1852
    }
    func duration(_ nm: Double?) -> Double? {
      guard let nm, let speed = timing?.knots else { return nil }
      let value = nm / speed * 3600
      return value.isFinite ? value : nil
    }
    func add(_ time: Date?, _ seconds: Double?) -> Date? {
      guard let time, let seconds else { return nil }
      let result = time + seconds
      return result >= .distantPast && result <= .distantFuture ? result : nil
    }
    outNM = distance(out)
    homeNM = distance(back)
    outSeconds = duration(outNM)
    homeSeconds = duration(homeNM)
    deadline = timing?.deadline
    arrival = add(timing?.departure, outSeconds)
    leave = add(arrival, timing?.stay)
    if outNM == nil {
      repair = "Finish outward path"
    } else if back.isEmpty {
      repair = "Add a return path"
    } else if homeNM == nil {
      repair = "Finish return path"
    } else if out.last != back.first {
      repair = "Connect return to stop"
    } else if designatedHome != back.last {
      repair = "Connect return to home"
    } else {
      repair = nil
    }
    home = repair == nil ? add(leave, homeSeconds) : nil
    limit = repair == nil ? add(deadline, homeSeconds.map { -$0 }) : nil
  }
}

extension Voyage {
  public var timing: TripTiming? { work?.draftTime ?? work?.selectedTime }
  public var schedule: Schedule { Schedule(out: path(.out), home: path(.home), timing: timing) }
}
