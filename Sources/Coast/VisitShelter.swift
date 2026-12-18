import Foundation

/// Canonical point-specific record for qualified sources only. No current
/// OSM field establishes these semantics. Do not infer them from free text.
struct ShelterSector: Hashable, Codable, Sendable {
  enum Meaning: String, Codable, Sendable { case protection, exposure }
  let field: ForecastField
  let fromTrue, untilTrue: Double
  var meaning: Meaning
  let point: Point
  var valid: DateInterval
  let revision, credit: String

  var qualified: Bool {
    (field == .wind || field == .swell) && point.valid && valid.duration > 0
      && (0..<360).contains(fromTrue) && (0..<360).contains(untilTrue)
      && fromTrue != untilTrue && !revision.isEmpty && !credit.isEmpty
  }

  func contains(_ bearing: Double) -> Bool {
    if fromTrue < untilTrue { return fromTrue <= bearing && bearing < untilTrue }
    return bearing >= fromTrue || bearing < untilTrue
  }
}

private struct VisitSpan {
  let start, end: Date
  let status, reading: String
}

public struct VisitShelter: Sendable {
  public private(set) var summary = [String]()
  public private(set) var details = [String]()
  private static let unknown = "Local shelter unknown"

  public init(stop: Stop, point: Point, timing: TripTiming, visit: SeaLeg?) {
    let records = stop.listings.flatMap { $0.sectors ?? [] }.filter {
      $0.point == point && $0.qualified
    }
    let samples = visit?.samples ?? []
    func stamp(_ time: Date) -> String { timing.label(time, atStop: true) }

    for field in [ForecastField.wind, .swell] {
      let rules = records.filter { $0.field == field }
      let label = field.label + " · "
      var spans = [VisitSpan]()
      // SeaRoute.stop supplies endpoints and one interior witness per
      // model hour. Only that witness establishes interpolation support.
      for i in stride(from: 1, to: samples.count - 1, by: 2) {
        if Task.isCancelled { return }
        let sample = samples[i]
        guard let a = samples[i - 1].time, let b = samples[i + 1].time, a < b,
          sample.point == point, sample.stopped
        else { continue }
        spans += Self.intervals(sample, a, b, field, rules)
      }
      guard let first = spans.first else {
        summary.append(label + Self.unknown + " · Visit interval unknown")
        continue
      }
      var line = label + stamp(first.start) + " · " + first.status + " · " + first.reading
      if let change = spans.first(where: { $0.status != first.status }) {
        line += " → " + stamp(change.start) + " · " + change.status
      }
      summary.append(line)
      for span in spans {
        details.append(
          label + stamp(span.start) + " – " + stamp(span.end) + " · " + span.status + " · "
            + span.reading)
      }
      var seen = Set<String>()
      for sample in samples where sample.point == point {
        guard let reading = sample.readings[field], seen.insert(reading.source.revision).inserted
        else { continue }
        let source = reading.source
        details.append(
          label + source.history(at: sample.evaluated ?? source.retrieved, timing: timing)
            + " · Expires " + stamp(source.validUntil) + " · " + field.product.credit)
      }
      for rule in rules {
        details.append(
          label + rule.meaning.rawValue + " · from \(rule.fromTrue)° to \(rule.untilTrue)° true · "
            + stamp(rule.valid.start) + " – " + stamp(rule.valid.end) + " · " + rule.revision
            + " · " + rule.credit)
      }
    }
    if samples.first?.point == point { details += visit?.changes ?? [] }
  }

  private static func intervals(
    _ sample: SeaSample, _ a: Date, _ b: Date, _ field: ForecastField, _ rules: [ShelterSector]
  ) -> [VisitSpan] {
    let magnitude = sample.readings[field]
    let angle = sample.readings[field == .wind ? .windDirection : .swellDirection]
    let coarse = angle?.coarse == true || magnitude?.coarse == true
    let context = coarse ? "Regional · coarse · " : ""
    guard let angle, let magnitude, angle.estimated, magnitude.estimated,
      angle.from <= a, b <= angle.through, magnitude.from <= a, b <= magnitude.through,
      let left = angle.source.reading(at: a)?.value, let right = angle.source.reading(at: b)?.value
    else {
      return [
        VisitSpan(
          start: a, end: b, status: unknown + " · Forecast gap",
          reading: context + (magnitude?.quantity ?? "Magnitude missing"))
      ]
    }
    let delta = SeaBearing.relative(right, to: left)
    var cuts: Set<Date> = [a, b]
    for rule in rules {
      for time in [rule.valid.start, rule.valid.end] where a < time && time < b {
        cuts.insert(time)
      }
      // Interpolate along the shorter true arc, splitting even if both
      // endpoints lie outside a narrow sector which straddles north.
      if delta != 0 {
        for bound in [rule.fromTrue, rule.untilTrue] {
          let fraction = SeaBearing.relative(bound, to: left) / delta
          if fraction > 0 && fraction < 1 { cuts.insert(a + b.timeIntervalSince(a) * fraction) }
        }
      }
    }
    let ordered = cuts.sorted()
    return zip(ordered, ordered.dropFirst()).map { start, end in
      let mid = start + end.timeIntervalSince(start) / 2
      let bearing = angle.source.reading(at: mid) ?? angle
      let amount = magnitude.source.reading(at: mid) ?? magnitude
      let active = rules.filter { $0.valid.start <= mid && mid < $0.valid.end }
      let matches = Set(active.filter { $0.contains(bearing.value) }.map(\.meaning))
      let status: String
      if coarse || matches.count > 1 {
        status = unknown
      } else if matches.contains(.exposure) {
        status = "Exposed sector"
      } else if matches.contains(.protection) {
        status = "Protected sector"
      } else if active.contains(where: { $0.meaning == .protection }) {
        status = "Outside documented protection · " + unknown
      } else {
        status = unknown
      }
      return VisitSpan(
        start: start, end: end, status: status,
        reading: context + "Estimated midpoint · " + amount.quantity + " " + bearing.quantity)
    }
  }
}
