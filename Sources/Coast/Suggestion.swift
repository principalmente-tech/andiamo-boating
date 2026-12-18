import Foundation

public enum SuggestionRequest: Sendable, Equatable {
  case whole
  case leg(Int)
  case newReturn
}

public struct SuggestionFailure: Error {
  public let request: SuggestionRequest
  public let first, last: Int
  let reason: WaterFailure
  public let detail: Bool
  public let message: String

  init(_ reason: WaterFailure, _ request: SuggestionRequest, _ from: Int, _ to: Int) {
    self.reason = reason
    self.request = request
    first = reason == .end ? to : from
    last = reason == .start ? from : to
    detail = reason == .detail
    let location = first == last ? "Point \(first+1)" : "Points \(first+1) → \(last+1)"
    let why: String
    switch reason {
    case .start, .end: why = "Check the position for an obstruction or restriction."
    case .width: why = "Couldn’t fit the requested width. Check beam and extra room."
    case .prohibition: why = "A prohibition or one-way limit affects this crossing."
    case .detail: why = "Missing detail. Expand the saved area or edit the passage."
    case .disconnected: why = "Couldn’t connect the mapped water. Try another point."
    case .incomplete: why = "Search incomplete. Try a shorter stretch."
    }
    message = location + " · " + why
  }
}

struct SearchEvidence: Sendable, Equatable {
  let charts: [UUID: Snapshot]
  let notices: [Notice]

  init(_ areas: [SavedArea], _ board: WarningBoard) {
    charts = Dictionary(
      uniqueKeysWithValues: areas.filter { $0.chart.current(board.now) }.map { ($0.id, $0.chart) })
    notices = board.passageNotices.filter { $0.family == .navigation }
  }
}

/// A preview has no persistent representation. Its only write goes through
/// the same actor that owns the current chart, warnings and personal book.
public struct Suggestion: Sendable {
  public let previous, proposal: PassageResult
  public let request: SuggestionRequest
  public let incomplete: Bool
  public let generated: Set<Int>
  private let evidence: SearchEvidence
  private let generation: UUID?
  private let version: PassageVersion

  public var deltaNM: Double { proposal.active.distanceNM - previous.active.distanceNM }

  public init(
    _ book: Personal, _ request: SuggestionRequest, areas: [SavedArea], board: WarningBoard
  ) throws {
    guard let trip = book.current, book.path.count >= 2 else { throw PlotError.invalid }
    self.request = request
    generation = trip.work?.generation
    version = PassageVersion(trip)
    previous = try PassageResult(book, areas: areas, board: board)
    let path = book.path
    let last = path.count - 1
    let old = trip.generated(book.direction)
    let anchors: [Int]
    var points = [Point]()
    var turns = Set<Int>()
    switch request {
    case .whole:
      anchors = path.indices.filter { $0 == 0 || $0 == last || !old.contains($0) }
    case .leg(let n):
      guard n > 0 && n <= last else { throw PlotError.invalid }
      anchors = [n - 1, n]
      points = Array(path.prefix(n - 1))
      turns = old.filter { $0 < n }
    case .newReturn:
      guard book.direction == .out, trip.path(.home).isEmpty, !trip.hasDraft(.home) else {
        throw PlotError.invalid
      }
      anchors = [last, 0]
    }
    evidence = SearchEvidence(areas, board)
    let departure =
      request == .newReturn
      ? (trip.needsClockChoice ? nil : trip.schedule.leave)
      : trip.departure(book.direction)
    let router = WaterRouter(
      areas: areas, notices: evidence.notices, now: board.now, width: trip.width,
      departure: departure, knots: version.timing?.knots, boat: version.boat)
    let limited = try router.suggest(
      path, anchors: anchors, request: request, points: &points, turns: &turns)
    let checkedEnd = points.count - 1
    if case .leg(let n) = request {
      turns.formUnion(old.filter { $0 >= n }.map { $0 + checkedEnd - n })
      points += path.dropFirst(n + 1)
    }
    incomplete = limited
    generated = turns
    var trial = book
    try trial.useSuggestion(points, generated: turns, newReturn: request == .newReturn)
    proposal = try PassageResult(trial, areas: areas, board: board)
    let checkedStart: Int
    if case .leg(let n) = request { checkedStart = n } else { checkedStart = 1 }
    if proposal.active.issues.contains(where: {
      $0.blocking && (checkedStart...checkedEnd).contains($0.leg)
    }) {
      throw SuggestionFailure(.incomplete, request, anchors[0], anchors[anchors.count - 1])
    }
    try Task.checkCancellation()
  }

  public func line(suggested: Bool) -> PassageResult {
    suggested ? proposal : previous
  }

  fileprivate func matches(_ book: Personal, areas: [SavedArea], board: WarningBoard) -> Bool {
    guard let trip = book.current else { return false }
    return previous.id == trip.id && previous.direction == book.direction
      && generation == trip.work?.generation && version == PassageVersion(trip)
      && evidence == SearchEvidence(areas, board)
  }

  public func applying(to book: Personal, areas: [SavedArea], board: WarningBoard) throws
    -> Personal
  {
    guard matches(book, areas: areas, board: board) else { throw PlotError.stale }
    var next = book
    try next.useSuggestion(
      proposal.active.path, generated: generated, newReturn: request == .newReturn)
    let current = try PassageResult(next, areas: areas, board: board)
    guard proposal.active.sameEvidence(as: current.active),
      proposal.active.issues == current.active.issues
    else { throw PlotError.stale }
    if let preview = proposal.preview {
      guard let fresh = current.preview, fresh.out.sameEvidence(as: preview.out),
        fresh.back.sameEvidence(as: preview.back),
        preview.limit.map({ fresh.limit?.sameEvidence(as: $0) == true }) ?? (fresh.limit == nil)
      else { throw PlotError.stale }
    }
    try Task.checkCancellation()
    return next
  }
}

extension LegCheck {
  public var distanceNM: Double {
    zip(path, path.dropFirst()).reduce(0) { $0 + (Geodesic($1.0, $1.1)?.meters ?? 0) } / 1852
  }
}

extension Downloads {
  public func currentSuggestion(_ suggestion: Suggestion) -> Bool {
    suggestion.matches(personal, areas: areas, board: warnings())
  }

  public func use(_ suggestion: Suggestion) throws -> Personal {
    // Reopen and verify immutable blocks even if the in-memory revision is unchanged.
    try refresh()
    let next = try suggestion.applying(to: latestPersonal(), areas: areas, board: warnings())
    try savePersonal(next)
    return next
  }
}

extension PassageWidth {
  public init(beamText: String, extraText: String) throws {
    func metres(_ text: String) throws -> Double? {
      let field = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if field.isEmpty { return nil }
      guard let value = FuelInputs.number(field) else {
        throw PlotError.invalid
      }
      return value
    }
    try self.init(beam: metres(beamText), extra: metres(extraText))
  }
}

extension WaterRouter {
  func suggest(
    _ path: [Point], anchors: [Int], request: SuggestionRequest,
    points: inout [Point], turns: inout Set<Int>
  ) throws -> Bool {
    points.append(path[anchors[0]])
    // A repair starts on the original clock, after the unchanged prefix.
    var offset = 0.0
    for (a, b) in zip(points, points.dropFirst()) {
      guard let leg = Geodesic(a, b) else { throw PlotError.invalid }
      offset += leg.meters
    }
    var limited = false
    let sections =
      timed || hasMeasurements
      ? [anchors] : zip(anchors, anchors.dropFirst()).map { [$0, $1] }
    for section in sections {
      try Task.checkCancellation()
      let i = section[0]
      let j = section[section.count - 1]
      do {
        let required = section.map { path[$0] }
        let candidate = try search(through: required, offsetMetres: offset)
        limited = limited || candidate.incomplete
        let part = candidate.points
        var next = 1
        for (previousPoint, point) in zip(part, part.dropFirst()) {
          guard let leg = Geodesic(previousPoint, point) else { throw WaterFailure.incomplete }
          offset += leg.meters
          if next < required.count && point == required[next] {
            next += 1
          } else {
            turns.insert(points.count)
          }
          points.append(point)
        }
        guard next == required.count, part.first == path[i], part.last == path[j] else {
          throw WaterFailure.incomplete
        }
      } catch let reason as WaterFailure {
        throw SuggestionFailure(reason, request, i, j)
      }
    }
    return limited
  }
}
