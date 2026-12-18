import Foundation

public actor ChartEngine {
  private let store: any ChartStore
  private let transport: any RangeTransport
  private let clock: @Sendable () -> Date
  private let sources: [Source]
  private var generation = 0
  private var persisted: Snapshot?

  public init(
    directory: URL = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Andiamo"),
    store: (any ChartStore)? = nil, transport: any RangeTransport = HTTPTransport(),
    clock: @escaping @Sendable () -> Date = { Date() }, sources: [Source] = Source.registry
  ) {
    self.store = store ?? LocalStore(directory: directory)
    self.transport = transport
    self.clock = clock
    self.sources = sources
  }

  public func restore() -> Snapshot {
    do {
      var chart = try store.read()
      let expired = chart.expires.map { $0 <= clock() } ?? false
      let withdrawn =
        chart.area != nil
        && [Meaning.display, .original].contains { meaning in
          !sources.contains { $0.meaning == meaning && $0.enabled && $0.rights.contains(.retain) }
        }
      if expired || withdrawn {
        chart.features = []
        chart.holes = chart.area?.cells ?? []
        chart.messages = [expired ? CoastError.expired.rawValue : CoastError.unsupported.rawValue]
        chart.validateView()
      }
      if !withdrawn && chart.area != nil && chart.expires == nil
        && !chart.messages.contains("Incomplete · Saved detail missing")
      {
        persisted = chart
      }
      return chart
    } catch {
      var fallback = Snapshot()
      fallback.messages = ["Saved chart unavailable · Overview only"]
      return fallback
    }
  }
  public func save(_ chart: Snapshot) throws {
    generation += 1
    if let previous = persisted, let local = store as? LocalStore,
      previous.area == chart.area, previous.holes == chart.holes,
      previous.features == chart.features, previous.revisions == chart.revisions
    {
      try local.updateView(chart)
    } else {
      try store.write(chart)
    }
    persisted = chart
  }
  public typealias Extractor = @Sendable ([Bounds], any RangeTransport, Date) async throws -> Layer

  public func prepare(_ snapshot: Snapshot, display: Extractor, original: Extractor) async throws
    -> Snapshot
  {
    generation += 1
    let ticket = generation
    let start = clock()
    guard let area = snapshot.selection, area.supported else { throw CoastError.unsupported }
    for meaning in [Meaning.display, .original] {
      guard
        sources.contains(where: {
          $0.eligible(
            area, meaning: meaning, interval: DateInterval(start: start, duration: 0),
            maximumStep: meaning == .display ? 2.2 : 0)
        })
      else { throw CoastError.unsupported }
    }
    let cells = area.cells
    try Task.checkCancellation()
    let map = try await display(cells, transport, start)
    try Task.checkCancellation()
    guard ticket == generation else { throw CancellationError() }
    guard !map.covered.isEmpty else { throw CoastError.unsupported }
    guard map.features.allSatisfy({ $0.measurement == nil }) else { throw CoastError.invalid }
    let coast = try await original(cells, transport, start)
    try Task.checkCancellation()
    guard ticket == generation else { throw CancellationError() }
    let verified = Set(map.covered).intersection(coast.covered)
    guard !verified.isEmpty else { throw CoastError.unsupported }
    let requested = Set(cells)
    guard requested.isSuperset(of: map.covered), requested.isSuperset(of: coast.covered),
      !map.revision.isEmpty, !coast.revision.isEmpty
    else {
      throw CoastError.invalid
    }
    var objects = [String: Feature]()
    for feature in map.features + coast.features {
      try Task.checkCancellation()
      guard let box = feature.footprint, !feature.id.isEmpty else { throw CoastError.invalid }
      if !area.intersects(box) || !verified.contains(where: box.intersects) { continue }
      if let other = objects[feature.id], other != feature { throw CoastError.mixed }
      objects[feature.id] = feature
    }
    var next = snapshot
    next.area = area
    next.holes = cells.filter { !verified.contains($0) }
    next.revisions = [map.revision, coast.revision]
    next.downloaded = clock()
    next.issue = nil
    next.expires = nil
    next.features = objects.values.sorted { $0.id < $1.id }
    next.messages = map.gaps + coast.gaps
    if !next.holes.isEmpty {
      next.messages.insert("Incomplete · Detail missing in hatched areas", at: 0)
    }
    if coast.features.isEmpty {
      next.messages.append("No mapped features returned · Water conditions unknown")
    }
    next.validateView()
    return next
  }
}

extension ChartEngine {
  public func download(_ snapshot: Snapshot) async throws -> Snapshot {
    try await prepare(
      snapshot, display: { try await extractPM($0, transport: $1, date: $2) },
      original: { cells, transport, _ in try await extractRaw(cells, transport: transport) })
  }
}
