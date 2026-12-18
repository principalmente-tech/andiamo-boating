import Foundation

public struct WarningCheck: Codable, Sendable {
  public internal(set) var area: UUID
  public let family: WarningFamily
  public let bounds: Bounds
  public internal(set) var window: RequestWindow
  public internal(set) var gap: WarningGap?
  public internal(set) var attempted, successful, issued, until: Date?
  public internal(set) var downloaded: Date?
  public internal(set) var overdue: Bool?
  var empty = false
  var reportedEmpty = false
  public var status: String {
    if let gap {
      if gap == .missing && attempted == nil { return "Warnings unavailable · Never checked" }
      let state =
        gap == .limited || gap == .offline
        ? "Check deferred" : (successful == nil ? "Warnings unavailable" : "Coverage incomplete")
      return state + (overdue == true && gap != .stale ? " · Check overdue" : "") + " · "
        + gap.rawValue
    }
    return empty ? "No notices reported for this area" : "Notices reported"
  }
}
public struct WarningSummary: Sendable {
  public let current, upcoming, uncertain, regional, ordered: [Notice]
  public let checks: [WarningCheck]
}
public struct WarningBoard: Sendable {
  public internal(set) var areas = [UUID: Bounds]()
  public internal(set) var refreshing = Set<UUID>()
  public internal(set) var now = Date()
  // The rolling request window advances on every tick even without new evidence.
  public func sameNavigation(as other: WarningBoard) -> Bool {
    passageNotices == other.passageNotices
      && navigationChecks.elementsEqual(other.navigationChecks) {
        $0.area == $1.area && $0.bounds == $1.bounds && $0.gap == $1.gap && $0.issued == $1.issued
          && $0.until == $1.until && $0.successful == $1.successful
      }
  }
  public var navigationChecks: [WarningCheck] { checks.filter { $0.family == .navigation } }
  /// An untimed passage may cross incidents outside any saved area or forecast window.
  public var passageNotices: [Notice] {
    let live = ((projected ?? Array(incidents.values)) + mandatory).filter {
      $0.action != .cancel && ($0.end ?? .distantFuture) > now
    }
    return live.sorted { ($0.id, $0.issued) < ($1.id, $1.issued) }
  }
  var mandatory = [Notice]()
  fileprivate var projected: [Notice]?
  var pendingRevision: Date?
  fileprivate var source: WarningLog?
  fileprivate var relevant: @Sendable (Notice, Bounds) -> Bool = { _, _ in true }

  /// Advance a detached snapshot between downloads, rebuilding only on local boundaries.
  public func advanced(to time: Date) -> Self {
    var result = self
    result.now = time
    guard time != now else { return result }
    if var log = source, time < now || nextBoundary.map({ $0 <= time }) == true {
      log.purge(at: time, online: true, permitted: { _ in true })
      let windows = Dictionary(checks.map { ($0.area, $0.window) }, uniquingKeysWith: { a, _ in a })
      result = log.board(areas, windows: windows, now: time, relevant: relevant)
      result.refreshing = refreshing
    }
    result.mandatory = mandatory.filter { ($0.retainUntil ?? .distantFuture) > time }
    return result
  }
  var incidents = [String: Notice]()
  var membership = [UUID: Set<String>]()
  var checks = [WarningCheck]()
  public init() {}
  public func notice(_ id: String) -> Notice? { incidents[id] }
  public func summary(_ ids: Set<UUID>) -> WarningSummary {
    let items = ids.reduce(into: Set<String>()) { $0.formUnion(membership[$1] ?? []) }.compactMap {
      incidents[$0]
    }.sorted {
      func priority(_ n: Notice) -> Int {
        if n.kind == .regional { return 5 }
        if n.shapes.isEmpty { return 2 }
        if n.start > now { return 4 }
        switch n.kind {
        case .closure: return 0
        case .marine: return 1
        default: return 3
        }
      }
      return (priority($0), $0.start, $0.id) < (priority($1), $1.start, $1.id)
    }
    let marine = items.filter { $0.kind != .regional }
    let mapped = marine.filter { !$0.shapes.isEmpty }
    return WarningSummary(
      current: mapped.filter { $0.start <= now }, upcoming: mapped.filter { $0.start > now },
      uncertain: marine.filter { $0.shapes.isEmpty },
      regional: items.filter { $0.kind == .regional }, ordered: items,
      checks: checks.filter { ids.contains($0.area) })
  }
}

struct WarningLog: Codable, Sendable {
  var version = 1
  var events = [Notice]()
  var checks = [WarningCheck]()
  var retry = [WarningFamily: Date]()
  var compromised = false

  mutating func apply(
    _ result: Bulletin, family: WarningFamily, area: UUID, bounds: Bounds, at time: Date,
    downloaded: Date? = nil
  ) {
    let matches: (WarningCheck) -> Bool = {
      $0.area == area && $0.family == family && $0.bounds == bounds
    }
    var check =
      checks.first(where: matches)
      ?? WarningCheck(area: area, family: family, bounds: bounds, window: RequestWindow(time))
    guard time >= check.attempted ?? .distantPast else { return }
    check.attempted = time
    check.gap = result.gap
    if result.gap == nil || result.gap == .incomplete {
      if let old = check.issued, let new = result.issued, new < old {
        check.gap = .stale
      } else if (result.issued ?? time) > time {
        check.gap = .invalid
      } else if let until = result.until, until <= time {
        check.gap = .expired
      } else {
        if result.gap == nil
          && (result.completeBounds != bounds || result.until == nil
            || (result.issued ?? .distantFuture) > time)
        {
          check.gap = .incomplete
        }
        if check.gap == nil || !result.notices.isEmpty || check.successful == nil {
          check.downloaded = downloaded ?? time
          check.successful = time
          check.issued = result.issued ?? check.issued
          check.until = result.until
          check.reportedEmpty = result.notices.isEmpty
        }
        if check.gap == nil, result.superseding != nil {
          supersede(result, family: family, downloaded: downloaded ?? time)
        }
        var seen = Set(
          events.map { message in
            var copy = message
            copy.downloaded = message.issued
            return copy
          })
        for var message in result.notices where message.family == family && message.issued <= time {
          if seen.insert(message).inserted {
            message.downloaded = downloaded ?? time
            events.append(message)
          }
        }
      }
    }
    checks.removeAll(where: matches)
    checks.append(check)
  }

  // Persist a terminal event, so an overlapping download of an old issue
  // cannot undo documented supersession. Neither enabled feed asserts this.
  private mutating func supersede(_ result: Bulletin, family: WarningFamily, downloaded: Date) {
    guard let scope = result.superseding, let issued = result.issued,
      let until = result.until, let bounds = result.completeBounds,
      result.notices.allSatisfy({
        $0.family == family && $0.authority == scope.authority && $0.series == scope.series
          && !$0.review && $0.issued <= issued
      })
    else { return }
    let retained = Set(result.notices.flatMap { [$0.identifier] + $0.references })
    for prior in resolve(at: issued).values {
      guard prior.authority == scope.authority, prior.series == scope.series,
        prior.family == family, prior.action != .cancel, !prior.review, prior.issued < issued,
        !retained.contains(prior.identifier), !prior.shapes.isEmpty,
        let expiry = prior.end, expiry > issued, expiry <= until,
        prior.shapes.flatMap(\.paths).joined().allSatisfy(bounds.contains)
      else { continue }
      var end = Notice(
        authority: prior.authority, series: prior.series, identifier: prior.identifier,
        issued: issued, start: issued, end: nil, kind: prior.kind, title: "Superseded",
        wording: "", scope: "Complete replacement bulletin", credit: prior.credit,
        action: .cancel, references: [prior.identifier], retainUntil: prior.retainUntil)
      end.downloaded = downloaded
      events.append(end)
    }
  }

  // Rebuild from immutable messages in issue order. A new map or a late packet
  // cannot move the head of an incident behind its cancellation.
  func resolve(at time: Date) -> [String: Notice] {
    var heads = [String: Notice]()
    var aliases = [String: String]()
    var disputed = Set<String>()
    // Process a tied cancellation last so it cannot erase the conflicting issue.
    for var item in events.sorted(by: {
      ($0.issued, $0.action == .cancel ? 1 : 0, $0.identifier)
        < ($1.issued, $1.action == .cancel ? 1 : 0, $1.identifier)
    })
    where item.issued <= time {
      let key = item.key(item.identifier)
      let refs = Set(item.references.map(item.key))
      let roots = Set(refs.map { aliases[$0] ?? $0 })
      if roots.count > 1 || (item.action != .issue && roots.isEmpty)
        || (item.action == .cancel && item.review)
      {
        disputed.formUnion(roots.union([key]))
        if item.action == .cancel { continue }
        item.review = true
      }
      let root = roots.count == 1 ? roots.first! : aliases[key] ?? key
      if let existing = aliases[key], existing != root {
        disputed.formUnion([existing, root])
        continue
      }
      aliases[key] = root
      item.root = root
      if item.action != .issue && item.start > time
        && (heads[root] != nil || item.action == .cancel)
      {
        continue
      }
      if let old = heads[root] {
        if old.action == .cancel { continue }
        if item.action == .update && (item.review || refs.isEmpty)
          || (item.review && item.shapes.isEmpty && !old.shapes.isEmpty)
        {
          disputed.insert(root)
          continue
        }
        // A repeated base message has no authority to shorten or relocate
        // an existing restriction. Only an explicit revision can do so.
        if item.action == .issue && old.kind == .closure
          && (item.shapes != old.shapes || item.start > old.start
            || (item.end ?? .distantFuture) < (old.end ?? .distantFuture))
        {
          disputed.insert(root)
          continue
        }
        if old.issued == item.issued {
          if old.action != item.action || old.kind != item.kind || old.end != item.end
            || old.shapes != item.shapes
          {
            disputed.insert(root)
          }
          if item.kind != .closure || old.kind == .closure || item.action == .cancel { continue }
        }
        // A cancellation effective before a scheduled update references the
        // previous head. The scheduled update cannot revive that incident.
        let endedEarlier =
          item.action == .cancel && old.action == .update && old.start > item.start
          && old.references.contains(where: { refs.contains(item.key($0)) })
        if !refs.isEmpty && !refs.contains(item.key(old.identifier)) && !endedEarlier {
          disputed.insert(root)
          continue
        }
        if old.kind == .closure && item.kind != .closure && item.action != .cancel {
          disputed.insert(root)
          continue
        }
        if item.action != .cancel && item.start > time && old.start <= time { continue }
        if item.action != .issue && !refs.isEmpty { disputed.remove(root) }
      }
      heads[root] = item
    }
    for key in disputed { heads[key]?.review = true }
    return heads
  }

  // Replay only already available messages at published changes. Effective
  // times can differ from issue order. Let the ledger resolve references,
  // ties and disputed updates at each boundary exactly as for live alerts.
  private func projected(from heads: [String: Notice], at now: Date, changes: Set<Date>) -> [Notice]
  {
    var available = WarningLog()
    available.events = events.filter { $0.issued <= now }
    var previous = heads
    // A scheduled update can change which reference the ledger sees as
    // latest, but cannot revive a cancellation already in force.
    var cancelled = Set(heads.values.filter { $0.action == .cancel }.map(\.id))
    var timeline = [Notice]()
    for boundary in changes.sorted() {
      let next = available.resolve(at: boundary).filter { !cancelled.contains($0.key) }
      cancelled.formUnion(next.values.filter { $0.action == .cancel }.map(\.id))
      for (id, var item) in previous where item.action != .cancel {
        guard let replacement = next[id],
          replacement.identifier != item.identifier || replacement.issued != item.issued
            || replacement.action != item.action
        else { continue }
        if (item.end ?? .distantFuture) > boundary {
          item.end = boundary
          let action = replacement.action == .cancel ? "Cancelled" : "Revised"
          item.scope +=
            " · " + action + " by " + replacement.identifier + " · " + replacement.credit
        }
        if (item.end ?? .distantFuture) > item.start { timeline.append(item) }
      }
      previous = next
    }
    return timeline + Array(previous.values)
  }

  func board(
    _ areas: [UUID: Bounds], windows: [UUID: RequestWindow], now: Date,
    relevant: @escaping @Sendable (Notice, Bounds) -> Bool = { _, _ in true }
  ) -> WarningBoard {
    var board = WarningBoard()
    board.now = now
    board.areas = areas
    board.source = self
    board.relevant = relevant
    board.incidents = resolve(at: now)
    let changes = Set(
      events.lazy.filter { $0.issued <= now && $0.start > now && $0.action != .issue }.map(\.start))
    board.pendingRevision = (Array(changes) + events.compactMap(\.retainUntil).filter { $0 > now })
      .min()
    if !changes.isEmpty {
      board.projected = projected(from: board.incidents, at: now, changes: changes)
    }
    for id in areas.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
      guard let bounds = areas[id] else { continue }
      let window = (windows[id] ?? RequestWindow(now)).fresh(now)
      let applicable = board.incidents.values.filter { n in
        guard n.action != .cancel, (n.end ?? .distantFuture) > now,
          n.start <= now || (n.start < window.end && (n.end ?? .distantFuture) > window.start)
        else { return false }
        return n.shapes.isEmpty || n.kind == .regional ? relevant(n, bounds) : n.intersects(bounds)
      }
      board.membership[id] = Set(applicable.map(\.id))
      for family in WarningFamily.allCases {
        var check =
          checks.first { $0.area == id && $0.family == family && $0.bounds == bounds }
          ?? WarningCheck(area: id, family: family, bounds: bounds, window: window, gap: .missing)
        check.window = window
        let items = applicable.filter { $0.family == family }
        check.empty = items.isEmpty
        if compromised {
          check.gap = .storage
        } else if let date = check.successful, check.gap == nil || check.gap == .incomplete {
          if let until = check.until, now >= until {
            check.gap = .expired
          } else if check.gap == nil && (now.timeIntervalSince(date) >= 1200 || date > now) {
            check.gap = .stale
          } else if check.gap == nil {
            if items.isEmpty && !check.reportedEmpty {
              check.gap = .incomplete
            } else if (check.until ?? .distantPast) < window.end
              || (check.issued ?? .distantFuture) > min(now, window.start)
            {
              check.gap = .horizon
            } else if items.contains(where: {
              $0.review || $0.shapes.isEmpty || $0.kind == .regional
            }) {
              check.gap = .review
            }
          }
        }
        check.overdue = check.successful.map { $0 > now || now.timeIntervalSince($0) >= 1200 }
        board.checks.append(check)
      }
    }
    return board
  }
}

extension WarningBoard {
  public static func busy(at center: Point, now: Date) -> Self {
    let id = UUID()
    let b = Bounds(
      Point(center.lon - 0.05, center.lat - 0.05), Point(center.lon + 0.05, center.lat + 0.05))
    var log = WarningLog()
    let titles = [
      "Harbor entrance closed", "Survey vessel", "Cable works", "Diving operations",
      "Drifting debris", "Severe wind",
    ]
    for (index, title) in titles.enumerated() {
      let p = Point(center.lon + [0, 0.001, 0.004, 0.038, 0, 0][index], center.lat)
      let kind: NoticeKind = index == 0 ? .closure : index == 5 ? .regional : .navigation
      let notice = Notice(
        authority: "Training harbor", series: "Exercise", identifier: String(index),
        issued: now - 300, start: (1...3).contains(index) ? now + Double(index) * 3600 : now - 120,
        end: now + 86400, kind: kind, title: title,
        wording: index == 0 ? "Navigation prohibited at the harbor entrance." : title,
        scope: index == 5 ? "Coastal district" : "Harbor approaches", credit: "Exercise",
        shapes: index >= 4 ? [] : [.point(p)])
      log.apply(
        Bulletin(notices: [notice], issued: now - 300, until: now + 86400), family: notice.family,
        area: id, bounds: b, at: now - 60)
    }
    return log.board([id: b], windows: [:], now: now)
  }
}
