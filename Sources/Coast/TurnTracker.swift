import Foundation

public enum TurnDecision: Sendable { case hold, advance, ambiguous, passed }

/// Ephemeral evidence for one turn. The trip owns the durable leg index.
/// Drop these observations on any break in route checks or monitoring.
public struct TurnTracker: Sendable {
  private var previous: TripFix?
  private var approach, entry, onward: TripFix?
  private var index: Int?

  public init() {}

  private static func segment(_ path: [Point], _ leg: Int) -> Geodesic? {
    guard leg >= 0, leg < path.count - 1 else { return nil }
    return Geodesic(path[leg], path[leg + 1])
  }

  static func overlaps(_ path: [Point], except leg: Int, fix: TripFix) -> Bool {
    guard let selected = segment(path, leg) else { return true }
    // The true position could be farther from this segment by one error
    // radius and closer to a competing segment by another.
    let limit = selected.project(fix.point).finiteDistance + 2 * fix.error + 0.00001
    for i in path.indices.dropLast() where i != leg {
      guard let segment = segment(path, i) else { return true }
      // Reject remote segments by the triangle inequality before running
      // a full finite projection near intersecting or reciprocal tracks.
      if let start = Geodesic(segment.start, fix.point),
        start.meters > segment.meters + limit
      {
        continue
      }
      if segment.project(fix.point).finiteDistance <= limit { return true }
    }
    return false
  }

  public static func matches(path: [Point], fix: TripFix, moving: Bool = false) -> Bool {
    guard let leg = segment(path, 0), fix.reliable(at: fix.time, precise: true) else {
      return false
    }
    if !moving && fix.point != leg.start {
      guard let distance = Geodesic(leg.start, fix.point), distance.meters <= fix.error else {
        return false
      }
    }
    let offset = leg.project(fix.point)
    return offset.finiteDistance <= fix.error + 0.00001 && offset.along + fix.error < leg.meters
      && !overlaps(path, except: 0, fix: fix)
  }

  public static func consistent(path: [Point], leg: Int, fix: TripFix, deviationNM: Double = 0.05)
    -> Bool
  {
    guard let line = segment(path, leg), fix.reliable(at: fix.time, precise: true) else {
      return false
    }
    let offset = line.project(fix.point)
    return abs(offset.beyond) <= fix.error + 0.00001
      && offset.finiteDistance + fix.error <= min(0.05, deviationNM) * 1852
      && !overlaps(path, except: leg, fix: fix)
  }

  public static func canConfirm(path: [Point], leg: Int, fix: TripFix) -> Bool {
    guard let line = segment(path, leg), let next = segment(path, leg + 1),
      fix.reliable(at: fix.time, precise: true)
    else { return false }
    let offset = next.project(fix.point)
    let radius = min(0.03 * 1852, min(line.meters, next.meters) / 4)
    return offset.along > fix.error && offset.along + fix.error < next.meters
      && abs(offset.lateral) + fix.error <= radius
  }

  public mutating func observe(path: [Point], leg: Int, fix: TripFix) -> TurnDecision {
    guard let line = Self.segment(path, leg), fix.reliable(at: fix.time, precise: true) else {
      self = TurnTracker()
      return .hold
    }
    if index != leg { self = TurnTracker() }
    if let previous {
      guard fix.time > previous.time else { return .hold }
      if fix.time.timeIntervalSince(previous.time) > 10
        || !fix.reliable(at: fix.time, precise: true, after: previous)
      {
        self = TurnTracker()
      }
    }
    index = leg
    previous = fix
    let offset = line.project(fix.point)
    guard let next = Self.segment(path, leg + 1) else {
      return offset.beyond > fix.error ? .passed : .hold
    }
    let radius = min(0.03 * 1852, min(line.meters, next.meters) / 4)
    let distance = Geodesic(fix.point, line.end)?.meters ?? 0
    let outgoing = next.project(fix.point)
    let nearIncoming = offset.finiteDistance + fix.error <= radius && offset.beyond <= fix.error
    let established =
      Self.canConfirm(path: path, leg: leg, fix: fix)
      && outgoing.finiteDistance + fix.error < offset.finiteDistance - fix.error
    if established {
      guard let entry, !Self.overlaps(path, except: leg + 1, fix: fix) else { return .ambiguous }
      let base = next.project(entry.point)
      guard outgoing.along > base.along + entry.error + fix.error else { return .hold }
      guard let onward else {
        self.onward = fix
        return .hold
      }
      let prior = next.project(onward.point)
      if outgoing.along > prior.along + onward.error + fix.error {
        self = TurnTracker()
        return .advance
      }
      if outgoing.along < prior.along - onward.error - fix.error {
        self = TurnTracker()
        return .ambiguous
      }
      return .hold
    }
    if onward != nil || !nearIncoming {
      self = TurnTracker()
      let nearOutgoing = outgoing.along > fix.error && outgoing.finiteDistance <= radius + fix.error
      return nearOutgoing || offset.beyond > fix.error ? .ambiguous : .hold
    }
    if let entry {
      let atEntry = Geodesic(entry.point, line.end)?.meters ?? 0
      if distance > atEntry + entry.error + fix.error {
        self = TurnTracker()
        return .ambiguous
      }
      return .hold
    }
    guard let approach else {
      self.approach = fix
      return distance <= fix.error ? .ambiguous : .hold
    }
    let initial = line.project(approach.point)
    let uncertainty = approach.error + fix.error
    if offset.along < initial.along - uncertainty {
      self.approach = fix
      return .hold
    }
    if distance + fix.error <= radius && offset.along > initial.along + uncertainty {
      if fix.error >= radius || Self.overlaps(path, except: leg, fix: approach) {
        return .ambiguous
      }
      entry = fix
    }
    if distance <= fix.error && entry == nil { return .ambiguous }
    return .hold
  }
}
