import Foundation

struct WeatherLimits: Sendable, Equatable {
  static let fields: [ForecastField] = [.wind, .gust, .wave]
  let values: [ForecastField: Double]
  init(_ boat: TripBoat) {
    var v = [ForecastField: Double]()
    v[.wind] = boat.value(.windLimit)
    v[.gust] = boat.value(.gustLimit)
    v[.wave] = boat.value(.waveLimit)
    values = v
  }
  var description: String {
    Self.fields.map { field in
      field.label + " · " + (values[field].map { "\($0) " + field.unit } ?? "No limit set")
    }.joined(separator: "\n")
  }

  enum State: String {
    case below = "Below"
    case equal = "At personal limit"
    case over = "Over"
  }

  func state(_ reading: SeaReading, stop: Bool) -> State? {
    guard let limit = values[reading.source.field], !(stop && reading.coarse) else { return nil }
    return reading.value > limit ? .over : reading.value == limit ? .equal : .below
  }

  func detail(_ reading: SeaReading, stop: Bool) -> String {
    let field = reading.source.field
    guard let limit = values[field] else { return reading.quantity + " · No limit set" }
    guard let state = state(reading, stop: stop) else {
      return reading.quantity + " · Local reading unavailable"
    }
    return "\(reading.value) \(field.unit) · \(state.rawValue) · Limit \(limit) \(field.unit)"
  }
}

public struct WeatherFinding: Sendable {
  public let field: ForecastField
  public let label: String
  public let index: Int
  public let over: Bool
  public var spoken: String {
    label.replacingOccurrences(of: " kn", with: " knots").replacingOccurrences(
      of: " m ·", with: " metres ·")
  }
}

public struct WeatherReport: Sendable {
  public private(set) var findings = [WeatherFinding]()
  public private(set) var gaps = [ForecastField]()
  public var over: Int { findings.filter(\.over).count }
  public private(set) var summary = ""

  init(_ samples: [SeaSample], timing: TripTiming, limits: WeatherLimits) {
    guard !limits.values.isEmpty else {
      summary = "No limit set"
      return
    }
    guard let first = samples.first, first.time != nil else {
      summary = "No timed readings"
      return
    }
    var status = [String]()
    for field in WeatherLimits.fields {
      guard limits.values[field] != nil else { continue }
      var peak: (index: Int, reading: SeaReading, state: WeatherLimits.State)?
      var start = 0
      var end = 0
      var highest: WeatherLimits.State?
      func flush() {
        guard let hit = peak else { return }
        let sample = samples[hit.index]
        let reading = hit.reading
        var label = field.label + " " + limits.detail(reading, stop: sample.stopped)
        if sample.singleTime { label += " · Single time" }
        if reading.coarse { label += " · Nearby water · Coarse" }
        if reading.estimated { label += " · Estimated" }
        if let now = sample.evaluated, reading.source.stale(at: now) { label += " · Stale" }
        if reading.source.retained { label += " · Update gap" }
        label += " · " + timing.label(samples[start].time, atStop: sample.stopped)
        if samples[start].time != samples[end].time {
          label += " – " + timing.label(samples[end].time, atStop: sample.stopped)
        }
        if !sample.stopped { label += String(format: " · %.2f NM", sample.nm) }
        if field.interval { label += " · " + reading.window(timing) }
        findings.append(
          WeatherFinding(field: field, label: label, index: hit.index, over: hit.state == .over))
        peak = nil
      }
      for (i, sample) in samples.enumerated() {
        if Task.isCancelled { break }
        // Only the interior witness owns the gust interval. At an exact
        // departure boundary the previous hour can have a different maximum.
        if field.interval && !sample.singleTime && samples.count > 1 && i.isMultiple(of: 2) {
          continue
        }
        guard let reading = sample.local(field),
          let state = limits.state(reading, stop: sample.stopped)
        else {
          flush()
          if !gaps.contains(field) { gaps.append(field) }
          continue
        }
        if highest == nil || state == .over || (state == .equal && highest == .below) {
          highest = state
        }
        if state != peak?.state || (field.interval && peak?.reading.through != reading.through) {
          flush()
        }
        guard state != .below else { continue }
        if peak == nil { start = field.interval && !sample.singleTime && i > 0 ? i - 1 : i }
        end = field.interval && !sample.singleTime && i + 1 < samples.count ? i + 1 : i
        if peak == nil || reading.value > (peak?.reading.value ?? 0) {
          peak = (i, reading, state)
        }
      }
      flush()
      if let highest { status.append(field.label + " " + highest.rawValue) }
    }
    findings.sort { ($0.index, $0.field.rawValue) < ($1.index, $1.field.rawValue) }
    if !gaps.isEmpty { status.append("Unavailable · " + gaps.map(\.label).joined(separator: ", ")) }
    summary = (first.singleTime ? "Single time · " : "") + status.joined(separator: " · ")
  }
}

extension DeparturePanel {
  public func dayWeather(_ row: DeparturePreview) async -> [String] {
    guard !WeatherLimits(row.version.boat).values.isEmpty else { return ["Weather · No limit set"] }
    let maps = evidenceAreas
    let now = evidenceBoard.now
    let worker = Task.detached(priority: .utility) {
      let sea = try SeaPassage(row, series: maps.flatMap(\.forecasts), areas: maps, now: now)
      return [
        "Outward · " + sea.out.weather.summary,
        "Stop · " + sea.stop.weather.summary,
        "Home · " + sea.back.weather.summary,
      ]
    }
    return await withTaskCancellationHandler {
      (try? await worker.value) ?? ["Weather comparison unavailable"]
    } onCancel: {
      worker.cancel()
    }
  }
}
