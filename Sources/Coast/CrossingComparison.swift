import Foundation

public enum CrossingPart: String, CaseIterable, Sendable {
  case out = "Outward"
  case stop = "At the stop"
  case back = "Home"
  case limit = "At limit"
}

extension SeaPassage {
  subscript(part: CrossingPart) -> SeaLeg {
    switch part {
    case .out: out
    case .stop: stop
    case .back: back
    case .limit: limit
    }
  }
}

public struct PassageChange: Sendable {
  public let part: CrossingPart
  public let target: SeaSample
  public let fields: [ForecastField]
  public let start, end: Double
  public let label: String
}

// Each direction has its own index. Chainage and ordered segments distinguish
// later passes and both sides of a turn, even for an untimed sketch.
private struct CrossingKey: Hashable {
  let point: Point
  let distance: Double
  let time: Date?
  let segments: [Int]

  init(_ s: SeaSample) {
    point = s.point
    distance = s.nm
    time = s.time
    segments = s.mark.courses.map(\.segment)
  }
}

extension SeaReading {
  fileprivate func sameSupport(_ other: Self) -> Bool {
    source.cell == other.source.cell && source.grid == other.source.grid
      && source.field == other.source.field && from == other.from && through == other.through
      && coarse == other.coarse
  }

  fileprivate func cue(_ mark: SeaMark) -> String {
    let field = source.field
    guard field.directional else { return "" }
    return mark.courses.map { segment, bearing in
      let angle = SeaBearing.relative(value, to: bearing)
      let prefix =
        mark.courses.count == 1
        ? "" : (mark.courses.first?.segment == segment ? "Approach " : "Exit ")
      switch field {
      case .windDirection, .currentDirection:
        return prefix + SeaBearing.alignment(angle, current: field == .currentDirection)
      default: return prefix + SeaBearing.seas(angle)
      }
    }.joined(separator: " → ")
  }

  fileprivate func differs(_ other: Self, at mark: SeaMark, limits: WeatherLimits) -> Bool {
    // Age is displayed independently. A new issue with the same forecast
    // must not turn every older sample into a change.
    if !sameSupport(other) || source.retained != other.source.retained {
      return true
    }
    let stop = mark.courses.isEmpty
    if limits.state(self, stop: stop) != limits.state(other, stop: stop) { return true }
    if source.field == .gust || source.field == .wind {
      return String(format: "%.0f", value) != String(format: "%.0f", other.value)
    }
    return quantity != other.quantity || cue(mark) != other.cue(mark)
  }
}

private struct LegReport {
  var changes = [PassageChange]()
  var comparable = false
  var coverage: String
  var issues = [String]()

  init(
    _ part: CrossingPart, latest: SeaLeg, saved: SeaLeg?, timing: TripTiming, now: Date,
    limits: WeatherLimits
  ) throws {
    let samples = latest.samples
    let prefix = part.rawValue + " · "
    coverage = prefix + "Unchecked"
    guard let first = samples.first, let last = samples.last else { return }
    let old = Dictionary(
      (saved?.samples ?? []).map { (CrossingKey($0), $0) }, uniquingKeysWith: { lhs, _ in lhs })
    var available = false
    var gaps = Set<ForecastField>()
    var retained = Set<ForecastField>()
    var changed = Set<ForecastField>()
    var lower: SeaSample?
    var target: SeaSample?
    var upper: SeaSample?
    func fraction(_ s: SeaSample) -> Double {
      if last.nm > 0 { return s.nm / last.nm }
      guard let start = first.time, let end = last.time, end > start, let t = s.time else {
        return 0
      }
      return t.timeIntervalSince(start) / end.timeIntervalSince(start)
    }
    func names(_ fields: Set<ForecastField>) -> String {
      ForecastField.allCases.filter(fields.contains).map(\.label).joined(separator: ", ")
    }
    func finish() {
      guard let a = lower, let b = upper, let witness = target else { return }
      var label = prefix + timing.label(a.time, atStop: part == .stop)
      if a.time != b.time { label += " – " + timing.label(b.time, atStop: part == .stop) }
      if let segment = witness.mark.courses.first?.segment {
        label += String(format: " · Segment %d · %.2f NM", segment, witness.nm)
      }
      changes.append(
        PassageChange(
          part: part, target: witness, fields: ForecastField.allCases.filter(changed.contains),
          start: fraction(a), end: fraction(b), label: label + " · " + names(changed)))
      lower = nil
      target = nil
      changed.removeAll()
    }

    for (index, sample) in samples.enumerated() {
      try Task.checkCancellation()
      available = available || !sample.readings.isEmpty
      gaps.formUnion(sample.missing)
      for (field, reading) in sample.readings
      where reading.source.retained || reading.source.stale(at: now) {
        retained.insert(field)
      }
      guard let previous = old[CrossingKey(sample)] else { continue }
      var fields = Set<ForecastField>()
      for field in ForecastField.allCases {
        switch (sample.readings[field], previous.readings[field]) {
        case (nil, nil): continue
        case (let value?, let before?):
          if value.sameSupport(before) { comparable = true }
          if value.differs(before, at: sample.mark, limits: limits) { fields.insert(field) }
        default: fields.insert(field)
        }
      }

      // Interior witnesses represent a whole support interval. A lone boundary
      // contributes only a point. Do not join stretches across a reversal.
      if !fields.isEmpty {
        let interior = !index.isMultiple(of: 2)
        if lower == nil { lower = interior ? samples[index - 1] : sample }
        if target == nil || (interior && target?.turn == true) { target = sample }
        upper = interior ? samples[index + 1] : sample
        changed.formUnion(fields)
      } else if !index.isMultiple(of: 2) {
        finish()
      }
      if sample.turn, let entry = sample.mark.courses.first, let exit = sample.mark.courses.last,
        abs(SeaBearing.relative(exit.bearing, to: entry.bearing)) >= 135
      {
        finish()
      }
    }
    finish()
    coverage =
      prefix
      + (!available
        ? "No coverage" : gaps.isEmpty ? "Covered" : "First coverage · Gaps in " + names(gaps))
    if !retained.isEmpty { issues.append(prefix + "Older readings · " + names(retained)) }
    if !gaps.isEmpty {
      issues.append(prefix + "Gaps · " + names(gaps))
      issues += latest.gaps.prefix(3).map { $0.label }
      if latest.gaps.count > 3 { issues.append("Plus \(latest.gaps.count - 3) more intervals") }
    }
  }
}

public struct CrossingComparison: Sendable {
  public let id = UUID()
  public let latest: SeaPassage
  public let saved: SeaPassage?
  public let planned, limit: [PassageChange]
  public let firstCoverage: [String]
  public let hasComparable, limitComparable: Bool
  public let summary: String?
  public let now: Date
  private let limits: WeatherLimits
  private let timing: TripTiming
  private let currentSources, previousSources: [Point: [ForecastSeries]]

  init(
    _ row: DeparturePreview, areas: [SavedArea], archive: CrossingArchive?, now: Date,
    savedVersion: Bool = false
  ) throws {
    let limits = WeatherLimits(row.version.boat)
    self.limits = limits
    self.now = now
    timing = row.timing
    let local = areas.flatMap(\.forecasts)
    let originals = archive?.series ?? []
    currentSources = Dictionary(grouping: local, by: \.cell)
    previousSources = Dictionary(grouping: originals, by: \.cell)
    let live = try SeaPassage(
      row, series: local, areas: areas, now: now,
      boundaries: Set(originals.filter { $0.usable(at: now) }.map(\.grid)))
    latest = live
    let historical: SeaPassage?
    if archive != nil || savedVersion {
      historical = try SeaPassage(
        row, series: originals,
        areas: (archive?.water ?? [:]).map {
          SavedArea(id: $0.key, name: "Saved", chart: $0.value)
        }, now: now, boundaries: Set(local.filter { $0.usable(at: now) }.map(\.grid)))
    } else {
      historical = nil
    }
    saved = historical
    let parts = CrossingPart.allCases.filter { $0 != .limit || row.schedule.limit != nil }
    let hasSnapshot = parts.contains { part in
      historical?[part].samples.contains { !$0.readings.isEmpty } == true
    }
    let reference = hasSnapshot || originals.contains { !$0.usable(at: now) } ? historical : nil
    let reports = try parts.map { part in
      try LegReport(
        part, latest: live[part], saved: reference?[part], timing: row.timing, now: now,
        limits: limits)
    }
    let grouped = reports.flatMap(\.changes)
    planned = grouped.filter { $0.part != .limit }
    limit = grouped.filter { $0.part == .limit }
    firstCoverage = reference == nil ? reports.map(\.coverage) : []
    let split = parts.firstIndex(of: .limit) ?? reports.count
    hasComparable = reports.prefix(split).contains(where: \.comparable)
    limitComparable = reports.dropFirst(split).contains(where: \.comparable)
    let issues = reports.flatMap(\.issues)
    summary = issues.isEmpty ? nil : issues.joined(separator: "\n")
  }

  private func missing(_ field: ForecastField, mark: SeaMark, saved: Bool) -> String {
    guard let time = mark.time else { return "Time missing" }
    let sources = (saved ? previousSources : currentSources)[MeteoBatch.cell(mark.point)] ?? []
    let candidates = sources.filter {
      $0.field == field && time >= $0.start - (field.interval ? 3600 : 0)
        && time <= $0.start + 3600 * Double($0.values.count - 1)
    }
    if candidates.isEmpty { return "Unchecked" }
    if candidates.allSatisfy({ !$0.usable(at: now) || $0.validUntil < time }) {
      return "Expired or unavailable"
    }
    return "Gap · No supported reading"
  }

  public func details(_ sample: SeaSample, clock: Date? = nil) -> [String] {
    let mark = sample.mark
    let live = latest.sample(mark)
    let original = saved?.sample(mark)
    var lines = [
      timing.label(mark.time, atStop: sample.stopped)
        + String(format: " · %.5f°, %.5f°", sample.point.lat, sample.point.lon)
    ]
    for (segment, bearing) in mark.courses {
      lines.append(
        String(format: "Segment %d · Course %03d° true", segment, Int(bearing.rounded()) % 360))
    }
    func describe(_ field: ForecastField, _ reading: SeaReading?, saved: Bool) -> String {
      let prefix = saved ? "Saved · " : "Latest · "
      guard let reading else { return prefix + missing(field, mark: mark, saved: saved) }
      let source = reading.source
      let cue = reading.cue(mark)
      let nearby = reading.coarse ? " · Nearby water · Coarse" : ""
      let regional = field == .current || field == .currentDirection ? " · Regional only" : ""
      let grid = String(format: " · Grid %.4f°, %.4f° · ", source.grid.lat, source.grid.lon)
      let quantity =
        WeatherLimits.fields.contains(field)
        ? limits.detail(reading, stop: sample.stopped) : reading.quantity
      return prefix + quantity + (cue.isEmpty ? "" : " · " + cue) + nearby + regional
        + " · Valid for " + reading.window(timing) + " · "
        + source.history(at: clock ?? now, timing: timing) + " · Expires "
        + timing.label(source.validUntil)
        + grid + field.product.resolution
    }
    for field in ForecastField.allCases {
      let latestValue = live.readings[field]
      let before = original?.readings[field]
      var header = field.label
      if original != nil && firstCoverage.isEmpty {
        switch (latestValue, before) {
        case (let a?, let b?) where !a.sameSupport(b): header += " · Different sample"
        case (nil, _?): header += " · Coverage lost"
        case (_?, nil): header += " · Newly covered"
        default: break
        }
      }
      lines += [header, describe(field, latestValue, saved: false)]
      if original != nil { lines.append(describe(field, before, saved: true)) }
    }
    return lines
  }
}

extension SeaSample {
  public func age(at now: Date) -> String {
    let dates = Set(readings.values.map(\.source.retrieved))
    guard let first = dates.min(), let last = dates.max() else { return "No supported reading" }
    func age(_ date: Date) -> String {
      let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
      return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
    return "Downloaded " + (first == last ? age(first) : age(last) + " – " + age(first)) + " ago"
  }

  public func changedReadings(from previous: SeaSample?, boat: TripBoat = TripBoat())
    -> [ForecastField]
  {
    guard let previous, CrossingKey(previous) == CrossingKey(self) else { return [] }
    return ForecastField.allCases.filter { field in
      switch (readings[field], previous.readings[field]) {
      case (nil, nil): false
      case (let a?, let b?): a.differs(b, at: mark, limits: WeatherLimits(boat))
      default: true
      }
    }
  }
}
