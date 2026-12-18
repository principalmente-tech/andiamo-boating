import Foundation
import Synchronization

final class BayValidity: Sendable {
  private let active = Mutex(true)
  func cancel() { active.withLock { $0 = false } }
  func check() throws {
    guard active.withLock({ $0 }) else { throw PlotError.stale }
  }
}

/// An offer holds no writer. Only the explicit draft action crosses into Downloads.
public struct BayHandoff: Sendable {
  private let validity: BayValidity
  private let setup: BaySetup
  private let route: BayRoute
  private let passage, generation: UUID?
  private let gems: [Gem]
  private let evidence: SearchEvidence
  private let forecasts: [ForecastSeries]
  private let board: WarningBoard

  init(
    validity: BayValidity, setup: BaySetup, route: BayRoute, book: Personal, areas: [SavedArea],
    board: WarningBoard
  ) {
    self.validity = validity
    self.setup = setup
    self.route = route
    self.board = board
    passage = book.passageID
    generation = book.current?.work?.generation
    gems = book.gems
    evidence = SearchEvidence(areas, board)
    forecasts = areas.flatMap(\.forecasts)
  }

  public func applying(
    to book: Personal, name: String?, allowMissing: Bool, areas: [SavedArea], board: WarningBoard
  ) throws -> Personal {
    try validity.check()
    guard setup.standard, !setup.invalid, book.passageID == passage,
      book.current?.work?.generation == generation,
      book.current.map({ PassageVersion($0, selected: setup.selected) }) == setup.original,
      book.gems == gems, SearchEvidence(areas, board) == evidence,
      self.board.sameNavigation(as: board),
      forecasts == areas.flatMap(\.forecasts),
      forecasts.allSatisfy({
        $0.usable(at: self.board.now) == $0.usable(at: board.now)
          && $0.stale(at: self.board.now) == $0.stale(at: board.now)
      })
    else { throw PlotError.stale }
    let checked = try setup.route(route.stop, areas: areas, board: board)
    let version = PassageVersion(alternative: checked)
    guard version == PassageVersion(alternative: route),
      route.out.sameEvidence(as: checked.out), route.back.sameEvidence(as: checked.back),
      route.limit.map({ checked.limit?.sameEvidence(as: $0) == true }) ?? (checked.limit == nil),
      route.incomplete == checked.incomplete
    else { throw PlotError.stale }
    guard checked.out.canReview, checked.back.canReview || (allowMissing && version.back.isEmpty)
    else { throw PlotError.invalid }
    var next = book
    if let name {
      try next.start(name, points: version.out)
    } else if let passage {
      next.openPassage(passage)
    } else {
      throw PlotError.invalid
    }
    try next.stage(version, checked.timing)
    guard let i = next.activeIndex else { throw PlotError.invalid }
    let repair = version.back.isEmpty && !next.plans[i].home.isEmpty
    next.plans[i].work?.repairReturn = repair ? true : nil
    next.plans[i].work?.landmark = nil
    next.plans[i].work?.decisions = nil
    if name != nil { next.plans[i].work?.history = [] }
    try Task.checkCancellation()
    try validity.check()
    return next
  }
}

extension Downloads {
  public func useBay(_ offer: BayHandoff, name: String?, allowMissing: Bool) throws -> Personal {
    try refresh()
    let next = try offer.applying(
      to: latestPersonal(), name: name, allowMissing: allowMissing, areas: areas, board: warnings())
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}
