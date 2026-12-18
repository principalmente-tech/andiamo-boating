import Foundation

#if canImport(Darwin)
  import Observation
#endif

#if canImport(Darwin)
  @Observable
#endif
@MainActor
public final class DeparturePanel {
  public private(set) var landmark: Landmark?
  public private(set) var comparison: CrossingComparison?
  public private(set) var refreshingComparison = false
  public private(set) var forecastGeneration = 0
  public var comparisonSummary: String? { comparison?.summary }
  public var evidenceAreas: [SavedArea] { areas }
  public var evidenceBoard: WarningBoard { board }
  public var sea: SeaPassage? { savedReadings ? comparison?.saved : comparison?.latest }

  public func adopt(_ updated: Personal) {
    guard let next = updated.current, next.id == trip.id else { return }
    book = updated
    trip = next
    savedReadings = false
    reload(areas, board: board)
  }

  public private(set) var pair: SeaPair?
  public private(set) var savedReadings = false
  public private(set) var atLimit = false
  public private(set) var frameNeeded = false
  public private(set) var forecastFailure: String?
  private var seaWork: Task<Void, Never>?
  private var pairing: Task<Void, Never>?
  private var hit: Task<Void, Never>?
  private var view: ChartProjection?
  public var matchingRevision: PassageRevision? {
    let candidate = revision ?? trip.revisions.last
    guard let candidate, candidate.version.out == current?.version.out,
      candidate.version.back == current?.version.back,
      let old = candidate.version.timing, old.departure == timing.departure,
      old.knots == timing.knots, old.deadline == timing.deadline, old.stay == timing.stay,
      old.homeZone == timing.homeZone, old.stopZone == timing.stopZone
    else { return nil }
    return candidate
  }

  public var hasForecasts: Bool {
    matchingRevision?.archive?.series.isEmpty == false || areas.contains { !$0.forecasts.isEmpty }
  }

  public func expires(between start: Date, and end: Date) -> Bool {
    func changed(_ series: ForecastSeries) -> Bool {
      series.usable(at: start) != series.usable(at: end)
        || series.stale(at: start) != series.stale(at: end)
    }
    return (revision ?? trip.revisions.last)?.archive?.series.contains(where: changed) == true
      || areas.contains { $0.forecasts.contains(where: changed) }
  }

  public func inspectSaved(_ value: Bool) {
    savedReadings = value && comparison?.saved != nil
    updatePair()
  }

  public func showLimit(_ enabled: Bool) {
    atLimit = enabled && current?.schedule.limit != nil
    updatePair()
  }

  public func aim(_ projection: ChartProjection, near point: Point? = nil) {
    view = projection
    guard let row = current, point != nil || landmark == nil else { return }
    hit?.cancel()
    hit = Task {
      let task = Task.detached(priority: .userInitiated) {
        projection.landmark(out: row.version.out, back: row.version.back, near: point)
      }
      let result = await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled else { return }
      frameNeeded = result == nil
      if var result {
        result.outPass = landmark?.outPass ?? 0
        result.homePass = landmark?.homePass ?? 0
        landmark = result
        updatePair()
      }
    }
  }

  public func restore(_ target: Landmark) {
    hit?.cancel()
    landmark = target
    updatePair()
  }

  public func choose(_ sample: SeaSample, home: Bool) {
    hit?.cancel()
    var next = Landmark(sample.point, home: home)
    next.outPass = landmark?.outPass ?? 0
    next.homePass = landmark?.homePass ?? 0
    landmark = next
    updatePair(distance: sample.nm)
  }

  private func cancelSea() {
    hit?.cancel()
    pairing?.cancel()
    seaWork?.cancel()
    pair = nil
    comparison = nil
    refreshingComparison = false
    forecastFailure = nil
  }

  private func rebuildSea() {
    seaWork?.cancel()
    guard let row = current else { return }
    if row.schedule.limit == nil { atLimit = false }
    let archive = matchingRevision?.archive
    let savedVersion = matchingRevision != nil
    if !savedVersion { savedReadings = false }
    let anchor = landmark
    let limit = atLimit
    let historical = savedReadings
    let local = areas
    let now = board.now
    if let view { aim(view) }
    seaWork = Task {
      let worker = Task.detached(priority: .userInitiated) {
        let result = try CrossingComparison(
          row, areas: local, archive: archive, now: now, savedVersion: savedVersion)
        let sea = historical ? result.saved : result.latest
        let pair = anchor.flatMap { p in
          sea?.pair(
            at: p.point, home: p.home, limit: limit, outPass: p.outPass, homePass: p.homePass)
        }
        return (result, pair)
      }
      let value = await withTaskCancellationHandler {
        await worker.result
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      refreshingComparison = false
      switch value {
      case .success(let (result, resolved)):
        comparison = result
        forecastFailure = nil
        if anchor == landmark && limit == atLimit && historical == savedReadings {
          pairing?.cancel()
          pair = resolved
        } else {
          updatePair()
        }
      case .failure:
        comparison = nil
        pair = nil
        forecastFailure = "Forecast comparison unavailable · Check speed and dates"
      }
    }
  }

  private func updatePair(distance: Double? = nil) {
    pairing?.cancel()
    pair = nil
    guard let sea, let anchor = landmark else { return }
    let limit = atLimit
    pairing = Task {
      let worker = Task.detached(priority: .userInitiated) {
        var target = anchor
        func resolve(_ p: Landmark) -> SeaPair {
          sea.pair(
            at: p.point, home: p.home, limit: limit, outPass: p.outPass, homePass: p.homePass)
        }
        var result = resolve(target)
        if let distance {
          let passes = target.home ? result.homePasses : result.outwardPasses
          if let index = passes.firstIndex(where: { abs($0.nm - distance) < 1e-6 }) {
            if target.home { target.homePass = index } else { target.outPass = index }
            result = resolve(target)
          }
        }
        return (target, result)
      }
      let value = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      landmark = value.0
      pair = value.1
    }
  }

  public func dayPair(_ row: DeparturePreview, anchor: Landmark) async -> SeaPair? {
    let maps = areas
    let now = board.now
    let worker = Task.detached(priority: .utility) {
      SeaPassage.pair(
        row, series: maps.flatMap(\.forecasts), areas: maps, now: now, at: anchor.point,
        home: anchor.home,
        limit: false, outPass: anchor.outPass, homePass: anchor.homePass)
    }
    let value = await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
    return Task.isCancelled ? nil : value
  }

  public private(set) var trip: Voyage
  private var book: Personal
  private var areas: [SavedArea]
  private var board: WarningBoard
  public private(set) var version: PassageVersion
  public private(set) var revision: PassageRevision?
  public private(set) var selected = false
  public private(set) var homes = [String]()
  public private(set) var stops = [String]()
  public private(set) var loading = true
  public var clock: DepartureEntry {
    didSet {
      recalculate(
        reuse: oldValue.zone == clock.zone && oldValue.day == clock.day
          && oldValue.limit == clock.limit && oldValue.deadline == clock.deadline)
    }
  }
  public var stopZone: String? { didSet { recalculate() } }
  private var enteredSpeed: String
  public var speed: String {
    get { enteredSpeed }
    set {
      version.boat.overrideSpeed()
      enteredSpeed = newValue
      recalculate()
    }
  }

  // Fuel changes never invalidate route evidence or interrupt a field being edited.
  public var fuel: FuelInputs {
    get { version.boat.fuel }
    set {
      if newValue.rate != fuel.rate { version.boat.overrideRate() }
      version.boat.fuel = newValue
    }
  }
  public var rate: String {
    get { fuel.rate }
    set {
      version.boat.overrideRate()
      fuel.rate = newValue
    }
  }

  public func applyBoat(_ boat: TripBoat, speed: String, width: PassageWidth) {
    version.boat = boat
    version.width = width
    enteredSpeed = speed
    recalculate()
  }
  private enum Source: Hashable {
    case draft, selected
    case history(UUID)
  }
  private var sourceKey: Source {
    if let revision { return .history(revision.id) }
    return selected || !hasDraft ? .selected : .draft
  }
  private typealias Edit = (path: PassageVersion, speed: String)
  private var edits = [Source: Edit]()
  private var alternate: Edit?
  public var stay: String { didSet { recalculate() } }
  public private(set) var rows = [Date]()
  public private(set) var results = [Date: DeparturePreview]()
  public private(set) var focus: DeparturePreview?
  public private(set) var detour: DeparturePreview?
  public private(set) var searching = false
  public private(set) var message: String?
  public private(set) var showingDetour = false
  private var suggestion: DeparturePreview?
  public func showSuggestion(_ enabled: Bool) {
    guard suggestion != nil, enabled != showingDetour, let other = alternate else { return }
    alternate = (version, enteredSpeed)
    version = other.path
    enteredSpeed = other.speed
    showingDetour = enabled
    recalculate()
  }
  public var current: DeparturePreview? {
    guard var row = showingDetour ? detour : focus else { return nil }
    row.version.boat = version.boat
    return row
  }
  public var source: String {
    if showingDetour { return "Suggestion" }
    if revision != nil { return "History" }
    if selected || !hasDraft { return "Selected" }
    return "Draft"
  }
  public var hasDraft: Bool { trip.hasDraft(.out) || trip.hasDraft(.home) }
  public var replacing: Bool { hasDraft && (revision != nil || selected) }
  private var ticket = 0
  private var work: Task<Void, Never>?
  private var query: Task<Void, Never>?
  private var searchID = 0
  private var original: TripTiming?

  public init(
    _ book: Personal, areas: [SavedArea], board: WarningBoard, revision: PassageRevision? = nil
  ) throws {
    guard let voyage = book.current else { throw PlotError.invalid }
    self.book = book
    self.areas = areas
    self.board = board
    self.trip = voyage
    self.revision = revision
    let path =
      revision?.version
      ?? PassageVersion(voyage, selected: !voyage.hasDraft(.out) && !voyage.hasDraft(.home))
    version = path
    landmark = revision?.landmark ?? voyage.work?.landmark ?? voyage.revisions.last?.landmark
    original = path.timing
    clock = DepartureEntry(path.timing, now: board.now)
    enteredSpeed = path.boatSpeed
    stay = path.timing?.stay.map { String($0 / 60) } ?? ""
    locate(reset: true)
  }

  public var previous: TripTiming? { original }

  private func locate(reset: Bool) {
    close()
    loading = true
    let id = ticket
    let path = version
    work = Task {
      let lookup = Task.detached {
        (
          path.out.first.map(PortZone.candidates) ?? [],
          path.out.last.map(PortZone.candidates) ?? []
        )
      }
      let (home, stop) = await lookup.value
      guard ticket == id else { return }
      homes = home
      stops = stop
      if reset {
        let timing = path.timing
        if let timing, timing.origin != nil, timing.origin != path.out.first,
          home != [timing.homeZone].compactMap({ $0 })
        {
          clock.zone = nil
        } else if timing?.homeZone == nil && home.count == 1 {
          clock.zone = home[0]
          clock.pick(Date(timeIntervalSince1970: ceil(board.now.timeIntervalSince1970 / 60) * 60))
        }
      }
      stopZone =
        (path.timing?.stop == path.out.last ? path.timing?.stopZone : nil)
        ?? (stop.count == 1 ? stop[0] : nil)
      loading = false
      recalculate()
    }
  }
  public func switchToSelected(_ saved: Bool) {
    switchPath(saved: saved, history: nil)
  }

  public func switchToHistory(_ item: PassageRevision) {
    guard let stored = trip.revisions.first(where: { $0.id == item.id }) else { return }
    switchPath(saved: false, history: stored)
  }

  private func switchPath(saved: Bool, history: PassageRevision?) {
    edits[sourceKey] = showingDetour ? alternate : (version, enteredSpeed)
    selected = saved
    revision = history
    let path = history?.version ?? PassageVersion(trip, selected: saved)
    let previous = edits[sourceKey]
    version = previous?.path ?? path
    enteredSpeed = previous?.speed ?? path.boatSpeed
    original = path.timing
    landmark = history?.landmark ?? (saved ? trip.revisions.last?.landmark : trip.work?.landmark)
    savedReadings = false
    alternate = nil
    locate(reset: false)
  }

  private func number(_ text: String) -> Double? {
    FuelInputs.number(text)
  }
  public var timing: TripTiming {
    TripTiming(
      homeZone: clock.zone, departure: clock.instant, knots: number(speed),
      stay: number(stay).map { $0 * 60 }, deadline: clock.limit, stopZone: stopZone,
      origin: version.out.first, stop: version.out.last)
  }
  public var invalid: Bool {
    let t = timing
    return fuel.invalid || t.departure == nil || (clock.deadline != nil && t.deadline == nil)
      || (!speed.isEmpty && t.knots == nil) || (!stay.isEmpty && t.stay == nil)
  }

  public func reload(_ areas: [SavedArea], board: WarningBoard) {
    let retain = current != nil
    if expires(between: self.board.now, and: board.now) { cancelSea() }
    self.areas = areas
    self.board = board
    forecastGeneration += 1
    recalculate(refresh: retain)
  }

  public func close() {
    ticket += 1
    work?.cancel()
    cancelSearch(clear: false)
    suggestion = nil
    showingDetour = false
    detour = nil
    cancelSea()
    focus = nil
    results = [:]
  }

  func wait() async {
    var id: Int
    repeat {
      id = ticket
      await query?.value
      await work?.value
      await hit?.value
      await seaWork?.value
      await pairing?.value
    } while ticket != id
  }

  private func recalculate(reuse: Bool = false, refresh: Bool = false) {
    guard !loading else { return }
    let proposed = suggestion
    let comparing = showingDetour
    let reuse = reuse && proposed == nil
    let stored = reuse ? results : [:]
    if refresh {
      ticket += 1
      work?.cancel()
      seaWork?.cancel()
      cancelSearch(clear: false)
      refreshingComparison = true
      results = [:]
    } else {
      close()
    }
    suggestion = proposed
    showingDetour = comparing
    let id = ticket
    let input = timing
    let active: Edit = (version, enteredSpeed)
    let baseEdit = comparing ? alternate ?? active : active
    let detourEdit = comparing ? active : alternate ?? active
    let local = book
    let saved = areas
    let reports = board
    rows = clock.rows
    let day = rows
    if reuse {
      results = stored.filter { day.contains($0.key) }
      focus = input.departure.flatMap { results[$0] }
      rebuildSea()
    }
    let remaining = day.filter { results[$0] == nil && $0 != input.departure }
    let dates: [Date?] =
      (focus == nil || refresh ? [input.departure] : []) + remaining.map(Optional.some)
    guard !dates.isEmpty else { return }
    work = Task {
      // Resolve the chosen row first. Never wait for a whole day's scans to step.
      for date in dates {
        guard !Task.isCancelled, ticket == id else { return }
        let worker = Task.detached(priority: date == input.departure ? .userInitiated : .utility) {
          func check(_ edit: Edit, proposal: Course? = nil) throws -> DeparturePreview {
            let choice = TripTiming(
              homeZone: input.homeZone, departure: date, knots: FuelInputs.number(edit.speed),
              stay: input.stay, deadline: input.deadline, stopZone: input.stopZone,
              origin: input.origin, stop: input.stop)
            return try DeparturePreview(
              local, version: edit.path, timing: choice, areas: saved, board: reports,
              retaining: proposal, incomplete: proposal != nil && proposed?.incomplete == true)
          }
          let base = try check(baseEdit)
          let alternative = try proposed.map { try check(detourEdit, proposal: $0.proposal) }
          return (base, alternative)
        }
        let result = await withTaskCancellationHandler {
          await worker.result
        } onCancel: {
          worker.cancel()
        }
        guard ticket == id else { return }
        switch result {
        case .success(let value):
          if date == input.departure {
            focus = value.0
            detour = value.1
            rebuildSea()
          }
          if let date { results[date] = comparing ? value.1 : value.0 }
        case .failure:
          if date == input.departure { cancelSea() }
          message = "Checks unavailable. Retry comparison."
        }
      }
    }
  }

  public func cancelSearch(clear: Bool = true) {
    searchID += 1
    query?.cancel()
    searching = false
    if clear, suggestion != nil {
      if showingDetour, let alternate {
        version = alternate.path
        enteredSpeed = alternate.speed
      }
      alternate = nil
      showingDetour = false
      suggestion = nil
      detour = nil
      recalculate()
    }
    message = nil
  }

  public func search(_ side: Course, leg: Int? = nil) {
    guard let focus = current else { return }
    query?.cancel()
    searchID += 1
    message = nil
    searching = true
    let id = searchID
    let local = book
    let saved = areas
    let reports = board
    query = Task {
      let worker = Task.detached(priority: .userInitiated) {
        try DeparturePreview(
          local, version: focus.version, timing: focus.timing, areas: saved, board: reports,
          suggesting: side, leg: leg)
      }
      let result = await withTaskCancellationHandler {
        await worker.result
      } onCancel: {
        worker.cancel()
      }
      guard searchID == id else { return }
      searching = false
      switch result {
      case .success(let value):
        if !showingDetour { alternate = (version, enteredSpeed) }
        suggestion = value
        var path = value.version
        path.boat = version.boat
        version = path
        showingDetour = true
        recalculate()
      case .failure(let error):
        message =
          (error as? SuggestionFailure)?.message ?? "Search incomplete. Edit points or retry."
      }
    }
  }
}
