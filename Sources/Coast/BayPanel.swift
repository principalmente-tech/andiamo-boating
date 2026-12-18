import Foundation

#if canImport(Darwin)
  import Observation
#endif

extension BaySetup {
  func route(_ link: StopLink, areas: [SavedArea], board: WarningBoard) throws -> BayRoute {
    if let diversion { return try diversion.route(link, areas: areas, board: board) }
    guard let start else { throw PlotError.invalid }
    let t = timing
    let input = TripTiming(
      homeZone: t.homeZone, departure: t.departure, knots: t.knots, stay: t.stay,
      deadline: t.deadline, stopZone: zones[link.water], origin: start, stop: link.water)
    return try BayRoute(
      start: start, home: home, stop: link, original: original, fresh: fresh, timing: input,
      width: width, boat: boat, areas: areas, board: board)
  }
}

private struct BayCheck: Sendable {
  let id: String
  var route: BayRoute?
  var reason: String?
  var invalid = false
  var fit = [String]()
  var shelter: VisitShelter?

  init(_ stop: Stop, point: Point, setup: BaySetup, areas: [SavedArea], board: WarningBoard) {
    id = stop.id
    do {
      try BayRoute.checkWater(point, width: setup.width, areas: areas, board: board)
    } catch {
      invalid = true
      reason = (error as? StopError)?.reason ?? "Check point again"
      return
    }
    if setup.start != nil {
      let link = StopLink(id: id, label: stop.name, place: stop.point, water: point)
      do {
        let result = try setup.route(link, areas: areas, board: board)
        route = result
        shelter = VisitShelter(stop: stop, point: point, timing: result.timing, visit: result.visit)
      } catch {
        reason = (error as? StopError)?.reason ?? "Search incomplete · Retry"
      }
    } else {
      reason = "Choose a water start"
    }
    fit = StopFit.lines(
      stop: stop, point: point, areas: areas, boat: setup.boat, width: setup.width,
      approach: route?.out, now: board.now)
  }
}

#if canImport(Darwin)
  @Observable
#endif
@MainActor public final class BayPanel {
  public var scope: BayScope { didSet { refresh(reset: false) } }
  public var setup: BaySetup { didSet { refresh(reset: true) } }
  public private(set) var picked: Stop?
  public var checked = Set<String>()
  public private(set) var hits = [BayHit]()
  public private(set) var coverage = ""
  public private(set) var pending = Set<String>()
  public private(set) var failures = [String: String]()
  public private(set) var routes = [String: BayRoute]()
  public private(set) var changed = Set<String>()
  public private(set) var fit = [String: [String]]()
  public private(set) var shelter = [String: VisitShelter]()
  public private(set) var water = [String: Point]()
  public private(set) var reference: DeparturePreview?
  public private(set) var busy = false
  public private(set) var homes = [String]()
  public private(set) var generation = UUID()
  public private(set) var startError: String?
  public var hasDraft: Bool {
    book.current?.hasDraft(.out) == true || book.current?.hasDraft(.home) == true
  }
  public var source: String { setup.selected ? "Selected" : "Draft" }
  public var canSwitch: Bool { hasDraft && book.current?.outbound.isEmpty == false }
  private var book: Personal
  private var chart: Snapshot
  private var areas: [SavedArea]
  private var board: WarningBoard
  private var index: StopIndex?
  private var previous = [String: BayRoute]()
  private var associations = [String: Stop]()
  private var work: Task<Void, Never>?
  private var closed = false
  private var validity = BayValidity()

  public init(
    book: Personal, chart: Snapshot, areas: [SavedArea], board: WarningBoard, scope: BayScope
  ) {
    self.book = book
    self.chart = chart
    self.areas = areas
    self.board = board
    self.scope = scope
    let draft = book.current?.hasDraft(.out) == true || book.current?.hasDraft(.home) == true
    setup = BaySetup(book.current, selected: !draft, now: board.now)
    refresh(reset: true)
  }

  public func switchSource() {
    guard canSwitch else { return }
    setup = BaySetup(book.current, selected: !setup.selected, now: board.now)
  }

  public func reload(book: Personal, chart: Snapshot, areas: [SavedArea], board: WarningBoard) {
    let reset =
      self.book.passageID != book.passageID
      || self.book.current?.work?.generation != book.current?.work?.generation
    self.book = book
    self.chart = chart
    self.areas = areas
    self.board = board
    checked = []
    index = nil
    hits = []
    reference = nil
    if reset && setup.diversion == nil {
      setup = BaySetup(book.current, selected: !hasDraft, now: board.now)
    } else {
      refresh(reset: true)
    }
  }

  public func stop(_ id: String) -> Stop? {
    if picked?.id == id { return picked }
    return index?.stops.first { $0.id == id && !$0.reference }
  }

  public func pick(_ point: Point) -> Stop? {
    guard !closed, setup.diversion != nil else { return nil }
    if let old = picked {
      associations[old.id] = nil
      water[old.id] = nil
      routes[old.id] = nil
      failures[old.id] = nil
      fit[old.id] = nil
      shelter[old.id] = nil
      previous[old.id] = nil
    }
    picked = Stop(gem: Gem(name: "Chart point", point: point))
    refresh(reset: false)
    return picked
  }
  public func group(_ id: String) -> BayGroup {
    if pending.contains(id) { return .pending }
    let route = routes[id]
    return scope.group(nm: route?.schedule.outNM, knots: route?.timing.knots)
  }
  public func rows(_ group: BayGroup) -> [BayHit] { hits.filter { self.group($0.id) == group } }
  public func confirmChecked() {
    for hit in hits where checked.contains(hit.id) {
      if let point = hit.stop.preferredWater ?? hit.stop.waterCandidate {
        assign(hit.stop, point)
      }
    }
    checked = []
    refresh(reset: false)
  }
  public func confirm(_ id: String, at point: Point) {
    guard let stop = stop(id) else { return }
    checked.remove(id)
    assign(stop, point)
    refresh(reset: false)
  }
  private func assign(_ stop: Stop, _ point: Point) {
    let id = stop.id
    guard stop.waterCandidate != nil || point != stop.point else {
      routes[id] = nil
      fit[id] = nil
      water[id] = nil
      shelter[id] = nil
      failures[id] = "Choose a separate boat point away from the listing"
      return
    }
    associations[id] = stop
    water[id] = point
    failures[id] = nil
    previous[id] = routes[id] ?? previous[id]
    routes[id] = nil
    fit[id] = nil
    shelter[id] = nil
  }

  public func close() {
    validity.cancel()
    closed = true
    generation = UUID()
    work?.cancel()
    work = nil
    pending = []
    busy = false
  }
  func settled() async { await work?.value }

  private func refresh(reset: Bool) {
    guard !closed else { return }
    validity.cancel()
    validity = BayValidity()
    work?.cancel()
    generation = UUID()
    let ticket = generation
    if reset {
      previous.merge(routes) { _, new in new }
      routes = [:]
      fit = [:]
      shelter = [:]
      changed = []
      startError = nil
      if reference?.version != setup.original { reference = nil }
      for id in water.keys { failures[id] = nil }
    }
    pending = Set(water.keys.filter { routes[$0] == nil })
    busy = true
    let scope = scope
    let setup = setup
    let book = book
    let chart = chart
    let areas = areas
    let board = board
    let cache = index
    let prior = reference
    work = Task {
      let job = Task.detached(priority: .userInitiated) {
        let catalog = cache ?? StopIndex(snapshot: chart, gems: book.gems, now: board.now)
        let list = scope.search(catalog)
        let homes = setup.home.map(PortZone.candidates) ?? []
        let base =
          prior
          ?? setup.original.flatMap { version in
            try? DeparturePreview(
              book, version: version,
              timing: version.timing ?? TripTiming(homeZone: nil, departure: nil, knots: nil),
              areas: areas, board: board)
          }
        var problemText: String?
        if let start = setup.start {
          do {
            try BayRoute.checkWater(start, width: setup.width, areas: areas, board: board)
          } catch let problem as StopError { problemText = problem.reason } catch {
            problemText = "Check the start again"
          }
        }
        return (catalog, list, catalog.coverage(scope.bounds), homes, base, problemText)
      }
      let result = await withTaskCancellationHandler {
        await job.value
      } onCancel: {
        job.cancel()
      }
      guard ticket == generation else { return }
      (index, hits, coverage, homes, reference, startError) = result
      checked.formIntersection(hits.map(\.id))
      busy = false
      var requests = [(Stop, Point)]()
      for id in pending.sorted() {
        guard let current = stop(id), let old = associations[id], let point = water[id],
          current.point == old.point, current.name == old.name,
          current.listingIDs == old.listingIDs,
          current.roles == old.roles, current.gem == old.gem,
          current.feature?.paths == old.feature?.paths,
          current.feature?.identifiers == old.feature?.identifiers,
          current.waterCandidate == old.waterCandidate
        else {
          failures[id] = "Listing changed · Confirm the point again"
          water[id] = nil
          pending.remove(id)
          continue
        }
        requests.append((current, point))
      }
      // Limit simultaneous corridor searches while publishing each result independently.
      await withTaskGroup(of: BayCheck.self) { group in
        var iterator = requests.makeIterator()
        for _ in 0..<min(2, requests.count) {
          if let (stop, point) = iterator.next() {
            group.addTask { BayCheck(stop, point: point, setup: setup, areas: areas, board: board) }
          }
        }
        while let check = await group.next() {
          guard ticket == generation else {
            group.cancelAll()
            return
          }
          receive(check)
          if let (stop, point) = iterator.next() {
            group.addTask { BayCheck(stop, point: point, setup: setup, areas: areas, board: board) }
          }
        }
      }
    }
  }

  private func receive(_ check: BayCheck) {
    let id = check.id
    pending.remove(id)
    failures[id] = check.reason
    if check.invalid { water[id] = nil }
    if let old = previous[id], let next = check.route,
      old.out.path != next.out.path || old.back.path != next.back.path
    {
      changed.insert(id)
    }
    routes[id] = check.route
    fit[id] = check.fit
    shelter[id] = check.shelter
  }

  public func offer(_ id: String) throws -> BayHandoff {
    guard !closed, !busy, setup.standard, !setup.invalid, let route = routes[id],
      route.out.canReview, route.stop.water == water[id]
    else { throw PlotError.invalid }
    return BayHandoff(
      validity: validity, setup: setup, route: route, book: book, areas: areas, board: board)
  }
}
