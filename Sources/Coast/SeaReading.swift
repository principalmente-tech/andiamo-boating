import Foundation

private func decimal(_ value: Double) -> String {
  String(format: value == value.rounded() ? "%.0f" : "%.1f", value)
}

public struct SeaReading: Sendable {
  public let value: Double
  public let from, through: Date
  public let source: ForecastSeries
  public let coarse: Bool
  public var estimated: Bool { from != through && !source.field.interval }

  func window(_ timing: TripTiming) -> String {
    if from == through { return timing.label(from) }
    let prefix = estimated ? "Estimated between " : "Hour "
    return prefix + timing.label(from) + " – " + timing.label(through)
  }

  var quantity: String {
    if source.field.directional {
      let direction = source.field == .currentDirection ? "toward" : "from"
      return direction + " " + String(format: "%03d° true", Int(value.rounded()) % 360)
    }
    return decimal(value) + " " + source.field.unit
  }
}

extension ForecastSeries {
  func reading(at time: Date, nearshore: Bool = false) -> SeaReading? {
    let delta = time.timeIntervalSince(start)
    // Absorb sub-microsecond Date and inverse geodesic residuals only.
    let seconds = abs(delta - delta.rounded()) < 1e-6 ? delta.rounded() : delta
    let hour = seconds / 3600
    guard hour > -1, hour <= Double(values.count - 1) else { return nil }
    let upper = Int(ceil(hour))
    guard let v = values[upper] else { return nil }
    let through = start + Double(upper) * 3600
    guard field.permitted, through <= expiry, through < (useUntil ?? .distantFuture) else {
      return nil
    }
    let value: Double
    let from: Date
    if field.interval {
      from = through - 3600
      value = v
    } else if hour == Double(upper) {
      from = through
      value = v
    } else {
      guard upper > 0, let u = values[upper - 1] else { return nil }
      from = through - 3600
      let fraction = hour - Double(upper - 1)
      if field.directional {
        guard let angle = SeaBearing.interpolate(u, v, fraction) else { return nil }
        value = angle
      } else {
        value = u + (v - u) * fraction
      }
    }
    return SeaReading(
      value: value, from: from, through: through, source: self, coarse: coarse || nearshore)
  }
}

public struct SeaSample: Sendable {
  let mark: SeaMark
  public let readings: [ForecastField: SeaReading]
  var evaluated: Date? = nil
  public var point: Point { mark.point }
  public var time: Date? { mark.time }
  public var nm: Double { mark.nm }
  public var singleTime: Bool { mark.singleTime }
  public var turn: Bool { mark.courses.count > 1 }
  var stopped: Bool { mark.courses.isEmpty }
  func local(_ field: ForecastField) -> SeaReading? {
    guard let value = readings[field], !stopped || !value.coarse else { return nil }
    return value
  }

  public var missing: [ForecastField] { ForecastField.allCases.filter { local($0) == nil } }

  var seaState: String {
    let wave = local(.wave)?.quantity ?? "—"
    let cues = mark.courses.map { course -> String in
      func cue(_ field: ForecastField) -> String? {
        local(field).map { SeaBearing.seas(SeaBearing.relative($0.value, to: course.bearing)) }
      }
      guard let sea = cue(.waveDirection) else { return "" }
      if let swell = cue(.swellDirection), swell != sea {
        return sea + " seas · " + swell + " swell"
      }
      return sea + " seas"
    }.filter { !$0.isEmpty }
    let description = cues.first == cues.last ? (cues.first ?? "") : cues.joined(separator: " → ")
    return wave + (description.isEmpty ? "" : " " + description)
  }

  public var compact: String {
    guard time != nil else { return "Time missing · Forecast gap" }
    let gust = local(.gust).map { String(format: "%.0f kn", $0.value) } ?? "—"
    var text = "Gusts " + gust + " · " + seaState
    if !missing.isEmpty { text += " · Gap" }
    if readings.values.contains(where: { $0.coarse }) { text += " · Coarse" }
    if readings.values.contains(where: { $0.estimated }) { text += " · Est." }
    if let evaluated, readings.values.contains(where: { $0.source.stale(at: evaluated) }) {
      text += " · Stale"
    }
    if readings.values.contains(where: { $0.source.retained }) { text += " · Update gap" }
    return text
  }

  public func details(_ timing: TripTiming) -> [String] {
    let label = singleTime ? "Single time · " : ""
    var rows = [
      label + timing.label(time, atStop: stopped)
        + String(format: " · %.5f°, %.5f°", point.lat, point.lon)
    ]
    for (segment, bearing) in mark.courses {
      let phase = !turn ? "" : segment == mark.courses.first?.segment ? "Approach · " : "Exit · "
      rows.append(
        phase + "Segment \(segment) · Course "
          + String(format: "%03d° true", Int(bearing.rounded()) % 360))
      for field in [
        ForecastField.waveDirection, .swellDirection, .windDirection, .currentDirection,
      ] {
        guard let reading = readings[field] else { continue }
        let angle = SeaBearing.relative(reading.value, to: bearing)
        let context: String
        switch field {
        case .currentDirection:
          context = "Regional current " + SeaBearing.alignment(angle, current: true)
        case .windDirection: context = "Wind " + SeaBearing.alignment(angle, current: false)
        case .swellDirection: context = SeaBearing.seas(angle) + " swell"
        default: context = SeaBearing.seas(angle) + " seas"
        }
        rows.append(
          context + " · " + reading.quantity + String(format: " · %+.1f° relative", angle))
      }
    }
    if !missing.isEmpty { rows.append("Missing · " + missing.map(\.label).joined(separator: ", ")) }
    for field in ForecastField.allCases {
      guard let entry = readings[field] else { continue }
      let source = entry.source
      let qualifier = entry.coarse ? "Nearby water · coarse · " : ""
      let context = field == .current || field == .currentDirection ? "Regional only · " : ""
      let quantity =
        field.directional
        ? String(format: "%03d° true", Int(entry.value.rounded()) % 360) : entry.quantity
      let reading = context + qualifier + field.label + " " + quantity
      let dates = source.history(at: evaluated ?? source.retrieved, timing: timing)
      rows.append(
        reading + " · Valid for " + entry.window(timing) + " · " + dates
          + " · Expires " + timing.label(source.validUntil)
          + String(format: " · Grid %.4f°, %.4f° · ", source.grid.lat, source.grid.lon)
          + field.product.resolution)
    }
    return rows
  }
}

public struct SeaGap: Sendable {
  public let start, end: Double
  public let label: String
  public let index: Int
}

public struct SeaJump: Sendable {
  public let label: String
  public let index: Int
}

public struct SeaLeg: Sendable {
  let missingFields: [ForecastField]
  public let samples: [SeaSample]
  public private(set) var gaps = [SeaGap]()
  public private(set) var coverage = [String]()
  public private(set) var rain = [String]()
  public private(set) var jumps = [SeaJump]()
  public private(set) var changes = [String]()

  public let weather: WeatherReport
  init(_ samples: [SeaSample], timing: TripTiming, boat: TripBoat = TripBoat()) {
    weather = WeatherReport(samples, timing: timing, limits: WeatherLimits(boat))
    self.samples = samples
    let missing = Set(samples.flatMap(\.missing))
    missingFields = ForecastField.allCases.filter { missing.contains($0) }
    for (i, s) in samples.enumerated() where s.turn {
      jumps.append(
        SeaJump(
          label: "Turn · " + timing.label(s.time) + String(format: " · %.2f NM", s.nm), index: i))
    }
    guard let start = samples.first?.time, let end = samples.last?.time, end > start else { return }
    if samples.first?.stopped == true {
      changes = visitChanges(timing)
    }
    let duration = end.timeIntervalSince(start)
    var covered = [ForecastField: Double]()
    var amounts = [Date: [Point: Double]]()
    var spans = [(first: Int, last: Int, missing: [ForecastField])]()
    for i in stride(from: 1, to: samples.count - 1, by: 2) {
      let s = samples[i]
      guard let a = samples[i - 1].time, let b = samples[i + 1].time, b > a else { continue }
      let missing = s.missing
      for field in ForecastField.allCases where !missing.contains(field) {
        covered[field, default: 0] += b.timeIntervalSince(a)
      }
      if !missing.isEmpty {
        if let span = spans.last, span.missing == missing && span.last == i - 1 {
          spans[spans.count - 1].last = i + 1
        } else {
          spans.append((i - 1, i + 1, missing))
        }
      }
      if let total = s.local(.rain) {
        amounts[total.through, default: [:]][total.source.grid] = total.value
      }
    }
    for span in spans {
      guard let a = samples[span.first].time, let b = samples[span.last].time else { continue }
      let label =
        "Gap · " + timing.label(a) + " – " + timing.label(b) + " · "
        + span.missing.map(\.label).joined(separator: ", ")
      let index = span.first + 1
      gaps.append(
        SeaGap(
          start: a.timeIntervalSince(start) / duration, end: b.timeIntervalSince(start) / duration,
          label: label, index: index))
      jumps.append(SeaJump(label: label, index: index))
    }
    let groups = Dictionary(grouping: ForecastField.allCases) { covered[$0, default: 0] }
    for seconds in groups.keys.sorted() {
      let names = groups[seconds, default: []].map(\.label).joined(separator: ", ")
      let percent = min(100, seconds / duration * 100)
      let value =
        percent > 99.95 && duration - seconds > 1e-6
        ? "<100" : decimal((percent * 10).rounded() / 10)
      coverage.append(value + "% · " + names)
    }
    for field in [ForecastField.wind, .gust, .wave, .swell, .visibility] {
      var peak: (index: Int, reading: SeaReading)?
      for (i, s) in samples.enumerated() {
        guard let v = s.local(field) else { continue }
        if field.interval && (i % 2 == 0 || v.through <= start || v.from >= end) { continue }
        if let previous = peak?.reading.value,
          field == .visibility ? previous <= v.value : previous >= v.value
        {
          continue
        }
        peak = (i, v)
      }
      if let (i, v) = peak {
        let s = samples[i]
        let prefix = field == .visibility ? "Minimum " : "Peak "
        let place = String(format: " · %.4f°, %.4f°", s.point.lat, s.point.lon)
        let when =
          field.interval
          ? v.window(timing) : timing.label(s.time) + (v.estimated ? " · Estimated" : "")
        jumps.append(
          SeaJump(label: prefix + field.label + " " + v.quantity + " · " + when + place, index: i))
      }
    }
    for date in amounts.keys.sorted() {
      let cells = amounts[date, default: [:]]
      guard let min = cells.values.min(), let max = cells.values.max() else { continue }
      let range = (min == max ? decimal(min) : decimal(min) + "–" + decimal(max)) + " mm"
      let locations = cells.map { point, amount in
        decimal(amount) + String(format: " mm at %.4f°, %.4f°", point.lat, point.lon)
      }.sorted()
      rain.append(
        "Rain · " + range + " · " + timing.label(date - 3600) + " – " + timing.label(date) + " · "
          + locations.joined(separator: ", "))
    }
  }
}

extension SeaLeg {
  // Report changes at the model instants and at the two ends of the stay.
  // Interior witnesses contribute interval fields only, never a second peak.
  private func visitChanges(_ timing: TripTiming) -> [String] {
    var output = [String]()
    var previous = [ForecastField: SeaReading]()
    for (index, sample) in samples.enumerated() {
      if Task.isCancelled { break }
      var local = [String]()
      var nearby = [String]()
      var regional = [String]()
      for field in ForecastField.allCases where field.interval == (index % 2 == 1) {
        guard let value = sample.readings[field] else {
          if previous.removeValue(forKey: field) != nil { local.append(field.label + " gap") }
          continue
        }
        let before = previous.updateValue(value, forKey: field)
        guard
          before?.quantity != value.quantity || before?.coarse != value.coarse
            || before?.source.revision != value.source.revision
        else { continue }
        let quantity =
          field.directional
          ? String(format: "%03d° true", Int(value.value.rounded()) % 360) : value.quantity
        var text = field.label + " " + quantity
        if field.interval { text += " · " + value.window(timing) }
        if value.estimated { text += " · Estimated" }
        if field == .current || field == .currentDirection {
          regional.append(text + (value.coarse ? " · coarse" : ""))
        } else if value.coarse {
          nearby.append(text)
        } else {
          local.append(text)
        }
      }
      let clock = timing.label(sample.time, atStop: true)
      if !local.isEmpty { output.append(clock + " · " + local.joined(separator: ", ")) }
      if !nearby.isEmpty {
        output.append(clock + " · Nearby water · coarse · " + nearby.joined(separator: ", "))
      }
      if !regional.isEmpty { output.append(clock + " · " + regional.joined(separator: ", ")) }
    }
    return output
  }
}
