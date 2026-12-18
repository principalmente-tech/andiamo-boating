import Foundation

public struct LegIssue: Sendable, Codable, Hashable {
  public enum Kind: String, Sendable, Codable {
    case stop = "Blocked"
    case gap = "Missing detail"
    case warning = "Unchecked"
  }
  public let leg: Int
  public let start, end: Point
  public let lower, upper: Double
  var fact: String
  public var reason: String { fact + (separation ?? "") }
  public fileprivate(set) var entry, exit: Date?
  var clearance: ClearanceReading?
  var separation: String?
  fileprivate var reviewFact: Self {
    var value = self
    value.entry = nil
    value.exit = nil
    value.separation = nil
    return value
  }

  private enum CodingKeys: String, CodingKey {
    case leg, start, end, lower, upper
    case fact = "reason"
    case source, kind, entry, exit, separation, clearance
  }

  public let kind: Kind
  public let source: String
  public var blocking: Bool { kind != .warning }
}

private struct Contribution: Sendable, Codable, Hashable {
  let leg: Int
  let span: Span
  let source: String
  let revisions: [String]
}

public struct LegCheck: Sendable, Codable, Hashable {
  public let path: [Point]
  public let width: PassageWidth
  public private(set) var issues = [LegIssue]()
  public private(set) var unplaced = [String]()
  fileprivate var evidence = [Contribution]()
  fileprivate var stalePeriods: Set<Date>?
  mutating func remaining(leg: Int, metres: Double) {
    issues.removeAll { $0.leg < leg || ($0.leg == leg && $0.upper < metres) }
  }

  public var areaIDs: Set<UUID> { Set(evidence.compactMap { UUID(uuidString: $0.source) }) }
  public var staleDetail: Bool { stalePeriods?.isEmpty == false }
  public var canReview: Bool { path.count >= 2 && !issues.contains(where: \.blocking) }

  // A different edition can carry exactly the same facts along this
  // path. Keep provenance for audit without expiring such a review.
  public func equivalent(to other: LegCheck) -> Bool {
    path == other.path && width == other.width && unplaced == other.unplaced
      && stalePeriods == other.stalePeriods
      && issues.map(\.reviewFact) == other.issues.map(\.reviewFact)
  }

  public func sameEvidence(as other: LegCheck) -> Bool {
    equivalent(to: other) && Set(evidence) == Set(other.evidence)
  }

  public init(
    path: [Point], areas: [SavedArea], notices: [Notice], now: Date,
    width: PassageWidth = PassageWidth(), departure: Date? = nil, knots: Double? = nil,
    offsetMetres: Double = 0, checks: [WarningCheck] = [], boat: TripBoat = TripBoat()
  ) throws {
    try self.init(
      path: path,
      context: LegContext(areas: areas, notices: notices, now: now, width: width, boat: boat),
      departure: departure, knots: knots, offsetMetres: offsetMetres, checks: checks)
  }

  init(
    path: [Point], context: LegContext, departure: Date? = nil, knots: Double? = nil,
    offsetMetres: Double = 0, checks: [WarningCheck] = []
  ) throws {
    try Task.checkCancellation()
    self.path = path
    width = context.width
    var traveled = offsetMetres
    let active = context.notices
    unplaced = active.filter { $0.shapes.isEmpty }.map { $0.title + " · " + $0.credit }.sorted()
    for (i, pair) in zip(path, path.dropFirst()).enumerated() {
      try Task.checkCancellation()
      guard let leg = Geodesic(pair.0, pair.1) else {
        issues.append(
          LegIssue(
            leg: i + 1, start: pair.0, end: pair.1, lower: 0, upper: 0,
            fact: "Choose two different points", kind: .gap, source: "invalid"))
        continue
      }
      var scan = LegScan(
        number: i + 1, geometry: LegGeometry(leg), cuts: LegCuts(leg, boxes: context.edges),
        width: width, offset: traveled, departure: departure, knots: knots,
        vertical: ClearanceScan(boat: context.boat))
      traveled += leg.meters
      let missing = scan.cuts.spans { p in !context.footprints.contains { $0.contains(p) } }
      let exposed = try scan.geometry.boundary(context.gaps, radius: width.radius)
      scan.record(missing + exposed, .gap, "Missing detail · Download or edit", source: "coverage")
      for (index, patch) in context.patches.enumerated() {
        try scan.apply(patch, layer: context.layers[index])
      }
      var cursor = 0.0
      var unchecked = [Span]()
      for span in union(scan.vertical.depths) {
        if span.lowerBound > cursor { unchecked.append(cursor...span.lowerBound) }
        cursor = span.upperBound
      }
      if cursor < leg.meters { unchecked.append(cursor...leg.meters) }
      let missingBoat = context.boat.value(.loadedDraft) == nil
      scan.record(
        unchecked, .warning,
        missingBoat ? "Depth unchecked · Boat limits unknown" : "Depth unchecked",
        source: "unchecked/depth")
      for (reason, spans) in scan.vertical.gaps {
        scan.record(spans, .warning, reason, source: "unchecked/" + reason)
      }
      var limits = "Notice coverage incomplete"
      if width.beam == nil { limits += " · Width unchecked" }
      if scan.unknownAccuracy { limits += " · Position accuracy unknown" }
      scan.record([0...leg.meters], .warning, limits, source: "limits")
      for check in checks where check.family == .navigation {
        let portions = LegCuts(leg, boxes: [check.bounds]).spans(check.bounds.contains)
        for span in portions {
          var facts = [String]()
          if let gap = check.gap { facts.append(gap.rawValue) }
          if let entry = scan.instant(span.lowerBound), let exit = scan.instant(span.upperBound),
            entry < (check.issued ?? .distantFuture) || exit >= (check.until ?? .distantPast)
          {
            facts.append("Crossing dates unchecked")
          }
          if !facts.isEmpty {
            scan.record(
              [span], .warning, "Navigation notices · " + facts.joined(separator: " · "),
              source: "navigation-check")
          }
        }
      }
      for notice in active where !notice.shapes.isEmpty { try scan.apply(notice) }
      // A point at a turn belongs to both closed segments. Keep it once,
      // while retaining later visits and each side of an extended contact.
      let contacts = scan.ordered.filter { item in
        guard item.lower == 0, item.upper == 0 else { return true }
        return !issues.reversed().prefix { $0.leg == i }.contains {
          $0.lower == $0.upper && $0.end == item.start && $0.source == item.source
            && $0.fact == item.fact && $0.kind == item.kind
        }
      }
      issues += contacts
      for source in scan.evidence {
        guard let id = UUID(uuidString: source.source), let period = context.stalePeriods[id] else {
          continue
        }
        if stalePeriods == nil { stalePeriods = [] }
        stalePeriods?.insert(period)
      }
      evidence += scan.evidence
    }
    try Task.checkCancellation()
  }
}

private struct Finding: Hashable {
  let kind: LegIssue.Kind
  let reason, source: String
  let schedule: CrossingWindow?
}

private struct LegScan {
  let number: Int
  let geometry: LegGeometry
  let cuts: LegCuts
  let width: PassageWidth
  let offset: Double
  let departure: Date?
  let knots: Double?
  var vertical: ClearanceScan
  var unknownAccuracy = false

  func instant(_ metres: Double) -> Date? {
    guard let departure, let knots, knots.isFinite, knots > 0 else { return nil }
    let date = departure + (offset + metres) / 1852 / knots * 3600
    guard date >= .distantPast, date <= .distantFuture else { return nil }
    return date
  }

  var findings = [Finding: [Span]]()
  var evidence = [Contribution]()

  mutating func record(
    _ spans: [Span], _ kind: LegIssue.Kind, _ reason: String, source: String,
    schedule: CrossingWindow? = nil
  ) {
    guard !spans.isEmpty else { return }
    let suffix =
      kind != .warning && width.radius > 0 ? " · Checking \(width.radius) m each side" : ""
    let finding = Finding(kind: kind, reason: reason + suffix, source: source, schedule: schedule)
    findings[finding, default: []] += spans
  }

  var ordered: [LegIssue] {
    var result = Array(vertical.estimates)
    for (finding, spans) in findings {
      for span in union(spans) {
        let entry = instant(span.lowerBound)
        let exit = instant(span.upperBound)
        let gap = finding.schedule?.separation(entry: entry, exit: exit)
        result.append(
          LegIssue(
            leg: number, start: cuts.point(span.lowerBound), end: cuts.point(span.upperBound),
            lower: span.lowerBound, upper: span.upperBound,
            fact: finding.reason + (gap == nil ? "" : " · Outside published interval"),
            entry: entry, exit: exit, separation: gap,
            kind: gap == nil ? finding.kind : .warning, source: finding.source))
      }
    }
    return result.sorted {
      if $0.lower == $1.lower && $0.source == $1.source && $0.upper == $1.upper,
        $0.reason == $1.reason, let a = $0.clearance, let b = $1.clearance
      {
        return (a.revision, a.basis ?? "", a.radius) < (b.revision, b.basis ?? "", b.radius)
      }
      return ($0.lower, $0.kind.rawValue, $0.upper, $0.source, $0.reason) < (
        $1.lower, $1.kind.rawValue, $1.upper, $1.source, $1.reason
      )
    }
  }

  mutating func apply(_ patch: EvidencePatch, layer: LegLayer) throws {
    try Task.checkCancellation()
    let accuracy = layer.accuracy ?? 0
    let center = cuts.spans(layer.footprint.contains)
    func expanded(_ radius: Double) throws -> [Span] {
      guard radius > 0 else { return center }
      if center.count == 1, center[0] == 0...geometry.leg.meters { return center }
      return try union(center + geometry.boundary(layer.edges, radius: radius))
    }
    let spans = try expanded(layer.shoreRadius)
    func clipped(_ intervals: [Span], to limit: [Span]) -> [Span] {
      intervals.flatMap { interval in
        limit.compactMap { $0.overlaps(interval) ? interval.clamped(to: $0) : nil }
      }
    }
    if !spans.isEmpty {
      if layer.accuracy == nil { unknownAccuracy = true }
      for span in spans {
        evidence.append(
          Contribution(
            leg: number, span: span, source: patch.id.uuidString, revisions: patch.revisions))
      }
      let land = try geometry.land(
        layer.coasts, within: spans, accuracy: accuracy, clearance: width.radius)
      record(clipped(land, to: spans), .stop, "Land or coastline", source: "shore")
    }
    for feature in layer.vertical {
      let radius = width.radius + max(accuracy, feature.uncertaintyMetres)
      guard let box = feature.footprint, geometry.nearby(box, radius: radius) else { continue }
      var hits = clipped(try geometry.intersections(feature, radius: radius), to: center)
      if let validity = layer.validity, let record = feature.clearance {
        let label =
          (record.kind == .depth ? "Depth" : "Overhead")
          + " unchecked · Crossing outside chart validity"
        var supported = [Span]()
        for hit in hits {
          let a = hit.lowerBound
          let b = hit.upperBound
          guard let start = instant(a), let end = instant(b) else {
            supported.append(hit)
            continue
          }
          if end < validity.lowerBound || start >= validity.upperBound {
            vertical.gaps[label, default: []].append(hit)
            continue
          }
          func position(_ date: Date) -> Double {
            a + (b - a) * date.timeIntervalSince(start) / end.timeIntervalSince(start)
          }
          let lo = start < validity.lowerBound ? position(validity.lowerBound) : a
          let hi = end >= validity.upperBound ? position(validity.upperBound) : b
          if lo > a { vertical.gaps[label, default: []].append(a...lo) }
          if end >= validity.upperBound { vertical.gaps[label, default: []].append(hi...b) }
          supported.append(lo...hi)
        }
        hits = supported
      }
      guard !hits.isEmpty else { continue }
      if feature.clearance?.kind == .depth {
        // Any touch can reveal a shortfall. Only a fully covered footprint
        // can remove a gap, including along the banks of an interior ring.
        if radius == 0 {
          vertical.depths += hits
        } else {
          let edges = try geometry.boundary(feature.paths + layer.edges, radius: radius)
          for span in hits {
            var start = span.lowerBound
            for edge in edges where edge.overlaps(span) {
              if start < edge.lowerBound { vertical.depths.append(start...edge.lowerBound) }
              start = max(start, edge.upperBound)
            }
            if start < span.upperBound { vertical.depths.append(start...span.upperBound) }
          }
        }
      }
      let clock = instant
      vertical.apply(
        feature, record: feature.clearance, spans: hits, radius: radius, leg: number,
        point: cuts.point,
        instant: clock)
    }
    for (radius, barriers) in layer.groups {
      let limit = radius == layer.shoreRadius ? spans : try expanded(radius)
      if limit.isEmpty { continue }
      for barrier in barriers {
        try Task.checkCancellation()
        guard geometry.nearby(barrier.extent, radius: radius) else { continue }
        let feature = barrier.feature
        let intervals = clipped(try geometry.intersections(feature, radius: radius), to: limit)
        guard !intervals.isEmpty else { continue }
        let blocked = feature.solid || feature.prohibited
        var reason = feature.kind.replacingOccurrences(of: "_", with: " ").capitalized
        if let name = feature.name { reason += " · " + name }
        if feature.prohibited || feature.uncertaintyMetres > 0 {
          reason += " · " + feature.chartFacts.joined(separator: " · ")
        }
        if accuracy > feature.uncertaintyMetres {
          reason += " · Chart position uncertainty \(accuracy) m"
        }
        if patch.supplemental && patch.conflict { reason += " · Chart editions disagree" }
        let schedule = barrier.schedule
        if feature.prohibited && schedule == nil { reason += " · Hours unresolved" }
        record(
          intervals, blocked ? .stop : .warning, reason, source: feature.id, schedule: schedule)
      }
    }
  }

  mutating func apply(_ notice: Notice) throws {
    try Task.checkCancellation()
    var hits = [Span]()
    for shape in notice.shapes {
      let parts: [Int]
      var paths = shape.paths
      switch shape {
      case .point, .line: parts = [0]
      case .polygon(let rings):
        parts = [rings.count]
        for i in paths.indices {
          if let first = paths[i].first, first != paths[i].last { paths[i].append(first) }
        }
      }
      let object = Feature(id: notice.id, kind: "notice", paths: paths, parts: parts)
      hits += try geometry.intersections(object, radius: width.radius)
    }
    guard !hits.isEmpty else { return }
    let closure = notice.kind == .closure
    var label = closure ? "Navigation prohibited" : "Navigation notice"
    func reading(_ date: Date) -> String {
      let offset = date.timeIntervalSince1970
      let seconds = offset - floor(offset / 60) * 60
      return date.chartTime + (seconds == 0 ? "" : String(format: " + %g s", seconds))
    }
    label +=
      " · " + notice.title + " · " + reading(notice.start) + " – "
      + (notice.end.map(reading) ?? "End unknown")
    label +=
      " · " + notice.identifier + " · " + notice.wording + " · " + notice.scope + " · "
      + notice.credit
    if notice.review { label += " · Review uncertain report" }
    record(
      hits, closure ? .stop : .warning, label, source: notice.id,
      schedule: CrossingWindow(start: notice.start, end: notice.end))
    for span in union(hits) {
      evidence.append(
        Contribution(
          leg: number, span: span, source: digest(Data(notice.id.utf8)),
          revisions: [
            digest(Data(notice.identifier.utf8)), String(notice.issued.timeIntervalSince1970),
          ]))
    }
  }
}

// Retain stretch provenance and a comparison digest. The warning ledger
// alone owns the descriptions, credits and retention dates of notices.
struct ReviewProof: Codable, Sendable {
  let path: [Point]
  private let allowance: PassageWidth?
  var width: PassageWidth { allowance ?? PassageWidth() }
  private let contributions: [Contribution]
  let decisions: Set<String>?
  let estimates: [LegIssue]?
  private let facts: String
  private let renewed: Set<Date>?
  private struct ReviewedSpan: Codable, Sendable {
    let upper: Double
    let hash: String
  }
  private let spans: [Int: [ReviewedSpan]]?
  private let legFacts: [Int: String]?

  init(_ check: LegCheck) throws {
    guard check.canReview else { throw PlotError.invalid }
    decisions = Set(check.conflicts.map(\.key))
    estimates = check.issues.filter(\.isEstimate)
    path = check.path
    allowance = check.width
    contributions = check.evidence
    renewed = check.stalePeriods
    facts = try Self.fingerprint(check)
    legFacts = try Self.factsByLeg(check)
    spans = try Dictionary(grouping: check.issues, by: \.leg).mapValues { items in
      try items.map {
        ReviewedSpan(upper: $0.upper, hash: try Self.fingerprint([$0], unplaced: check.unplaced))
      }
    }
  }

  private static func fingerprint(_ check: LegCheck) throws -> String {
    try fingerprint(check.issues, unplaced: check.unplaced)
  }

  private static func factsByLeg(_ check: LegCheck) throws -> [Int: String] {
    try Dictionary(grouping: check.issues, by: \.leg).mapValues {
      try fingerprint($0, unplaced: check.unplaced)
    }
  }

  func changedLegs(
    _ check: LegCheck, context: LegContext, progress: (leg: Int, metres: Double)? = nil
  ) throws -> Set<Int> {
    guard path == check.path, width == check.width else {
      return Set(check.path.indices.dropFirst())
    }
    var changed: Set<Int>
    if let legFacts {
      changed = Set(
        try Self.factsByLeg(check).compactMap { legFacts[$0.key] == $0.value ? nil : $0.key })
    } else {
      // Older proofs store only the aggregate digest. Localise future changes after renewal.
      changed = try Self.fingerprint(check) == facts ? [] : Set(check.path.indices.dropFirst())
    }
    if let progress, let old = spans?[progress.leg] {
      let expected = old.filter { $0.upper >= progress.metres }.map(\.hash)
      let remaining = try check.issues.filter { $0.leg == progress.leg }.map {
        try Self.fingerprint([$0], unplaced: check.unplaced)
      }
      if remaining == expected { changed.remove(progress.leg) }
    }
    return changed.union(
      check.evidence.compactMap {
        guard let id = UUID(uuidString: $0.source), let period = context.stalePeriods[id],
          renewed?.contains(period) != true
        else { return nil }
        return $0.leg
      })
  }

  private static func fingerprint(_ issues: [LegIssue], unplaced: [String]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // Positive comparisons may change with a margin edit. A changed
    // conflict still has to match its full decision key below.
    let facts = issues.map { issue -> LegIssue in
      var value = issue.reviewFact
      if var reading = value.clearance, reading.remaining > 0 {
        reading.margin = nil
        value.clearance = reading
        value.fact = reading.label
      }
      return value
    }
    var payload = try encoder.encode(facts)
    if !unplaced.isEmpty { payload += try encoder.encode(unplaced) }
    return digest(payload)
  }

  func equivalent(to check: LegCheck) -> Bool {
    path == check.path && check.width == width && check.canReview
      && Set(check.conflicts.map(\.key)) == (decisions ?? [])
      // A fresh check needs no renewal, even if this proof was signed while stale.
      && (check.stalePeriods ?? []).isSubset(of: renewed ?? [])
      && (try? Self.fingerprint(check)) == facts
  }
}
