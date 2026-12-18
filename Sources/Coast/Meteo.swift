import Foundation

/// Open-Meteo best-match hourly fields. All angles are true, clockwise from north.
/// Gust and precipitation belong to the hour ending at the timestamp.
public enum ForecastField: String, Codable, CaseIterable, Sendable {
  case wind = "wind_speed_10m"
  case windDirection = "wind_direction_10m"
  case gust = "wind_gusts_10m"
  case rain = "precipitation"
  case visibility
  case pressure = "pressure_msl"
  case wave = "wave_height"
  case waveDirection = "wave_direction"
  case wavePeriod = "wave_period"
  case swell = "swell_wave_height"
  case swellDirection = "swell_wave_direction"
  case swellPeriod = "swell_wave_period"
  case temperature = "sea_surface_temperature"
  case current = "ocean_current_velocity"
  case currentDirection = "ocean_current_direction"

  public var product: MeteoProduct {
    switch self {
    case .wind, .windDirection, .gust, .rain, .visibility, .pressure: .weather
    default: .marine
    }
  }
  public var label: String {
    switch self {
    case .wind: "Wind"
    case .windDirection: "Wind from"
    case .gust: "Gusts"
    case .rain: "Precipitation"
    case .visibility: "Visibility"
    case .pressure: "Pressure at mean sea level"
    case .wave: "Waves"
    case .waveDirection: "Waves from"
    case .wavePeriod: "Wave period"
    case .swell: "Swell"
    case .swellDirection: "Swell from"
    case .swellPeriod: "Swell period"
    case .temperature: "Sea surface"
    case .current: "Regional current"
    case .currentDirection: "Regional current toward"
    }
  }
  public var unit: String {
    switch self {
    case .wind, .gust, .current: "kn"
    case .visibility, .wave, .swell: "m"
    case .wavePeriod, .swellPeriod: "s"
    case .rain: "mm"
    case .temperature: "°C"
    case .pressure: "hPa"
    default: "°"
    }
  }
  public var interval: Bool { self == .gust || self == .rain }
  public var directional: Bool { unit == "°" }
  public var permitted: Bool { product.permitted }

  func accepts(_ value: Double) -> Bool {
    switch self {
    case .wind, .gust: (0...300).contains(value)
    case .current: (0...30).contains(value)
    case .rain: (0...500).contains(value)
    case .pressure: (800...1100).contains(value)
    case .temperature: (-3...50).contains(value)
    case .wave, .swell: (0...50).contains(value)
    case .wavePeriod, .swellPeriod: value > 0 && value <= 60
    case .visibility: (0...500_000).contains(value)
    default: (0...360).contains(value)
    }
  }
}

public enum MeteoProduct: String, Codable, CaseIterable, Sendable {
  case weather
  case marine

  public var fields: [ForecastField] { ForecastField.allCases.filter { $0.product == self } }
  public var days: Int { self == .marine ? 10 : 16 }
  public var resolution: String { self == .marine ? "5–9 km · regional" : "Variable · 1–25 km" }
  public var link: URL { URL(string: "https://open-meteo.com/")! }
  public var credit: String { "Open-Meteo · adapted" }
  public static let license = URL(string: "https://creativecommons.org/licenses/by/4.0/")!
  public static let evidence = "2026-12-18"
  public var endpoint: String {
    self == .marine
      ? "https://marine-api.open-meteo.com/v1/marine" : "https://api.open-meteo.com/v1/forecast"
  }

  public enum Right: Sendable {
    case access, derive, retain, display, redistribute
  }

  /// See docs/forecasts.md. Remove a product here to withdraw all operations,
  /// including access to personal snapshots, independently of the other product.
  public var permitted: Bool {
    allows(.access) && allows(.derive) && allows(.retain) && allows(.display)
  }

  public func allows(_ right: Right) -> Bool {
    Self.rights[self]?.contains(right) == true
  }
  private static let rights: [MeteoProduct: Set<Right>] = [
    .weather: [.access, .derive, .retain, .display],
    .marine: [.access, .derive, .retain, .display],
  ]
}

public enum ForecastOutcome: String, Codable, Sendable {
  case checked = "Checked"
  case partial = "Partial update · Check gaps"
  case failed = "Check failed · Older reading"
  case deferred = "Check deferred · Older reading"
}

public struct ForecastSeries: Codable, Hashable, Sendable {
  public let field: ForecastField
  public let cell, grid: Point
  public let start: Date
  public let values: [Double?]
  public let retrieved: Date
  public let issue: Date?
  public let expiry: Date
  public let revision: String
  public let coarse: Bool
  // Optional so old archives keep unknown check history.
  public internal(set) var cycle: TimeInterval?
  public internal(set) var useUntil: Date?
  public internal(set) var lastSuccess: Date?
  public internal(set) var lastAttempt: Date?
  public internal(set) var outcome: ForecastOutcome?

  public var validUntil: Date { min(expiry, useUntil ?? expiry) }
  public var retained: Bool { outcome == .failed || outcome == .partial || outcome == .deferred }
  public func usable(at now: Date) -> Bool {
    field.permitted && retrieved <= now && validUntil > now
  }

  public func stale(at now: Date) -> Bool {
    if let cycle, cycle.isFinite, cycle > 0 {
      return now >= (issue ?? retrieved) + 2 * cycle
    }
    return now >= retrieved + 21600
  }

  public func history(at now: Date, timing: TripTiming) -> String {
    history(at: now) { timing.label($0) }
  }

  func history(at now: Date, stamp: (Date) -> String) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(retrieved)) / 60)
    let age = minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    return [
      "Issued " + (issue.map(stamp) ?? "unknown"),
      "Downloaded " + stamp(retrieved) + " · " + age + " ago",
      stale(at: now) ? "Stale" : nil,
      outcome?.rawValue,
      "Last attempt " + (lastAttempt.map(stamp) ?? "unknown"),
      "Last successful check " + (lastSuccess.map(stamp) ?? "unknown"),
    ].compactMap { $0 }.joined(separator: " · ")
  }

  public init(
    field: ForecastField, cell: Point, grid: Point, start: Date, values: [Double?], retrieved: Date,
    issue: Date?, expiry: Date, revision: String, coarse: Bool
  ) {
    self.field = field
    self.cell = cell
    self.grid = grid
    self.start = start
    self.values = values
    self.retrieved = retrieved
    self.issue = issue
    self.expiry = expiry
    self.revision = revision
    self.coarse = coarse
  }
}

public struct MeteoQuota: Codable, Sendable {
  private struct Debit: Codable, Sendable {
    let weight: Int
    let at: Date
  }
  private var debits = [Debit]()
  public init() {}

  public func remaining(at now: Date) -> Int {
    // Reserve a call below each limit. Use rolling windows including a full
    // 31-day month. A clock rollback must not release future reservations.
    let limits: [(TimeInterval, Int)] = [
      (60, 600), (3600, 5000), (86400, 10000), (31 * 86400, 300000),
    ]
    return max(
      0,
      limits.reduce(Int.max) { result, window in
        let floor = now - window.0
        let remaining = debits.reduce(window.1 - 1) { value, debit in
          debit.at > floor ? value - debit.weight : value
        }
        return min(result, remaining)
      })
  }

  public mutating func spend(_ weight: Int, at now: Date) throws {
    guard weight > 0, weight <= remaining(at: now) else { throw WarningGap.limited }
    debits.removeAll { $0.at <= now - 31 * 86400 }
    debits.append(Debit(weight: weight, at: now))
  }
}

public struct MeteoBatch: Hashable, Codable, Sendable {
  public let product: MeteoProduct
  public let cells: [Point]
  public let start, end: Date
  public static let maxBytes = 2_000_000
  var hours: Int { Int(end.timeIntervalSince(start) / 3600) + 1 }
  public var estimate: Int { cells.count * (1200 + hours * (12 + product.fields.count * 9)) }
  public var weight: Int {
    let variables = max(1, Double(product.fields.count) / 10)
    let duration = max(1, Double(hours) / (14 * 24))
    return Int(ceil(Double(cells.count) * variables * duration))
  }

  public static func cell(_ point: Point) -> Point {
    Point((floor(point.lon * 10) + 0.5) / 10, (floor(point.lat * 10) + 0.5) / 10)
  }

  public static func plan(_ bounds: Bounds, window: RequestWindow, now: Date) -> [MeteoBatch] {
    guard bounds.supported, window.valid else { return [] }
    let points = bounds.cells.map { cell($0.center) }
    let hour = floor(now.timeIntervalSince1970 / 3600) * 3600
    let first = max(hour, floor(window.start.timeIntervalSince1970 / 3600) * 3600)
    let last = ceil(window.end.timeIntervalSince1970 / 3600) * 3600
    let midnight = floor(hour / 86400) * 86400
    var batches = [MeteoBatch]()
    for product in MeteoProduct.allCases where product.permitted {
      let end = min(last, midnight + Double(product.days) * 86400 - 3600)
      guard end >= first else { continue }
      for offset in stride(from: 0, to: points.count, by: 32) {
        let slice = Array(points[offset...].prefix(32))
        let batch = MeteoBatch(
          product: product, cells: slice, start: Date(timeIntervalSince1970: first),
          end: Date(timeIntervalSince1970: end))
        if let padded = batch.selecting(Set(slice)) { batches.append(padded) }
      }
    }
    return batches
  }

  public func selecting(_ subset: Set<Point>) -> MeteoBatch? {
    var selected = cells.filter(subset.contains)
    guard let point = selected.first else { return nil }
    if selected.count == 1 {
      let shift = point.lon < Bounds.basin.east - 0.1 ? 0.1 : -0.1
      selected.append(Self.cell(Point(point.lon + shift, point.lat)))
    }
    return MeteoBatch(product: product, cells: selected, start: start, end: end)
  }

  public var url: URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
    let latitude = cells.map { String($0.lat) }.joined(separator: ",")
    let longitude = cells.map { String($0.lon) }.joined(separator: ",")
    let fields = product.fields.map(\.rawValue).joined(separator: ",")
    return URL(
      string: product.endpoint + "?latitude=\(latitude)&longitude=\(longitude)&hourly=\(fields)"
        + "&timeformat=unixtime&cell_selection=sea&wind_speed_unit=kn"
        + "&start_hour=\(formatter.string(from:start))&end_hour=\(formatter.string(from:end))")!
  }
}
