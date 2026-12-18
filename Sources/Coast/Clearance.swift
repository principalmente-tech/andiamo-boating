import Foundation

// Keep effective inputs separate from metadata such as download date, leg
// number and the unused hours of a prediction.
struct ClearanceReading: Codable, Hashable, Sendable {
  let kind: ClearanceKind
  let revision, reference: String
  let metres, uncertainty, radius, draft: Double
  var margin: Double?
  let rise, error: Double?
  let basis: String?

  var remaining: Double {
    // Decimal chart entries should cancel exactly at equality.
    let terms = [
      metres, -uncertainty, kind == .depth ? rise ?? 0 : -(rise ?? 0),
      -(error ?? 0), -draft, -(margin ?? 0),
    ]
    var sum = Decimal.zero
    for term in terms {
      guard let value = Decimal(string: String(term)), !value.isNaN else {
        return terms.reduce(0, +)
      }
      sum += value
    }
    guard !sum.isNaN, let result = Double(sum.description) else { return terms.reduce(0, +) }
    return result
  }

  var label: String {
    let title = kind == .depth ? "Least depth" : "Opening"
    let water =
      rise.map { "Water level \($0) m · Uncertainty \(error ?? 0) m" }
      ?? "Reference only"
    let gap = margin.map { "Margin \($0) m" } ?? "No margin set · Physical gap"
    let sign = remaining > 0 ? "+" : ""
    return "\(title) \(metres) m · \(reference) · Uncertainty \(uncertainty) m\n"
      + water + " · " + (kind == .depth ? "Loaded" : "Air")
      + " draft \(draft) m · " + gap + "\n\(sign)\(remaining) m · Actual clearance unknown"
  }
}

extension LegIssue {
  public var shortfall: Bool { clearance.map { $0.remaining <= 0 } ?? false }
  public var isEstimate: Bool { clearance != nil }
  public var crossingLabel: String {
    guard let entry else { return "Untimed" }
    if let exit, exit != entry { return entry.chartTime + " – " + exit.chartTime }
    return entry.chartTime
  }
  public var clearanceGap: Bool { source.hasPrefix("unchecked/") }
}

public struct ClearanceEncounter: Sendable {
  public let indices: [Int]
  public let limiting: Int
  public let remaining: Double
  public let title: String
  let key: String
}

extension LegCheck {
  public var conflicts: [ClearanceEncounter] { encounters.filter { $0.remaining <= 0 } }
  public var clearanceSummary: String {
    var items = [String]()
    if !conflicts.isEmpty { items.append("Review estimate · \(conflicts.count)") }
    for item in issues where item.clearanceGap && !items.contains(item.reason) {
      items.append(item.reason)
    }
    if !encounters.isEmpty { items.append("Actual clearance unknown") }
    return items.joined(separator: " · ")
  }

  public var encounters: [ClearanceEncounter] {
    var groups = [[Int]]()
    var latest = [String: (group: Int, last: Int)]()
    var visits = [String: Int]()
    for i in issues.indices {
      let item = issues[i]
      guard item.isEstimate else { continue }
      if let previous = latest[item.source] {
        let last = issues[previous.last]
        if (last.leg == item.leg && item.lower <= last.upper + 1e-6)
          || (last.leg + 1 == item.leg && item.lower == 0 && last.end == item.start)
        {
          groups[previous.group].append(i)
          if item.leg != last.leg || item.upper > last.upper {
            latest[item.source] = (previous.group, i)
          }
          continue
        }
      }
      latest[item.source] = (groups.count, i)
      groups.append([i])
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return groups.map { indices in
      let limit = indices.min { issues[$0].clearance!.remaining < issues[$1].clearance!.remaining }!
      let reading = issues[limit].clearance!
      let source = issues[limit].source
      visits[source, default: 0] += 1
      let parts = indices.map { i in
        let item = issues[i]
        return Contact(start: item.start, end: item.end, reading: item.clearance!)
      }
      let data = try? encoder.encode(Signature(width: width, parts: parts))
      let key = source + "/\(visits[source]!)/" + (data.map(digest) ?? UUID().uuidString)
      let legs = Set(indices.map { issues[$0].leg }).sorted().map(String.init).joined(
        separator: ", ")
      let time = issues[limit].entry.map { " · " + $0.chartTime } ?? " · Untimed"
      let name = reading.kind == .depth ? "Depth" : "Overhead"
      return ClearanceEncounter(
        indices: indices, limiting: limit, remaining: reading.remaining,
        title: "\(name) · Leg \(legs)\(time) · \(reading.remaining) m", key: key)
    }
  }

  private struct Signature: Encodable {
    let width: PassageWidth
    let parts: [Contact]
  }

  private struct Contact: Encodable {
    let start, end: Point
    let reading: ClearanceReading
  }

  public func bounds(for index: Int) -> Bounds {
    guard issues.indices.contains(index) else { return .basin }
    let parts = encounters.first { $0.indices.contains(index) }?.indices ?? [index]
    let points = parts.flatMap { i in
      Geodesic(issues[i].start, issues[i].end)?.vertices ?? [issues[i].start, issues[i].end]
    }
    return Bounds(
      west: points.map(\.lon).min()!, south: points.map(\.lat).min()!,
      east: points.map(\.lon).max()!, north: points.map(\.lat).max()!)
  }
}

struct ClearanceScan {
  let boat: TripBoat
  var estimates = Set<LegIssue>()
  var depths = [Span]()
  var gaps = [String: [Span]]()

  mutating func apply(
    _ feature: Feature, record: ClearanceRecord?, spans: [Span], radius: Double,
    leg: Int, point: (Double) -> Point, instant: (Double) -> Date?
  ) {
    guard let record else {
      if let reason = feature.clearanceGap { gaps[reason, default: []] += spans }
      return
    }
    let below = record.kind == .depth
    guard let draft = boat.value(below ? .loadedDraft : .airDraft) else {
      gaps[
        below
          ? "Boat limits unknown · Loaded draft missing"
          : "Boat limits unknown · Air draft missing", default: []] += spans
      return
    }
    let margin = boat.value(below ? .keelMargin : .overheadMargin)
    for span in spans {
      let a = span.lowerBound
      let b = span.upperBound
      let start = instant(a)
      let end = instant(b)
      var breaks = Set([a, b])
      if let start, let end, end > start {
        for change in record.adjustments.flatMap({ [$0.start, $0.end] })
        where start < change && change < end {
          breaks.insert(
            a + (b - a) * change.timeIntervalSince(start) / end.timeIntervalSince(start))
        }
      }
      let ordered = breaks.sorted()
      for (lo, hi) in zip(ordered, ordered.count == 1 ? ordered : Array(ordered.dropFirst())) {
        let water = record.adjustments.filter { adjustment in
          guard let date = instant((lo + hi) / 2) else { return false }
          return date >= adjustment.start && date < adjustment.end
        }
        func reading(_ adjustment: ClearanceAdjustment?) -> ClearanceReading {
          ClearanceReading(
            kind: record.kind, revision: record.revision, reference: record.reference,
            metres: record.metres, uncertainty: record.uncertainty, radius: radius, draft: draft,
            margin: margin,
            rise: adjustment?.rise, error: adjustment?.uncertainty, basis: adjustment?.revision)
        }
        let value = water.map(reading).min { $0.remaining < $1.remaining } ?? reading(nil)
        estimates.insert(
          LegIssue(
            leg: leg, start: point(lo), end: point(hi), lower: lo, upper: hi,
            fact: value.label, entry: instant(lo), exit: instant(hi), clearance: value,
            kind: .warning, source: "estimate/\(record.kind.rawValue)/\(record.id)"))
      }
    }
  }
}

extension LegCheck {
  public func estimate(at point: Point, in projection: ChartProjection) -> Int? {
    let box = projection.hitBox(at: point)
    return issues.indices.filter { issues[$0].isEstimate }.sorted {
      issues[$0].shortfall && !issues[$1].shortfall
    }.first { index in
      let item = issues[index]
      let line = Geodesic(item.start, item.end)?.vertices ?? [item.start, item.end]
      return zip(line, line.dropFirst()).contains { box.interval($0, $1) != nil }
    }
  }
}
