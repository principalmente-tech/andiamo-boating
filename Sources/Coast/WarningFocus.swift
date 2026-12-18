import Foundation

/// Restore the camera without undoing map downloads or reviving removed marks.
public struct WarningFocus: Sendable {
  private let center: Point
  private let span: Double
  private let selectedID: String?

  public init(_ chart: Snapshot) {
    center = chart.center
    span = chart.span
    selectedID = chart.selectedID
  }

  public func frame(_ bounds: Bounds, projection: ChartProjection, chart: inout Snapshot) {
    chart.selectedID = nil
    chart.center = bounds.center
    chart.span = projection.fit(bounds)
  }

  public func restore(_ chart: inout Snapshot) {
    chart.center = center
    chart.span = span
    chart.selectedID = selectedID
    if chart.selected == nil { chart.selectedID = nil }
  }
}

extension ChartProjection {
  private func enclosure(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> Bounds
  {
    let a = Bounds(point(x: left, y: bottom), point(x: right, y: top))
    let b = Bounds(point(x: left, y: top), point(x: right, y: bottom))
    return Bounds(
      west: min(a.west, b.west), south: min(a.south, b.south),
      east: max(a.east, b.east), north: max(a.north, b.north))
  }

  public var viewport: Bounds {
    enclosure(0, 0, width, height)
  }

  public func hitBox(at anchor: Point) -> Bounds {
    let x = x(anchor)
    let y = y(anchor)
    return enclosure(x - 22, y - 22, x + 22, y + 22)
  }
}

extension Notice {
  public var heading: String {
    switch kind {
    case .closure: "Closure"
    case .marine: "Severe marine weather"
    case .navigation: "Navigation notice"
    case .regional: "Regional weather"
    }
  }

  public func phase(at now: Date) -> String {
    if let endedAt, endedAt <= now {
      return (action == .cancel ? "Cancelled " : "Ended ") + endedAt.chartTime
    }
    return start > now ? "Upcoming" : "Now"
  }

  public func announcement(after old: Notice, from previous: Date, to now: Date) -> String? {
    guard issued != old.issued || phase(at: now) != old.phase(at: previous) else { return nil }
    return heading + " · " + phase(at: now)
  }
}

public struct ChartBulletin: Sendable {
  public let areaIDs: Set<UUID>
  public let summary: WarningSummary
  public let viewport: Bounds

  public init(board: WarningBoard, scope: Set<UUID>?, projection: ChartProjection) {
    let visible = projection.viewport
    viewport = visible
    let ids = scope ?? Set(board.areas.filter { $0.value.intersects(visible) }.keys)
    areaIDs = ids
    summary = board.summary(ids)
  }

  public var lead: String {
    if let first = summary.current.first { return first.heading }
    if !summary.uncertain.isEmpty { return "Location uncertain" }
    if let next = summary.upcoming.first { return "Upcoming · " + next.heading }
    return gap ?? "Warnings"
  }

  public var gap: String? {
    if summary.checks.isEmpty { return "Warnings unavailable" }
    if !summary.uncertain.isEmpty || summary.checks.contains(where: { $0.gap != nil }) {
      return "Coverage incomplete"
    }
    return nil
  }

  public var count: String {
    "\(summary.current.count) now · \(summary.upcoming.count) upcoming"
  }
  public var detail: String {
    var parts = [count]
    if !summary.uncertain.isEmpty { parts.append("Location uncertain") }
    if !summary.regional.isEmpty { parts.append("Regional · \(summary.regional.count)") }
    return parts.joined(separator: " · ")
  }

  public var caption: String {
    [lead, detail, gap].compactMap { $0 }.joined(separator: ", ")
  }
  public func matches(_ box: Bounds) -> [Notice] {
    (summary.current + summary.upcoming).filter { $0.intersects(box) }
  }
}

extension WarningBoard {
  /// Wake the local inspector at a known transition even between queue updates.
  public var nextBoundary: Date? {
    var next: Date?
    func consider(_ date: Date?) {
      if let date, date > now, date < next ?? .distantFuture { next = date }
    }
    consider(pendingRevision)
    for item in Array(incidents.values) + mandatory {
      consider(item.start)
      consider(item.endedAt)
      consider(item.retainUntil)
    }
    for check in checks {
      consider(check.until)
      consider(check.successful.map { $0 + 1200 })
    }
    return next
  }
}
