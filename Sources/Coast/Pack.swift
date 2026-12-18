import Foundation

public struct RequestWindow: Codable, Hashable, Sendable {
  public var start: Date { didSet { explicit = true } }
  public var end: Date { didSet { explicit = true } }
  public private(set) var explicit = false
  var attempt: UUID?
  public init(_ now: Date) {
    start = now
    end = now.addingTimeInterval(48 * 3600)
  }
  public func fresh(_ now: Date) -> Self { explicit ? self : Self(now) }
  public var valid: Bool { start < end }
  public func isPast(_ now: Date) -> Bool { explicit && start < now }
}

extension Date {
  public var chartTime: String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "dd MMM yyyy HH:mm 'UTC'"
    return format.string(from: self)
  }
}

public enum LayerFailure: String, Codable, Sendable {
  case offline = "Update offline"
  case expired = "Expired"
  case unsupported = "Unavailable here"
  case invalid = "Invalid data"
  case incomplete = "Incomplete"
  case rateLimited = "Request limit reached"
}

public struct Supplement: Hashable, Codable, Sendable {
  public var subject: String
  public var bounds: Bounds
  public var downloaded: Date
  public var valid: DateInterval?
  public var failure: LayerFailure?
  public var issue: Date?
  public var revision = ""
  public var compatible = true
  public var permitted = true
  public var gaps = [Bounds]()
  public var missingFields = [String]()
  public var missingHours = [DateInterval]()
  public var urgent: String?
  public var bytesPerHour = 0
  public var requestsPerHour = 0
  public var items = [Feature]()
  public private(set) var retained = false

  public init(
    subject: String, bounds: Bounds, downloaded: Date, valid: DateInterval? = nil,
    failure: LayerFailure? = nil
  ) {
    self.subject = subject
    self.bounds = bounds
    self.downloaded = downloaded
    self.valid = valid
    self.failure = failure
  }

  public func missing(_ window: RequestWindow) -> [DateInterval] {
    guard window.valid else { return [] }
    let period = DateInterval(start: window.start, end: window.end)
    guard let valid, let overlap = valid.intersection(with: period) else { return [period] }
    var result = missingHours.compactMap { $0.intersection(with: overlap) }
    if period.start < overlap.start {
      result.append(DateInterval(start: period.start, end: overlap.start))
    }
    if period.end > overlap.end { result.append(DateInterval(start: overlap.end, end: period.end)) }
    return result.sorted { $0.start < $1.start }
  }

  public static func resolve(previous: [Self], updates: [Self], now: Date) -> [Self] {
    var result = [Self]()
    for var item in previous + updates {
      let old = result.first { $0.subject == item.subject }
      result.removeAll { $0.subject == item.subject }
      if !item.permitted || !item.compatible || !item.bounds.supported {
        item.retained = false
        item.failure = .unsupported
      } else if let horizon = item.valid, horizon.end <= now {
        item.retained = false
        item.failure = .expired
      }
      if let failure = item.failure, failure != .incomplete, !item.retained {
        if var old, old.permitted && old.compatible && item.permitted && item.compatible,
          old.valid.map({ $0.end > now }) ?? (old.failure == nil || old.retained),
          failure != .unsupported
        {
          old.retained = true
          old.failure = failure
          item = old
        } else {
          item.valid = nil
          item.items = []
          item.urgent = nil
          item.gaps = [item.bounds]
        }
      }
      result.append(item)
    }
    return result
  }
}

public struct Voyage: Codable, Sendable, Identifiable {
  public let id: UUID
  public var name: String
  public var outbound, home: [Point]
  public var activeAreas: Set<UUID>
  var work: PassageWork?
  public init(
    id: UUID = UUID(), name: String, outbound: [Point], home: [Point], activeAreas: Set<UUID> = []
  ) {
    self.id = id
    self.name = name
    self.outbound = outbound
    self.home = home
    self.activeAreas = activeAreas
  }
}

public struct Personal: Codable, Sendable {
  var gemRecords: [Gem]?
  var boatProfiles: [BoatProfile]?
  public var plans = [Voyage]()
  public internal(set) var passageID: UUID?
  var course: Course?
  public var waypoints = [Feature]()
  public var notes = [UUID: String]()
  public var recordings = [UUID: [Point]]()
  public var incidents = [UUID: Data]()
  public init() {}
  public func pins(_ id: UUID) -> Bool { plans.contains { $0.activeAreas.contains(id) } }
}

// Each replacement is a single rename. A damaged record must never look like a new library.
struct RecordFile<Value: Codable & Sendable>: Sendable {
  let url: URL
  func write(_ value: Value) throws {
    let data = try JSONEncoder().encode(value)
    let payload = Data(digest(data).utf8) + data
    #if os(iOS)
      try payload.write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    #else
      try payload.write(to: url, options: .atomic)
    #endif
  }
  func read() throws -> Value? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let payload = try Data(contentsOf: url)
    let data = payload.dropFirst(44)
    guard Data(digest(data).utf8) == payload.prefix(44) else { throw CoastError.invalid }
    return try JSONDecoder().decode(Value.self, from: data)
  }
}

public struct Impact: Sendable {
  public private(set) var stretches = [Stretch]()
  public private(set) var lines = [String]()
  public init(areas: [SavedArea], personal: Personal, proposal: Bounds?, replacing: UUID?) {
    for trip in personal.plans {
      for side in Course.allCases {
        let selected = trip.selection(side)
        var versions = [(side == .out ? "Out" : "Home", selected)]
        if trip.hasDraft(side) { versions.append((side.rawValue + " draft", trip.path(side))) }
        for (label, path) in versions where path.count > 1 {
          if Task.isCancelled { return }
          let pieces = coverage(
            path: path, areas: areas, proposal: proposal, replacing: replacing, essential: true)
          stretches += pieces
          lines += pieces.map { "\(trip.name) · \(label) · \($0.summary)" }
        }
      }
    }
    for mark in personal.waypoints {
      let saved = areas.contains { $0.id != replacing && $0.chart.hasDetail(at: mark.position) }
      let proposed = proposal?.supported == true && proposal?.contains(mark.position) == true
      lines.append(
        "\(mark.name ?? mark.kind) · \(saved ? "Saved" : proposed ? "Proposed" : "Uncovered")")
    }
  }
}
