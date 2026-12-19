import Foundation

public enum DownloadState: String, Codable, Sendable {
  case queued = "Queued"
  case running = "Updating"
  case verifying = "Checking saved detail"
  case paused = "Paused"
  case mobile = "Paused on mobile data"
  case constrained = "Paused on a limited connection"
  case approval = "More data needed"
  case restart = "Archive changed or unavailable"
  case partial = "Incomplete · Original kept"
  case failed = "Update stopped"
}

public struct Download: Codable, Identifiable, Sendable {
  public let id: UUID
  public let target: UUID
  public let replacement: Bool
  public let name: String
  public let bounds: Bounds
  public let window: RequestWindow
  public let started: Date
  public let estimate: Estimate
  public var limit: Int
  public var state = DownloadState.queued
  public var message = ""
  public var stats = PieceStats()
  var forecast: ForecastAttempt?
  public var forecastsOnly: Bool { forecast?.only == true }
  var forecastAllowance: Int { forecast?.allowance ?? 0 }
  var grid: SeabedAttempt?
  public var seabedOnly: Bool { grid?.only == true }
  var gridAllowance: Int { grid?.allowance ?? 0 }
  var tide: TideAttempt?
  public var tidesOnly: Bool { tide?.only == true }
  var tideAllowance: Int { tide?.allowance ?? 0 }
  var chartBytes: Int { stats.bytes - (tide?.bytes ?? 0) }
  var warningAllowance: Int?
  var warningAttempted: Bool?
  public var reservedWarnings: Int { warningAllowance ?? 0 }
  var mobile = false
  var layers: [Supplement]
  var display, original: Extraction?
  public var revised: Int {
    let reserved = reservedWarnings + tideAllowance + gridAllowance + forecastAllowance
    return max(
      stats.required + reserved, stats.projected + reserved, limit, tide?.needed ?? 0,
      forecast?.needed ?? 0)
  }
  public var remaining: Int { max(0, revised - stats.bytes - reservedWarnings) }
}

struct Extraction: Codable {
  let revision: String
  let covered: [Bounds]
  let gaps: [String]
  let retrieved: Date
  init(_ layer: Layer, at date: Date) {
    revision = layer.revision
    covered = layer.covered
    gaps = layer.gaps
    retrieved = date
  }
}

public actor Downloads {
  let store: LocalStore
  let transport: any RangeTransport
  let display, original: ChartEngine.Extractor
  let now: @Sendable () -> Date
  let sources: @Sendable () -> [Source]
  let link: @Sendable () -> TransferLink
  let available: @Sendable () -> Int
  public internal(set) var jobs = [Download]()
  public private(set) var areas = [SavedArea]()
  public private(set) var personal = Personal()
  let forecastsEnabled: Bool
  lazy var checkHTTP = CheckHTTP(
    directory: store.directory.appendingPathComponent("checks"), now: now)
  var warningFlights = [WarningScope: UUID]()
  var releaseTransport: WarningTransport = warningGET
  var releaseGeneration: UUID?
  var polling = RefreshState()
  let forecastTransport: WarningTransport
  let seabedEnabled: Bool
  var gridTransport: WarningTransport = warningGET
  let tidesEnabled: Bool
  let tideFetch: (@Sendable () async throws -> Data)?
  let allowsTide: @Sendable (TideRight) -> Bool
  var tideIndex: TideIndex?
  var tideRetry: RecordFile<Date> {
    RecordFile(url: store.directory.appendingPathComponent("tide-retry"))
  }
  private var tideMeter: ResponseMeter?
  let warningsEnabled: Bool
  var warningLog = WarningLog()
  var warningReadFailed = false
  var manualWarnings = [UUID: Task<Void, Never>]()
  var warningTransport: WarningTransport = warningGET
  private(set) var hot = false
  private(set) var lowPower = false
  var conserving: Bool { hot || lowPower }
  var bulkPriority: TaskPriority { lowPower ? .background : .utility }
  var running: Task<Void, Never>?
  var active: UUID?
  private var pieces: Pieces?
  private(set) var opened = false
  public private(set) var notice: String?
  public private(set) var revision = 0
  var journal: RecordFile<[Download]> {
    RecordFile(url: store.directory.appendingPathComponent("queue"))
  }
  private var records: RecordFile<Personal> {
    RecordFile(url: store.directory.appendingPathComponent("personal"))
  }
  private var urgent = [Supplement]()
  private var restrictionsFile: RecordFile<[Supplement]> {
    RecordFile(url: store.directory.appendingPathComponent("restrictions"))
  }
  func mandatoryNotices() -> [Notice] {
    urgent.flatMap { layer -> [Notice] in
      guard layer.permitted, layer.compatible, layer.failure == nil,
        let title = layer.urgent, (layer.valid?.end ?? .distantFuture) > now()
      else { return [] }
      return layer.items.filter(\.prohibited).map { feature in
        let shapes =
          feature.polygons.map(NoticeShape.polygon) + feature.lines.map(NoticeShape.line)
          + feature.positions.map(NoticeShape.point)
        return Notice(
          authority: layer.subject, series: layer.revision, identifier: feature.id,
          issued: layer.issue ?? layer.downloaded, start: layer.valid?.start ?? layer.downloaded,
          end: layer.valid?.end, kind: .closure, title: title, wording: feature.name ?? "",
          scope: layer.subject, credit: layer.revision, shapes: shapes)
      }
    }
  }
  public func restrictions() -> [String] {
    let time = now()
    return Array(
      Set(
        urgent.compactMap { item -> String? in
          guard item.permitted, item.compatible, item.failure == nil,
            item.valid.map({ $0.start <= time && time < $0.end }) ?? true
          else { return nil }
          return item.urgent
        })
    ).sorted()
  }

  private var stage: URL { store.directory.appendingPathComponent("staging") }
  private func folder(_ id: UUID) -> URL { stage.appendingPathComponent(id.uuidString) }
  private func candidate(_ id: UUID) -> RecordFile<Snapshot> {
    RecordFile(url: folder(id).appendingPathComponent("candidate"))
  }

  public init(
    directory: URL, transport: any RangeTransport = HTTPTransport(),
    now: @escaping @Sendable () -> Date = { Date() },
    sources: @escaping @Sendable () -> [Source] = { Source.registry },
    warningsEnabled: Bool = false,
    tidesEnabled: Bool = false,
    seabedEnabled: Bool = false,
    forecastsEnabled: Bool = false,
    forecastTransport: @escaping WarningTransport = warningGET,
    tideFetch: (@Sendable () async throws -> Data)? = nil,
    tideAllowed: @escaping @Sendable (TideRight) -> Bool = { _ in true },
    link: @escaping @Sendable () -> TransferLink = { .wifi },
    available: (@Sendable () -> Int)? = nil,
    display: @escaping ChartEngine.Extractor = { try await extractPM($0, transport: $1, date: $2) },
    original: @escaping ChartEngine.Extractor = { cells, transport, _ in
      try await extractRaw(cells, transport: transport)
    }
  ) {
    store = LocalStore(directory: directory)
    self.transport = transport
    self.display = display
    self.original = original
    self.now = now
    self.sources = sources
    self.warningsEnabled = warningsEnabled
    self.tidesEnabled = tidesEnabled
    self.seabedEnabled = seabedEnabled
    self.forecastsEnabled = forecastsEnabled
    self.forecastTransport = forecastTransport
    self.tideFetch = tideFetch
    self.allowsTide = { Ticon.permitted($0) && tideAllowed($0) }
    self.link = link
    self.available =
      available ?? {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return (attrs?[.systemFreeSize] as? NSNumber)?.intValue ?? 0
      }
  }

  public func open() throws {
    guard !opened else { return }
    try refresh()
    urgent = try restrictionsFile.read() ?? []
    personal = try records.read() ?? Personal()
    loadRefreshPreference()
    jobs = try journal.read() ?? []
    jobs.removeAll { job in
      areas.contains { $0.chart.request?.attempt == job.id || $0.forecastRevision == job.id }
        || (job.replacement && !areas.contains { $0.id == job.target })
    }
    for i in jobs.indices {
      jobs[i].mobile = false
      // A crash during an unmetered response conservatively spends the full
      // reservation. A retry still has to fit the approved transfer budget.
      if var tide = jobs[i].tide, tide.pending {
        tide.pending = false
        tide.bytes += Ticon.bytes
        jobs[i].tide = tide
        jobs[i].stats = PieceStats().including(tide)
      }
      do {
        if let stats = try Pieces.savedStats(directory: folder(jobs[i].id)),
          stats.bytes > jobs[i].chartBytes
        {
          jobs[i].stats = stats.including(jobs[i].tide)
        }
      } catch {
        jobs[i].state = .restart
        jobs[i].message = "Saved progress could not be verified."
      }
      if [.queued, .running, .verifying].contains(jobs[i].state) { jobs[i].state = .paused }
    }
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    clean()
    if warningsEnabled { loadWarnings() }
    cleanGrid()
    if tidesEnabled { loadTides() }
    opened = true
  }

  private func clean() {
    let files = FileManager.default
    for url in (try? files.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)) ?? [] {
      if let id = UUID(uuidString: url.lastPathComponent), !jobs.contains(where: { $0.id == id }),
        active != id
      {
        try? files.removeItem(at: url)
      }
    }
  }

  func refresh() throws {
    let permitted = [Meaning.display, .original].allSatisfy { meaning in
      sources().contains { $0.meaning == meaning && $0.enabled && $0.rights.contains(.retain) }
    }
    areas = try store.library(now: now(), permitted: permitted)
    attachReleases(&areas)
    if forecastsEnabled {
      for i in areas.indices { areas[i] = loadForecasts(areas[i]) }
    }
    revision += 1
  }
  public func chart(_ view: Snapshot) -> Snapshot {
    var next = view
    next.combine(areas, now: now())
    return next
  }
  public func view() throws -> Snapshot { try store.view() }
  public func saveView(_ view: Snapshot) throws { try store.updateView(view) }
  // A confirmation may outlive a library edit made from another window.
  func latestPersonal() throws -> Personal {
    guard opened else { throw CoastError.storage }
    return try records.read() ?? Personal()
  }

  public func savePersonal(_ value: Personal) throws {
    guard opened else { throw CoastError.storage }
    if personal.plans.contains(where: { old in !value.plans.contains(where: { $0.id == old.id }) })
    {
      try store.protectGuidance(in: value)
    }
    try records.write(value)
    if personal.current?.work?.generation != value.current?.work?.generation
      || personal.passageID != value.passageID
    {
      cancelRefresh()
    }
    personal = value
    revision += 1
  }
  public func releasePin(_ id: UUID) throws {
    guard opened, !personal.pins(id) else { throw CoastError.invalid }
    try store.releasePin(id)
    try refresh()
  }
  public func rename(_ id: UUID, name: String) throws {
    try store.rename(id, name: name)
    try refresh()
  }
  public func remove(_ id: UUID, recoveryOnly: Bool = false) throws {
    guard opened,
      recoveryOnly
        || (!personal.pins(id) && areas.first(where: { $0.id == id })?.pinnedChart == nil)
    else { throw CoastError.invalid }
    if !recoveryOnly {
      cancelRefresh()
      cancelWarnings(id)
      for job in jobs where job.target == id { try discard(job.id) }
    }
    try store.remove(id, recoveryOnly: recoveryOnly, pinned: personal.pins(id))
    if !recoveryOnly { removeForecasts(id) }
    if !recoveryOnly && warningsEnabled {
      warningLog.checks.removeAll { $0.area == id }
      saveWarnings()
    }
    try refresh()
    cleanGrid()
    cleanTides()
  }

  public func freeSpace() -> Int { available() }
  public func connection() -> TransferLink { link() }
  private var reported: [Download] {
    var reported = jobs
    for i in reported.indices {
      reported[i].stats = reported[i].stats.includingGrid(reported[i].grid).includingForecast(
        reported[i].forecast)
    }
    return reported
  }
  public func progress() async -> [Download] {
    if let active, let pieces {
      let stats = await pieces.stats()
      if self.active == active, let index = jobs.firstIndex(where: { $0.id == active }) {
        if stats.bytes >= jobs[index].chartBytes {
          if let tideMeter {
            var progress = reported
            var tide = jobs[index].tide
            tide?.bytes += tideMeter.bytes
            progress[index].stats = stats.including(tide).includingGrid(jobs[index].grid)
            return progress
          }
          jobs[index].stats = stats.including(jobs[index].tide)
        }
      }
    }
    return reported
  }

  private func check(_ bounds: Bounds) throws {
    guard bounds.supported,
      [Meaning.display, .original].allSatisfy({ meaning in
        sources().contains {
          $0.eligible(
            bounds, meaning: meaning, interval: DateInterval(start: now(), duration: 0),
            maximumStep: meaning == .display ? 2.2 : 0)
        }
      })
    else { throw CoastError.unsupported }
  }

  @discardableResult public func enqueue(
    _ bounds: Bounds, window: RequestWindow, replacing: UUID? = nil,
    layers: [Supplement] = [], mobile: Bool = false
  ) throws -> UUID {
    try check(bounds)
    let old = areas.first { $0.id == replacing }
    guard opened, window.valid, replacing == nil || old != nil,
      !jobs.contains(where: { $0.target == replacing })
    else { throw CoastError.invalid }
    let id = UUID()
    var dates = window
    dates.attempt = id
    let estimate = estimate(bounds, window: dates, layers: layers)
    var job = Download(
      id: id, target: replacing ?? UUID(), replacement: old != nil,
      name: old?.name ?? bounds.suggestedName, bounds: bounds, window: dates, started: now(),
      estimate: estimate, limit: estimate.high, layers: layers)
    // Valid local restrictions apply independently of the base map transaction.
    let incoming = layers.filter {
      $0.urgent != nil && $0.failure == nil && $0.bounds.supported && $0.permitted && $0.compatible
    }
    if !incoming.isEmpty {
      let existing = urgent.filter { ($0.valid?.end ?? .distantFuture) > now() }
      let updated = Array(Set(existing + incoming))
      try restrictionsFile.write(updated)
      urgent = updated
    }
    if warningsEnabled {
      if let replacing { cancelWarnings(replacing) }
      job.warningAllowance = WarningBudget(bounds).bytes
    }
    if tidesEnabled { job.tide = TideAttempt(only: false, allowance: tideCost()) }
    if seabedEnabled {
      job.grid = SeabedAttempt(only: false, allowance: Estimate(seabed: bounds).high)
    }
    if forecastsEnabled {
      job.forecast = ForecastAttempt(forecastQuote(bounds, window: dates), only: false)
    }
    job.mobile = mobile
    try commit(jobs + [job])
    pump()
    return id
  }

  public func enqueueSeabed(_ id: UUID) throws {
    guard opened, seabedEnabled, let area = areas.first(where: { $0.id == id }),
      let bounds = area.chart.area,
      !jobs.contains(where: { $0.target == id })
    else { throw CoastError.invalid }
    let cost = Estimate(seabed: bounds)
    let job = Download(
      id: UUID(), target: id, replacement: true, name: area.name, bounds: bounds,
      window: area.chart.request ?? RequestWindow(now()), started: now(), estimate: cost,
      limit: cost.high,
      grid: SeabedAttempt(only: true, allowance: cost.high), layers: [])
    try commit(jobs + [job])
    pump()
  }

  func reserveGrid(_ id: UUID) throws {
    let i = try index(id)
    jobs[i].grid?.sent += 1
    jobs[i].grid?.bytes += SeabedTile.bytes
    try journal.write(jobs)
  }

  func receivedGrid(_ id: UUID, count: Int) throws {
    guard count <= SeabedTile.bytes else { throw CoastError.invalid }
    let i = try index(id)
    jobs[i].grid?.bytes -= SeabedTile.bytes - count
  }

  public func enqueueTides(_ id: UUID) throws {
    guard opened, tidesEnabled, let area = areas.first(where: { $0.id == id }),
      let bounds = area.chart.area, !jobs.contains(where: { $0.target == id })
    else { throw CoastError.invalid }
    let estimate = tideEstimate()
    let job = Download(
      id: UUID(), target: id, replacement: true, name: area.name, bounds: bounds,
      window: area.chart.request ?? RequestWindow(now()), started: now(), estimate: estimate,
      limit: estimate.high, tide: TideAttempt(only: true, allowance: estimate.high), layers: [])
    try commit(jobs + [job])
    pump()
  }

  public func estimate(_ bounds: Bounds, window: RequestWindow, layers: [Supplement] = [])
    -> Estimate
  {
    let hours = Int(min(1_000_000, max(0, ceil(window.end.timeIntervalSince(window.start) / 3600))))
    let extras = layers.filter { $0.permitted && $0.compatible }
    let retained =
      ((try? FileManager.default.attributesOfItem(
        atPath: store.directory.appendingPathComponent("chart.sqlite").path)[.size]) as? NSNumber)?
      .intValue ?? 0
    let warnings = WarningBudget(bounds)
    let grid = seabedEnabled ? Estimate(seabed: bounds) : nil
    let forecast = forecastsEnabled ? forecastQuote(bounds, window: window).estimate : nil
    let saved =
      retained + retainedGridBytes + (tideIndex?.fileBytes ?? 0) + (forecast?.retained ?? 0)
    return Estimate(
      bounds: bounds, retained: saved,
      extraBytes: (forecast?.high ?? 0) + tideCost() + (grid?.high ?? 0)
        + (warningsEnabled ? warnings.bytes : 0)
        + extras.reduce(0) { $0 + hours * max(0, min($1.bytesPerHour, 1_000_000_000)) },
      extraRequests: (forecast?.requests ?? 0) + (grid?.requests ?? 0) + (tideCost() > 0 ? 1 : 0)
        + (warningsEnabled ? warnings.requests : 0)
        + extras.reduce(0) { $0 + hours * max(0, min($1.requestsPerHour, 1_000_000)) },
      forecast: forecast)
  }

  public func setPower(low: Bool, hot: Bool) {
    guard self.hot != hot || lowPower != low else { return }
    let wasConserving = conserving
    self.hot = hot
    lowPower = low
    if wasConserving != conserving && !polling.manual { cancelRefresh() }
    guard hot, opened else { return }
    running?.cancel()
    // Stop the in-memory queue even if persisting the pause fails. Recovery
    // also requires a tap for any job that was active at process death.
    jobs = holdingBulk(jobs)
    do { try journal.write(jobs) } catch { notice = CoastError.storage.rawValue }
  }

  private func holdingBulk(_ pending: [Download]) -> [Download] {
    guard hot else { return pending }
    var held = pending
    for i in held.indices where [.queued, .running, .verifying].contains(held[i].state) {
      held[i].state = .paused
      held[i].mobile = false
      held[i].message = "Paused for heat. Resume after the phone cools."
    }
    return held
  }

  func commit(_ pending: [Download]) throws {
    let next = holdingBulk(pending)
    try journal.write(next)
    jobs = next
  }
  func index(_ id: UUID) throws -> Int {
    guard let i = jobs.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
    return i
  }
  public func discard(_ id: UUID) throws {
    try commit(jobs.filter { $0.id != id })
    if active == id { running?.cancel() }
    clean()
    cleanTides()
  }
  public func pause(_ id: UUID) throws {
    var next = jobs
    let i = try index(id)
    guard [.running, .queued, .verifying].contains(next[i].state) else { return }
    next[i].state = .paused
    if active == id { running?.cancel() }
    try commit(next)
  }
  public func suspend() throws {
    cancelRefresh()
    running?.cancel()
    for task in manualWarnings.values { task.cancel() }
    warningFlights.removeAll()
    var next = jobs
    for i in next.indices where [.queued, .running, .verifying].contains(next[i].state) {
      next[i].state = .paused
    }
    jobs = next
    try commit(next)
  }
  public func resume(_ id: UUID, approve: Bool = false, mobile: Bool = false) throws {
    guard !hot else { return }
    var next = jobs
    let i = try index(id)
    let job = next[i]
    guard ![.running, .verifying, .restart].contains(job.state), job.state != .approval || approve
    else { throw CoastError.invalid }
    if approve {
      if job.forecast?.needed != nil {
        next[i].forecast?.allowance += job.revised - job.limit
        next[i].forecast?.needed = nil
      }
      next[i].limit = job.revised
    }
    next[i].mobile = mobile
    next[i].message = ""
    next[i].state = .queued
    try commit(next)
    pump()
  }
  public func restart(_ id: UUID) throws {
    guard !hot else { return }
    let job = jobs[try index(id)]
    guard job.state == .restart else { throw CoastError.invalid }
    if job.forecastsOnly {
      try discard(id)
      try enqueueForecasts(job.target, window: job.window.fresh(now()))
      return
    }
    if job.seabedOnly {
      try discard(id)
      try enqueueSeabed(job.target)
      return
    }
    if job.tidesOnly {
      try discard(id)
      try enqueueTides(job.target)
      return
    }
    try check(job.bounds)
    try discard(id)
    try enqueue(
      job.bounds, window: job.window.fresh(now()), replacing: job.replacement ? job.target : nil,
      layers: job.layers)
  }
  public func saveSeparately(_ id: UUID) throws {
    let job = jobs[try index(id)]
    guard job.state == .partial else { throw CoastError.invalid }
    try publish(job, separate: true)
  }

  public func wait() async throws {
    while let task = running ?? manualWarnings.values.first { await task.value }
    if notice != nil { throw CoastError.storage }
  }
  func pump() {
    guard !hot, running == nil else { return }
    guard let job = jobs.first(where: { $0.state == .queued }) else { return }
    active = job.id
    running = Task(priority: bulkPriority) { await self.run(job) }
  }

  private func record(_ id: UUID, layer: Layer, display: Bool) throws {
    try Task.checkCancellation()
    let i = try index(id)
    let info = Extraction(layer, at: now())
    if display { jobs[i].display = info } else { jobs[i].original = info }
    try journal.write(jobs)
  }

  private func acquireTides(_ job: Download) async throws {
    guard canUseTides, var tide = job.tide
    else { throw CoastError.unsupported }
    let i = try index(job.id)
    if tideIndex != nil {
      tide.reused = true
      jobs[i].tide = tide
      return
    }
    guard allowsTide(.access) else { throw CoastError.unsupported }
    if let retry = try? tideRetry.read(), retry > now() {
      jobs[i].tide?.retryAfter = retry
      throw PieceError.rateLimited
    }
    tide.retryAfter = nil
    let needed = tide.bytes + Ticon.bytes
    guard needed <= (job.tidesOnly ? job.limit : job.tideAllowance) else {
      jobs[i].tide?.needed = needed
      throw PieceError.overrun
    }
    switch link() {
    case .mobile where !job.mobile: throw PieceError.mobile
    case .constrained: throw PieceError.constrained
    case .offline: throw PieceError.offline
    default: break
    }
    guard available() >= tideEstimate().additional else { throw PieceError.space }
    tide.requests += 1
    tide.pending = true
    jobs[i].tide = tide
    try journal.write(jobs)
    let meter = ResponseMeter()
    tideMeter = meter
    defer {
      tideMeter = nil
      if let j = try? index(job.id) {
        tide.pending = false
        tide.bytes += meter.bytes
        jobs[j].tide = tide
      }
    }
    let data: Data
    do {
      if let tideFetch {
        data = try await tideFetch()
        meter.receive(data.count)
      } else {
        data = try await Ticon.fetch(meter: meter, mobile: job.mobile)
      }
    } catch CoastError.rateLimited {
      let retry = meter.retryAfter ?? now().addingTimeInterval(60)
      tide.retryAfter = retry
      try? tideRetry.write(retry)
      throw PieceError.rateLimited
    }
    try Task.checkCancellation()
    guard canUseTides else { throw CoastError.unsupported }
    let stations = try await verifiedStations(data)
    try Task.checkCancellation()
    guard jobs[try index(job.id)].target == job.target else { throw CancellationError() }
    try saveTides(data, stations: stations)
  }

  private func run(_ job: Download) async {
    let id = job.id
    let reader = Pieces(
      directory: folder(id), transport: transport,
      limit: job.limit - job.reservedWarnings - job.tideAllowance - job.gridAllowance
        - job.forecastAllowance,
      mobile: job.mobile, link: link,
      available: available)
    pieces = reader
    defer {
      active = nil
      running = nil
      pieces = nil
      clean()
      pump()
    }
    do {
      try Task.checkCancellation()
      if !job.tidesOnly && !job.seabedOnly && !job.forecastsOnly { try check(job.bounds) }
      let i = try index(id)
      jobs[i].state = .running
      try journal.write(jobs)
      if job.forecastsOnly {
        guard available() >= job.estimate.additional else { throw PieceError.space }
        try await acquireForecasts(job, folder: folder(id))
        try Task.checkCancellation()
        guard areas.contains(where: { $0.id == job.target && $0.chart.area == job.bounds }) else {
          throw CoastError.invalid
        }
        try publishForecasts(jobs[try index(id)], folder: folder(id), target: job.target)
        try refresh()
        try commit(jobs.filter { $0.id != id })
        return
      }
      if job.seabedOnly {
        guard available() >= job.estimate.additional else { throw PieceError.space }
        try await acquireGrid(job, folder: folder(id))
        try Task.checkCancellation()
        guard areas.contains(where: { $0.id == job.target && $0.chart.area == job.bounds }) else {
          throw CoastError.invalid
        }
        try publishGrid(jobs[try index(id)], folder: folder(id), target: job.target)
        revision += 1
        try commit(jobs.filter { $0.id != id })
        return
      }
      if job.tidesOnly {
        try await acquireTides(job)
        try Task.checkCancellation()
        guard areas.contains(where: { $0.id == job.target && $0.chart.area == job.bounds }),
          tideIndex != nil
        else { throw CoastError.invalid }
        try associateTides(jobs[try index(id)], target: job.target)
        revision += 1
        try commit(jobs.filter { $0.id != id })
        return
      }
      let current = estimate(job.bounds, window: job.window, layers: job.layers)
      guard
        available() >= current.additional - 2 * tideCost() - min(job.chartBytes, current.high)
          + (job.limit - job.estimate.high)
      else { throw PieceError.space }
      if jobs.contains(where: {
        $0.tide?.retryAfter == nil && ($0.stats.retryAfter ?? .distantPast) > now()
      }) {
        throw PieceError.rateLimited
      }
      if job.stats.requests > (job.tide?.requests ?? 0),
        (try? Pieces.savedStats(directory: folder(id))) == nil
      {
        throw PieceError.restart
      }
      if warningsEnabled, job.warningAttempted != true,
        job.reservedWarnings >= WarningBudget(job.bounds).bytes,
        link() == .wifi || (link() == .mobile && job.mobile)
      {
        // Reserve the whole bounded check once, including interrupted requests.
        jobs[i].warningAttempted = true
        try journal.write(jobs)
        await checkWarnings(job.target, bounds: job.bounds, mobile: job.mobile)
        try Task.checkCancellation()
      }
      try await reader.validate()
      let engine = ChartEngine(store: store, transport: reader, clock: now, sources: sources())
      var frame = Snapshot()
      frame.first = Point(job.bounds.west, job.bounds.south)
      frame.second = Point(job.bounds.east, job.bounds.north)
      let display = self.display
      let original = self.original
      var chart = try await engine.prepare(
        frame,
        display: { cells, source, _ in
          let map = try await extractBatches(cells, source, job.started, using: display)
          try await self.record(id, layer: map, display: true)
          return map
        },
        original: { cells, source, _ in
          let coast = try await extractBatches(cells, source, job.started, using: original)
          try await self.record(id, layer: coast, display: false)
          return coast
        })
      let stats = await reader.stats()
      try Task.checkCancellation()
      let j = try index(id)
      jobs[j].stats = stats.including(jobs[j].tide)
      jobs[j].state = .verifying
      try journal.write(jobs)
      chart.request = job.window
      let old = areas.first { $0.id == job.target }
      chart.layers = Supplement.resolve(
        previous: old?.chart.layers ?? [], updates: job.layers, now: now())
      let file = candidate(id)
      try await Task.detached { [chart] in try file.write(chart) }.value
      try Task.checkCancellation()
      if job.tide != nil {
        // A failed supplement cannot prevent publication of a verified map.
        try? await acquireTides(job)
        try Task.checkCancellation()
        let finished = try index(id)
        jobs[finished].stats = stats.including(jobs[finished].tide)
      }
      if job.grid != nil {
        try? await acquireGrid(job, folder: folder(id))
        try Task.checkCancellation()
      }
      if job.forecast != nil {
        do {
          try await acquireForecasts(job, folder: folder(id))
        } catch {
          try Task.checkCancellation()
          if case PieceError.overrun = error { throw error }
          jobs[try index(id)].forecast?.failure = failure(error).1
        }
      }
      try Task.checkCancellation()
      let k = try index(id)
      if job.replacement && !chart.holes.isEmpty {
        jobs[k].state = .partial
        jobs[k].message =
          "\(chart.holes.count) missing sections. Retry or save verified sections separately."
        try journal.write(jobs)
      } else {
        try publish(jobs[k], separate: false)
      }
    } catch {
      let stats = await reader.stats()
      guard let i = try? index(id) else { return }
      if stats.bytes >= jobs[i].chartBytes { jobs[i].stats = stats.including(jobs[i].tide) }
      if !Task.isCancelled {
        let (state, message) = failure(error)
        // The reservation was already spent. Resuming at the next cell would
        // silently skip the failed tile, so quote a fresh attempt instead.
        let spent = job.seabedOnly && (jobs[i].grid?.sent ?? 0) > 0 && state == .failed
        jobs[i].state = spent ? .restart : state
        jobs[i].message = message
      }
      do { try journal.write(jobs) } catch { notice = CoastError.storage.rawValue }
    }
  }

  private func publish(_ job: Download, separate: Bool) throws {
    try check(job.bounds)
    guard let chart = try candidate(job.id).read(), chart.area == job.bounds,
      chart.request == job.window, let map = job.display, let raw = job.original,
      chart.revisions == [map.revision, raw.revision],
      Set(job.bounds.cells).subtracting(chart.holes) == Set(map.covered).intersection(raw.covered),
      !job.replacement || areas.contains(where: { $0.id == job.target })
    else { throw CoastError.invalid }
    let target = separate ? UUID() : job.target
    let current = areas.first { $0.id == target }
    try store.promote(
      chart, id: target, name: current?.name ?? job.name, pinned: personal.pins(target))
    try? associateTides(job, target: target)
    if job.forecast != nil {
      try? publishForecasts(job, folder: folder(job.id), target: target)
    }
    try? publishGrid(job, folder: folder(job.id), target: target)
    if separate && warningsEnabled {
      let copies = warningLog.checks.filter { $0.area == job.target && $0.bounds == job.bounds }
      for var check in copies {
        check.area = target
        warningLog.checks.append(check)
      }
      saveWarnings()
    }
    jobs.removeAll { $0.id == job.id }
    do {
      try refresh()
      cleanGrid()
      try journal.write(jobs)
    } catch {
      // The revision already committed. Reconcile via the attempt ID on relaunch.
      notice = "Map saved. Reopen to refresh the library."
    }
    clean()
  }

  private func failure(_ error: Error) -> (DownloadState, String) {
    switch error {
    case PieceError.overrun: return (.approval, "Review the new total before continuing.")
    case PieceError.mobile:
      return (.mobile, "Resume on Wi-Fi or use mobile data for this download.")
    case PieceError.constrained: return (.constrained, "Resume on an unrestricted connection.")
    case PieceError.offline: return (.failed, CoastError.offline.rawValue)
    case PieceError.rateLimited, PieceError.quota, CoastError.rateLimited:
      return (.failed, "Request limit reached. Wait or choose a smaller area.")
    case PieceError.space, CoastError.storage:
      return (.failed, "Free space or choose a smaller area. Saved charts remain available.")
    case PieceError.restart, CoastError.mixed, CoastError.expired:
      return (.restart, "Start again with the latest chart or discard this download.")
    default: return (.failed, (error as? CoastError ?? .invalid).rawValue)
    }
  }
}

// Keep directory masks, row groups and tile decoders local to one batch.
// The published geometry and coverage mask are shared across the batches.
private func extractBatches(
  _ cells: [Bounds], _ source: any RangeTransport, _ date: Date,
  using extract: ChartEngine.Extractor
) async throws -> Layer {
  let size = 128
  if cells.count <= size { return try await extract(cells, source, date) }
  var features = [String: Feature]()
  var revision: String?
  var covered = [Bounds]()
  var gaps = Set<String>()
  for start in stride(from: 0, to: cells.count, by: size) {
    try Task.checkCancellation()
    let batch = Array(cells[start..<min(start + size, cells.count)])
    let layer = try await extract(batch, source, date)
    guard revision == nil || revision == layer.revision else { throw CoastError.mixed }
    revision = layer.revision
    guard Set(batch).isSuperset(of: layer.covered) else { throw CoastError.invalid }
    covered += layer.covered
    gaps.formUnion(layer.gaps)
    for item in layer.features {
      if let old = features[item.id], old != item { throw CoastError.mixed }
      features[item.id] = item
    }
  }
  return Layer(
    revision: revision ?? "", features: Array(features.values), covered: covered,
    gaps: gaps.sorted())
}

@concurrent
private func verifiedStations(_ data: Data) async throws -> [TideStation] {
  try TideIndex.verified(data)
}
