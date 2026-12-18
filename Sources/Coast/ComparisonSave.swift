import Foundation

/// Freeze the evidence behind the confirmation. The durable book is read again
/// at commit, so an intervening edit cannot be overwritten by a stale panel.
public struct ComparisonSave: Sendable, Identifiable {
  public let id = UUID()
  public let fuelOnly, weatherOnly: Bool
  public let summary: String?
  private let tripID: UUID
  private let generation: UUID
  fileprivate let reference: UUID
  fileprivate let row: DeparturePreview
  private let displayed: [SavedArea]
  private let date: Date
  private let landmark: Landmark?

  init(
    trip: Voyage, row: DeparturePreview, areas: [SavedArea], board: WarningBoard,
    landmark: Landmark?, summary: String? = nil, fuelOnly: Bool = false, weatherOnly: Bool = false
  ) throws {
    let original = PassageVersion(trip, selected: true)
    var proposed = original
    let inputs = row.version.boat.fuel
    let before = WeatherLimits(original.boat)
    let after = WeatherLimits(row.version.boat)
    if weatherOnly {
      guard !fuelOnly, inputs == original.boat.fuel, trip.activeAreas.isEmpty,
        before != after, after.values.values.allSatisfy({ $0 >= 0 && $0.isFinite })
      else { throw PlotError.stale }
      proposed.boat.copyWeather(from: row.version.boat)
      if let profile = row.version.boat.profile {
        proposed.boat.profile?.windLimit = profile.windLimit
        proposed.boat.profile?.gustLimit = profile.gustLimit
        proposed.boat.profile?.waveLimit = profile.waveLimit
      }
    }
    if inputs.rate != original.boat.fuel.rate { proposed.boat.overrideRate() }
    proposed.boat.fuel = inputs
    guard !inputs.invalid, trip.revisions.last?.version == original,
      trip.activeAreas.isEmpty || inputs == original.boat.fuel,
      !fuelOnly || inputs != original.boat.fuel,
      let work = trip.work, let reference = trip.revisions.last?.id,
      row.version == proposed,
      row.timing == trip.selectedTime, row.proposal == nil,
      !row.past, row.headline == nil,
      work.selected[.out]?.equivalent(to: row.out) == true,
      row.version.back.isEmpty
        || (row.schedule.repair == nil && work.selected[.home]?.equivalent(to: row.back) == true)
    else { throw PlotError.stale }
    self.weatherOnly = weatherOnly
    self.fuelOnly = fuelOnly
    let changes = [
      "Saved · " + original.boat.fuel.summary,
      trip.revisions.last?.estimate?.summary,
      "Proposed · " + inputs.summary, row.estimate.summary,
    ].compactMap { $0 }.joined(separator: "\n")
    let summary =
      weatherOnly ? "Saved\n" + before.description + "\nProposed\n" + after.description : summary
    self.summary =
      inputs == original.boat.fuel
      ? summary
      : [summary, changes].compactMap { $0 }.joined(separator: "\n")
    tripID = trip.id
    generation = work.generation
    self.reference = reference
    self.row = row
    displayed = areas
    date = board.now
    self.landmark = landmark
  }

  func applying(to book: Personal, areas: [SavedArea], board: WarningBoard) throws -> Personal {
    guard let index = book.activeIndex, let trip = book.current, trip.id == tripID,
      var work = trip.work, work.generation == generation, trip.revisions.last?.id == reference
    else { throw PlotError.stale }
    let current = try DeparturePreview(
      book, version: row.version, timing: row.timing, areas: areas, board: board)
    _ = try ComparisonSave(
      trip: trip, row: current, areas: areas, board: board, landmark: landmark, fuelOnly: fuelOnly,
      weatherOnly: weatherOnly)
    guard row.out.sameEvidence(as: current.out), row.back.sameEvidence(as: current.back),
      row.limit.map({ current.limit?.sameEvidence(as: $0) == true }) ?? (current.limit == nil)
    else { throw PlotError.stale }
    let archive: CrossingArchive?
    if fuelOnly || weatherOnly {
      archive = trip.revisions.last?.archive
    } else {
      let shown = CrossingArchive(row.version, areas: displayed, now: date)
      let latest = CrossingArchive(row.version, areas: areas, now: board.now)
      guard shown.series == latest.series, shown.water == latest.water,
        !shown.series.contains(where: { $0.stale(at: date) != $0.stale(at: board.now) })
      else { throw PlotError.stale }
      archive = shown
    }
    // An unstaged geometry edit still belongs to the previous selection.
    if !work.drafts.isEmpty && work.draftBoat == nil {
      work.draftBoat = PassageVersion(trip).boat
    }
    work.selectedBoat = row.version.boat
    work.revisions?.append(
      PassageRevision(
        id: id, selectedAt: board.now, version: row.version,
        schedule: row.schedule, proofs: work.selected,
        limitBlocked: row.limit.map { !$0.canReview },
        landmark: landmark, archive: archive, estimate: row.estimate))
    work.generation = UUID()
    var next = book
    next.plans[index].work = work
    return next
  }
}

extension DeparturePanel {
  public func weatherCorrection() throws -> ComparisonSave {
    guard !refreshingComparison, revision == nil, !showingDetour, selected || !hasDraft,
      let current, current.timing == timing, !invalid
    else { throw PlotError.stale }
    return try ComparisonSave(
      trip: trip, row: current, areas: evidenceAreas, board: evidenceBoard,
      landmark: trip.revisions.last?.landmark, weatherOnly: true)
  }

  public var canCorrectFuel: Bool { (try? fuelCorrection()) != nil }

  public func fuelCorrection() throws -> ComparisonSave {
    guard !refreshingComparison, revision == nil, !showingDetour, selected || !hasDraft,
      let current, current.timing == timing, !invalid
    else { throw PlotError.stale }
    return try ComparisonSave(
      trip: trip, row: current, areas: evidenceAreas, board: evidenceBoard,
      landmark: trip.revisions.last?.landmark, fuelOnly: true)
  }

  public func stillMatches(_ request: ComparisonSave) -> Bool {
    guard let current, current.version == request.row.version,
      current.timing == request.row.timing, trip.revisions.last?.id == request.reference
    else { return false }
    if request.weatherOnly { return (try? weatherCorrection()) != nil }
    return request.fuelOnly ? canCorrectFuel : canSaveComparison
  }

  public var canSaveComparison: Bool {
    !invalid && !refreshingComparison && revision == nil && !savedReadings && !showingDetour
      && (selected || !hasDraft)
      && current?.timing == timing && matchingRevision != nil && sea != nil
      && WeatherLimits(version.boat) == WeatherLimits(PassageVersion(trip, selected: true).boat)
  }

  public func comparisonSave() throws -> ComparisonSave {
    guard canSaveComparison, let current else { throw PlotError.stale }
    return try ComparisonSave(
      trip: trip, row: current, areas: evidenceAreas, board: evidenceBoard,
      landmark: landmark, summary: comparisonSummary)
  }
}

extension Downloads {
  public func saveComparison(_ request: ComparisonSave) throws -> Personal {
    try refresh()
    let next = try request.applying(to: latestPersonal(), areas: areas, board: warnings())
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}
