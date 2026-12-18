import Foundation

public struct PassageResult: Sendable {
  public let id: UUID
  public let direction: Course
  public let active: LegCheck
  public let reviewed, readyToReplace: Bool
  public let hold: String?
  public let confirmTime: Bool
  public let renewal: Bool
  public let preview: DeparturePreview?
  fileprivate let areas: [SavedArea]
  fileprivate let checkedAt: Date
  fileprivate let generation: UUID?
  private let selected: [Point]
  private let accepted: Set<String>
  private let earlier: [LegIssue]
  public let canDecide: Bool
  public var pendingEstimates: [Int] {
    active.conflicts.filter { !accepted.contains($0.key) }.map(\.limiting)
  }
  public var changes: [String] {
    var messages = [String]()
    for old in earlier {
      let matches = active.issues.filter { $0.source == old.source }
      if matches.contains(where: {
        $0.start == old.start && $0.end == old.end && $0.clearance == old.clearance
      }) {
        continue
      }
      let location = "Leg \(old.leg) · \(old.start.minutes)"
      if let updated = matches.first(where: { $0.start == old.start })
        ?? matches.first(where: { $0.leg == old.leg })
      {
        let change =
          old.clearance?.revision != updated.clearance?.revision
          ? " · Constraint revision changed"
          : old.clearance?.basis != updated.clearance?.basis ? " · Water level basis changed" : ""
        messages.append(
          location + change + "\nPrevious · " + old.reason + "\nNow · " + updated.reason)
      } else {
        messages.append(
          location + " · Previous estimate unavailable · Check path, coverage, reference and draft")
      }
    }
    return messages
  }
  fileprivate let partner: LegCheck?
  public var legs: [Int] { Set(active.issues.map(\.leg)).sorted() }
  public var difference: String {
    let points = active.path
    let changes = (0..<max(points.count, selected.count)).compactMap { i -> String? in
      let before = selected.indices.contains(i) ? selected[i] : nil
      let after = points.indices.contains(i) ? points[i] : nil
      guard before != after else { return nil }
      return "Point \(i+1) · " + (before?.minutes ?? "New") + " → " + (after?.minutes ?? "Removed")
    }
    return changes.joined(separator: "\n")
  }

  public init(_ book: Personal, areas: [SavedArea], board: WarningBoard) throws {
    guard let trip = book.current else { throw PlotError.invalid }
    let side = book.direction
    generation = trip.work?.generation
    id = trip.id
    direction = side
    selected = trip.selection(side)
    renewal =
      !trip.hasDraft(.out) && !trip.hasDraft(.home)
      && trip.work?.selected[side] != nil && trip.work?.draftWidth == nil
      && trip.work?.draftTime == nil
    let partial = trip.work?.decisions?[side] ?? [:]
    accepted = Set(partial.keys).union(trip.work?.selected[side]?.decisions ?? [])
    earlier =
      (trip.work?.selected[side]?.estimates ?? [])
      + partial.values.sorted {
        ($0.leg, $0.lower, $0.source) < ($1.leg, $1.lower, $1.source)
      }
    canDecide = trip.hasDraft(side) || (trip.paired && trip.hasDraft(side.other)) || renewal
    self.areas = areas
    checkedAt = board.now
    if let timing = trip.timing {
      let moved = trip.needsClockChoice
      let clock =
        moved
        ? TripTiming(homeZone: nil, departure: nil, knots: timing.knots, stay: timing.stay) : timing
      let pair = try DeparturePreview(
        book, version: PassageVersion(trip), timing: clock, areas: areas, board: board)
      preview = pair
      active = side == .out ? pair.out : pair.back
      let other = side == .out ? pair.back : pair.out
      partner = other
      if pair.back.path.isEmpty, trip.work?.repairReturn == true {
        hold = "Repair the return before replacing the selected pair"
      } else if moved || timing.departure == nil {
        hold = "Choose the home clock and departure"
      } else if pair.past {
        hold = "Past departure · Choose a future time"
      } else if !pair.back.path.isEmpty && pair.schedule.repair != nil {
        hold = pair.schedule.repair
      } else {
        hold = pair.headline
      }
      func matches(_ course: Course, _ check: LegCheck) -> Bool {
        trip.work?.pending[course]?.equivalent(to: check) == true
          || trip.work?.selected[course]?.equivalent(to: check) == true
      }
      let valid = matches(side, active)
      let otherValid = other.path.isEmpty || matches(side.other, other)
      let editing = trip.hasDraft(.out) || trip.hasDraft(.home)
      confirmTime = editing && valid && otherValid && hold == nil
      readyToReplace = !renewal && !other.path.isEmpty && otherValid && (editing || !valid)
      reviewed = valid && !confirmTime
      return
    }
    preview = nil
    hold = nil
    let notices = board.passageNotices
    func check(_ course: Course) throws -> LegCheck {
      try LegCheck(
        path: trip.path(course), areas: areas, notices: notices, now: board.now, width: trip.width,
        boat: PassageVersion(trip).boat)
    }
    let result = try check(side)
    active = result
    let proof = trip.paired ? trip.work?.pending[side] : trip.work?.selected[side]
    let sameChecks =
      trip.work?.draftBoat != nil && trip.work?.selected[side]?.equivalent(to: result) == true
    if trip.paired,
      let saved = trip.work?.pending[side.other]
        ?? (sameChecks ? trip.work?.selected[side.other] : nil)
    {
      let current = try check(side.other)
      partner = current
      readyToReplace =
        (trip.connected || trip.work?.draftWidth != nil) && current.canReview
        && saved.equivalent(to: current)
    } else {
      partner = nil
      readyToReplace = false
    }
    confirmTime = sameChecks && (!trip.paired || readyToReplace)
    // Undo can restore a pending proof after the other direction was reviewed.
    // Even two valid proofs still require explicit joint replacement.
    reviewed =
      !readyToReplace && result.canReview && (!trip.hasDraft(side) || trip.paired)
      && proof?.equivalent(to: result) == true
  }

  public func step(from index: Int, by delta: Int) -> Int? {
    guard active.issues.indices.contains(index), delta == -1 || delta == 1,
      active.issues.indices.contains(index + delta)
    else { return nil }
    return index + delta
  }
  public func frame(_ index: Int, in view: ChartProjection) -> ChartProjection? {
    guard active.issues.indices.contains(index) else { return nil }
    let n = active.issues[index].leg
    guard n > 0, active.path.indices.contains(n) else { return nil }
    let box = active.bounds(for: index)
    return ChartProjection(
      center: box.center, span: min(47, view.fit(box) * 1.12), width: view.width,
      height: view.height)
  }
}

extension Personal {
  mutating func approve(_ expected: PassageResult, current: PassageResult) throws {
    guard let i = activeIndex, expected.generation == plans[i].work?.generation,
      expected.generation == current.generation, expected.id == plans[i].id,
      current.id == expected.id,
      direction == expected.direction, current.direction == direction,
      current.active.canReview, current.active.path == path, current.pendingEstimates.isEmpty,
      expected.pendingEstimates.isEmpty, expected.active.sameEvidence(as: current.active),
      expected.readyToReplace == current.readyToReplace,
      !current.reviewed
    else { throw PlotError.stale }
    guard current.hold == nil, expected.hold == nil, current.confirmTime == expected.confirmTime
    else { throw PlotError.stale }
    if let pair = current.preview {
      guard let old = expected.preview, pair.out.sameEvidence(as: old.out),
        pair.back.sameEvidence(as: old.back),
        pair.limit.map({ old.limit?.sameEvidence(as: $0) == true }) ?? (old.limit == nil)
      else { throw PlotError.stale }
    }
    var work = plans[i].work ?? PassageWork()
    work.generation = UUID()
    if current.renewal {
      guard expected.renewal, plans[i].selection(direction) == current.active.path else {
        throw PlotError.stale
      }
      work.decisions?[direction] = nil
      work.selected[direction] = try ReviewProof(current.active)
      plans[i].work = work
      return
    }
    work.pending[direction] = try ReviewProof(current.active)
    // A first review of a new direction cannot change a width already selected on the other.
    let omitReturn = direction == .out && work.draftTime != nil && work.drafts[.home] == []
    let paired =
      !omitReturn
      && (plans[i].paired
        || (work.draftWidth != nil && !plans[i].selection(direction.other).isEmpty))
    if paired && !current.readyToReplace {
      work.pending[direction.other] = nil
      plans[i].work = work
      return
    }
    if paired {
      guard let other = current.partner, expected.partner?.sameEvidence(as: other) == true,
        plans[i].path(direction.other) == other.path
      else { throw PlotError.stale }
      work.pending[direction.other] = try ReviewProof(other)
    }
    let sides: Set<Course> = paired ? [.out, .home] : [direction]
    for side in sides {
      guard let proof = work.pending[side] else { throw PlotError.stale }
      if side == .out {
        plans[i].outbound = proof.path
        work.selectedStop = work.stop
      } else {
        plans[i].home = proof.path
      }
      work.decisions?[side] = nil
      work.selected[side] = proof
      if work.selectedGenerated == nil { work.selectedGenerated = [:] }
      work.selectedGenerated?[side] = work.generated?[side]
      work.pending[side] = nil
      work.drafts[side] = nil
    }
    if omitReturn {
      plans[i].home = []
      work.drafts[.home] = nil
      work.pending[.home] = nil
      work.decisions?[.home] = nil
      work.selected[.home] = nil
      work.selectedGenerated?[.home] = nil
      work.history.removeAll()
    }
    work.selectedBoat = work.draftBoat ?? work.selectedBoat
    work.draftBoat = nil
    work.selectedTime = plans[i].timing
    work.draftTime = nil
    work.history.removeAll { $0.width != nil || !$0.directions.isDisjoint(with: sides) }
    work.repairReturn = nil
    work.paired = false
    work.draftWidth = nil
    plans[i].work = work
    let version = PassageVersion(plans[i], selected: true)
    let saved = Schedule(out: version.out, home: version.back, timing: version.timing)
    let revision = PassageRevision(
      id: UUID(), selectedAt: current.checkedAt, version: version, schedule: saved,
      proofs: work.selected, limitBlocked: current.preview?.limit.map { !$0.canReview },
      landmark: work.landmark,
      archive: version.timing == nil
        ? nil : CrossingArchive(version, areas: current.areas, now: current.checkedAt),
      estimate: FuelEstimate(saved, inputs: version.boat.fuel))
    work.landmark = nil
    if work.revisions == nil { work.revisions = [] }
    work.revisions?.append(revision)
    plans[i].work = work
  }
}

extension Downloads {
  // Recompute against the actor's current durable book, editions and notice
  // heads. There is no suspension between this check and atomic replacement.
  public func approvePassage(_ expected: PassageResult) throws -> Personal {
    try refresh()
    var next = try latestPersonal()
    let current = try PassageResult(next, areas: areas, board: warnings())
    try next.approve(expected, current: current)
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}

extension Personal {
  public mutating func acknowledge(_ expected: PassageResult, index: Int, current: PassageResult)
    throws
  {
    guard let i = activeIndex, var work = plans[i].work,
      current.id == plans[i].id, current.id == expected.id, current.direction == direction,
      direction == expected.direction, current.generation == work.generation,
      expected.generation == current.generation, current.canDecide, current.active.canReview,
      current.active.sameEvidence(as: expected.active),
      current.pendingEstimates.contains(index), expected.pendingEstimates.contains(index),
      let visit = current.active.conflicts.first(where: { $0.limiting == index })
    else { throw PlotError.stale }
    if work.decisions == nil { work.decisions = [:] }
    work.decisions?[direction, default: [:]][visit.key] = current.active.issues[index]
    work.generation = UUID()
    plans[i].work = work
  }
}

extension Downloads {
  public func acknowledge(_ expected: PassageResult, index: Int) throws -> Personal {
    try refresh()
    var next = try latestPersonal()
    let current = try PassageResult(next, areas: areas, board: warnings())
    try next.acknowledge(expected, index: index, current: current)
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}

extension PassageRevision {
  public func savedEstimates(_ side: Course) -> [LegIssue] { proofs[side]?.estimates ?? [] }
}

extension PassageResult {
  public func approved(_ book: Personal, areas: [SavedArea], board: WarningBoard) throws -> Personal
  {
    var next = book
    try next.approve(self, current: PassageResult(book, areas: areas, board: board))
    return next
  }
}
