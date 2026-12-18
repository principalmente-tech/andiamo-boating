import Foundation

public enum Course: String, Sendable, Codable, CaseIterable {
  case out = "Outward"
  case home = "Return"
  public var other: Self { self == .out ? .home : .out }
}
public enum SharedChange: Sendable { case both, disconnect }
public enum PlotError: Error { case shared, invalid, stale }

struct PlotEdit: Codable, Sendable {
  let repairReturn: Bool?
  let stop: StopLink?
  let directions: Set<Course>
  let before: [Course: [Point]]
  let paired: Bool
  let generated: [Course: Set<Int>]?
  let pending: [Course: ReviewProof]?
  let width: PassageWidth?
  let landmark: Landmark?
  let time: TripTiming?
  let decisions: [Course: [String: LegIssue]]?
  let boat: TripBoat?
}
struct PassageWork: Codable, Sendable {
  var repairReturn: Bool?
  var stop, selectedStop: StopLink?
  var decisions: [Course: [String: LegIssue]]?
  var generation = UUID()
  var drafts = [Course: [Point]]()
  var history = [PlotEdit]()
  var paired = false
  var selected = [Course: ReviewProof]()
  var pending = [Course: ReviewProof]()
  var draftWidth: PassageWidth?
  var revisions: [PassageRevision]?
  var landmark: Landmark?
  var draftBoat, selectedBoat: TripBoat?
  var draftTime, selectedTime: TripTiming?
  var generated: [Course: Set<Int>]?
  var selectedGenerated: [Course: Set<Int>]?

  mutating func beginEdit(_ sides: Set<Course>, previousWidth: PassageWidth? = nil) {
    history.append(
      PlotEdit(
        repairReturn: repairReturn, stop: stop, directions: sides, before: drafts, paired: paired,
        generated: generated,
        pending: pending.isEmpty ? nil : pending, width: previousWidth, landmark: landmark,
        time: draftTime, decisions: decisions,
        boat: drafts.isEmpty ? nil : (draftBoat ?? selectedBoat ?? TripBoat())))
    for side in sides { pending[side] = nil }
    generation = UUID()
  }

  mutating func setGenerated(_ indices: Set<Int>, _ side: Course) {
    if generated == nil { generated = [:] }
    generated?[side] = indices
  }
}

extension Voyage {
  public var selectedWidth: PassageWidth {
    work?.selected[.out]?.width ?? work?.selected[.home]?.width ?? PassageWidth()
  }
  public var width: PassageWidth { work?.draftWidth ?? selectedWidth }

  public func generated(_ side: Course) -> Set<Int> {
    work?.generated?[side] ?? []
  }

  public func selection(_ side: Course) -> [Point] { side == .out ? outbound : home }
  public func path(_ side: Course) -> [Point] { work?.drafts[side] ?? selection(side) }
  public func hasDraft(_ side: Course) -> Bool { work?.drafts[side] != nil }
  public var paired: Bool {
    guard let work else { return false }
    return (timing != nil && !path(.home).isEmpty) || work.paired
      || (work.draftWidth != nil && !work.pending.isEmpty)
  }
  public var connected: Bool {
    let a = path(.out)
    let b = path(.home)
    return !a.isEmpty && a.first == b.last && a.last == b.first
  }
  public func canUndo(_ side: Course) -> Bool {
    guard let history = work?.history,
      let i = history.lastIndex(where: { $0.directions.contains(side) })
    else { return false }
    return !history.dropFirst(i + 1).contains {
      !$0.directions.isDisjoint(with: history[i].directions)
    }
  }
}

extension Personal {
  public var direction: Course { course ?? .out }
  var activeIndex: Int? { plans.firstIndex { $0.id == passageID } }
  public var current: Voyage? { activeIndex.map { plans[$0] } }
  public var path: [Point] { current?.path(direction) ?? [] }

  public mutating func openPassage(_ id: UUID?, _ side: Course = .out) {
    passageID = id
    course = side
  }

  public mutating func start(_ name: String, points: [Point]) throws {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { throw PlotError.invalid }
    try validate(points)
    var trip = Voyage(name: title, outbound: [], home: [])
    trip.work = PassageWork(drafts: [.out: points])
    plans.append(trip)
    openPassage(trip.id)
  }

  public mutating func addReturn(reverse: Bool) throws {
    guard let i = activeIndex, direction == .out, path.count >= 2, plans[i].path(.home).isEmpty
    else { throw PlotError.invalid }
    var work = plans[i].work ?? PassageWork()
    let turns = plans[i].generated(.out)
    work.setGenerated(reverse ? Set(turns.map { path.count - 1 - $0 }) : [], .home)
    work.drafts[.home] = reverse ? Array(path.reversed()) : Array(path.suffix(1))
    work.generation = UUID()
    plans[i].work = work
    course = .home
  }

  private func validate(_ points: [Point]) throws {
    guard points.allSatisfy({ $0.valid }),
      zip(points, points.dropFirst()).allSatisfy({ a, b in
        a.lat != b.lat || (abs(a.lat) != 90 && a.lon != b.lon && abs(a.lon - b.lon) != 360)
      })
    else { throw PlotError.invalid }
  }

  public mutating func setWidth(_ width: PassageWidth, beamEdited: Bool = false) throws {
    guard let i = activeIndex else { throw PlotError.invalid }
    let trip = plans[i]
    guard width != trip.width || (beamEdited && PassageVersion(trip).boat.inheritedBeam) else {
      return
    }
    var work = trip.work ?? PassageWork()
    let sides = Set(Course.allCases.filter { trip.hasDraft($0) || !trip.selection($0).isEmpty })
    work.beginEdit(sides, previousWidth: trip.width)
    if beamEdited || width.beam != trip.width.beam {
      var boat = PassageVersion(trip).boat
      boat.overrideBeam()
      work.draftBoat = boat
    }
    work.draftWidth = width
    for side in sides { work.drafts[side] = trip.path(side) }
    if !trip.outbound.isEmpty && !trip.home.isEmpty { work.paired = true }
    plans[i].work = work
  }

  public mutating func useSuggestion(
    _ points: [Point], generated: Set<Int>, newReturn: Bool = false
  ) throws {
    guard let i = activeIndex, points.count >= 2, path.count >= 2,
      generated.allSatisfy({ $0 > 0 && $0 < points.count - 1 })
    else { throw PlotError.invalid }
    try validate(points)
    let required = points.indices.filter { !generated.contains($0) }.map { points[$0] }
    let trip = plans[i]
    var work = trip.work ?? PassageWork()
    if newReturn {
      guard direction == .out, trip.home.isEmpty, !trip.hasDraft(.home),
        required == [path[path.count - 1], path[0]]
      else { throw PlotError.stale }
      course = .home
    } else {
      let turns = trip.generated(direction)
      let anchors = path.indices.filter { !turns.contains($0) }.map { path[$0] }
      guard required == anchors else { throw PlotError.stale }
    }
    work.beginEdit([direction])
    work.drafts[direction] = points
    work.setGenerated(generated, direction)
    plans[i].work = work
  }

  // Map indices, not coordinates. A passage can visit the same place more than once.
  private func remainingTurns(_ next: [Point], reorderedFrom: Int?) throws -> Set<Int> {
    let old = path
    let turns = current?.generated(direction) ?? []
    var indices = Array(old.indices)
    let first = zip(old, next).prefix(while: { $0 == $1 }).count
    if let source = reorderedFrom {
      guard old.count == next.count, old.indices.contains(source),
        source == first || source == first + 1, old.indices.contains(first + 1)
      else { throw PlotError.invalid }
      indices.swapAt(first, first + 1)
    } else if old.count == next.count + 1 {
      indices.remove(at: first)
    } else if next.count == old.count + 1 {
      indices.insert(-1, at: first)
    } else if old.count != next.count {
      return []
    }
    return Set(
      next.indices.filter { i in
        let j = indices[i]
        return i > 0 && i < next.count - 1 && turns.contains(j) && j != reorderedFrom
          && old[j] == next[i]
      })
  }

  public mutating func change(
    _ next: [Point], shared: SharedChange? = nil, reorderedFrom: Int? = nil
  ) throws {
    guard let i = activeIndex else { throw PlotError.invalid }
    try validate(next)
    let old = path
    if old == next { return }
    let trip = plans[i]
    let opposite = direction.other
    var work = trip.work ?? PassageWork()
    var touched: Set<Course> = [direction]
    var other = trip.path(opposite)
    let first =
      !other.isEmpty && old.first == other.last && next.first != old.first
      && (old.count > 1 || direction == .home || trip.connected)
    let last =
      !other.isEmpty && old.last == other.first && next.last != old.last
      && (old.count > 1 || direction == .out || trip.connected)
    let generated = try remainingTurns(next, reorderedFrom: reorderedFrom)
    if first || last {
      guard let shared else { throw PlotError.shared }
      touched.insert(opposite)
      if shared == .both {
        guard let a = next.first, let b = next.last else { throw PlotError.invalid }
        if first { other[other.count - 1] = a }
        if last { other[0] = b }
        try validate(other)
      }
    }
    work.beginEdit(touched)
    if touched.contains(opposite) {
      work.paired =
        shared == .both || (work.draftWidth != nil && !trip.outbound.isEmpty && !trip.home.isEmpty)
      work.drafts[opposite] = other
    }
    let destination = direction == .out ? next.last : work.drafts[.out]?.last
    if touched.contains(.out), destination != work.stop?.water { work.stop = nil }
    work.drafts[direction] = next
    work.setGenerated(generated, direction)
    plans[i].work = work
  }

  public mutating func undo() {
    guard let i = activeIndex, var work = plans[i].work,
      let n = work.history.lastIndex(where: { $0.directions.contains(direction) })
    else { return }
    let edit = work.history[n]
    // Later independent edits on the other path must be undone before a joint change.
    guard
      !work.history.dropFirst(n + 1).contains(where: {
        !$0.directions.isDisjoint(with: edit.directions)
      })
    else { return }
    work.history.remove(at: n)
    if edit.directions.contains(.out) { work.stop = edit.stop }
    for side in edit.directions {
      work.decisions?[side] = edit.decisions?[side]
      work.pending[side] = edit.pending?[side]
      work.drafts[side] = edit.before[side]
      work.setGenerated(edit.generated?[side] ?? [], side)
    }
    if edit.directions.count == 2 {
      work.generated = edit.generated
      work.repairReturn = edit.repairReturn
      work.landmark = edit.landmark
      work.draftTime = edit.time
      work.draftBoat = edit.boat
    }
    if let width = edit.width {
      work.draftBoat = edit.boat
      work.draftWidth = width == plans[i].selectedWidth ? nil : width
    }
    if edit.directions.count == 2 { work.paired = edit.paired }
    if direction == .home && work.drafts[.home] == nil && plans[i].home.isEmpty {
      course = .out
    }
    if work.drafts.isEmpty { work.draftBoat = nil }
    work.generation = UUID()
    plans[i].work = work
  }

  public mutating func discard() {
    guard let i = activeIndex, var work = plans[i].work else { return }
    let all =
      work.draftTime != nil || plans[i].paired || (direction == .out && plans[i].outbound.isEmpty)
    let sides: Set<Course> = all ? [.out, .home] : [direction]
    if sides.contains(.out) { work.stop = work.selectedStop }
    for side in sides {
      work.decisions?[side] = nil
      work.pending[side] = nil
      work.drafts[side] = nil
      work.setGenerated(work.selectedGenerated?[side] ?? [], side)
    }
    if work.drafts.isEmpty { work.draftBoat = nil }
    if all || !plans[i].selection(direction).isEmpty { work.draftWidth = nil }
    work.history.removeAll { !$0.directions.isDisjoint(with: sides) }
    if all {
      work.repairReturn = nil
      work.landmark = nil
      work.draftTime = nil
    }
    work.paired = false
    work.generation = UUID()
    plans[i].work = work
    if plans[i].path(.out).isEmpty && !plans[i].hasDraft(.out) {
      removePassage()
    } else if plans[i].path(.home).isEmpty {
      course = .out
    }
  }

  public mutating func removePassage() {
    guard let i = activeIndex, plans[i].activeAreas.isEmpty else { return }
    plans.remove(at: i)
    openPassage(nil)
  }
}
