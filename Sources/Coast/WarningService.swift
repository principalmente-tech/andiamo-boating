import Foundation

extension WarningFamily {
  var extent: Bounds { self == .navigation ? NavigationFeed.extent : WeatherFeed.extent }
  var maximum: Int { self == .navigation ? NavigationFeed.maxBytes : WeatherFeed.maxBytes }
  var requests: Int { self == .navigation ? NavigationFeed.maxRequests : WeatherFeed.maxRequests }
  func check(_ bounds: Bounds, at time: Date, session: WarningSession) async -> Bulletin {
    guard bounds.intersects(extent) else { return Bulletin(notices: [], gap: .unsupported) }
    do {
      switch self {
      case .navigation: return try await NavigationFeed.check(now: time, fetch: session.fetch)
      case .weather:
        return try await WeatherFeed.check(bounds: bounds, now: time, fetch: session.fetch)
      }
    } catch { return Bulletin(notices: [], gap: error as? WarningGap ?? .failed) }
  }
}

public struct WarningBudget: Sendable {
  public let requests, bytes: Int
  public let summary: String
  public var peak: Int { bytes * 4 }
  public init(_ bounds: Bounds) {
    summary =
      (NavigationFeed.extent.intersects(bounds)
        ? "Toulon coastal notices only." : "No navigation service here.") + " "
      + (WeatherFeed.extent.intersects(bounds)
        ? "French regional weather only. Offshore weather unchecked." : "No weather service here.")
    let sources = WarningFamily.allCases.filter { $0.extent.intersects(bounds) }
    bytes = sources.reduce(0) { $0 + $1.maximum }
    requests = sources.reduce(0) { $0 + $1.requests }
  }
}

struct WarningScope: Hashable {
  let id: UUID
  let bounds: Bounds
}

extension Downloads {
  var warningStore: WarningStore {
    WarningStore(directory: store.directory.appendingPathComponent("warnings"))
  }
  func useWarningTransport(_ transport: @escaping WarningTransport) { warningTransport = transport }
  func loadWarnings() {
    do { warningLog = try warningStore.load() } catch {
      warningLog.compromised = true
      warningReadFailed = true
    }
    enforceRights()
  }
  private func enforceRights() {
    if warningLog.purge(
      at: now(), online: link() != .offline,
      permitted: { notice in
        notice.family == .navigation ? NavigationFeed.permits(notice) : WeatherFeed.permits(notice)
      })
    {
      saveWarnings()
    }
  }
  func saveWarnings() {
    guard !warningReadFailed else { return }
    do {
      try warningStore.save(warningLog, at: now())
      warningLog.compromised = false
    } catch { warningLog.compromised = true }
  }

  public func warnings() -> WarningBoard {
    enforceRights()
    var rectangles = [UUID: Bounds]()
    var windows = [UUID: RequestWindow]()
    for area in areas {
      rectangles[area.id] = area.chart.area
      windows[area.id] = area.chart.request
    }
    var scoped = warningLog
    for job in jobs where job.warningAttempted == true {
      // A stalled replacement can cover different water from the saved map.
      // Keep both footprints addressable until promotion or discard.
      let distinct = job.replacement && rectangles[job.target] != job.bounds
      let scope = distinct ? job.id : job.target
      rectangles[scope] = job.bounds
      windows[scope] = job.window
      if distinct {
        for i in scoped.checks.indices
        where scoped.checks[i].area == job.target && scoped.checks[i].bounds == job.bounds {
          scoped.checks[i].area = scope
        }
      }
    }
    var board = scoped.board(rectangles, windows: windows, now: now()) { n, b in
      n.family == .navigation ? NavigationFeed.extent.intersects(b) : WeatherFeed.relevant(n, in: b)
    }
    board.mandatory = mandatoryNotices()
    board.refreshing = Set(warningFlights.keys.map(\.id)).union(manualWarnings.keys)
    return board
  }

  public func refreshWarnings(_ id: UUID, mobile: Bool = false) throws {
    guard opened, warningsEnabled, areas.contains(where: { $0.id == id }) else {
      throw CoastError.invalid
    }
    guard manualWarnings[id] == nil,
      let bounds = areas.first(where: { $0.id == id })?.chart.area
    else { return }
    manualWarnings[id] = Task {
      defer { manualWarnings[id] = nil }
      await checkWarnings(id, bounds: bounds, mobile: mobile)
    }
  }
  public func cancelWarnings(_ id: UUID) {
    manualWarnings[id]?.cancel()
    warningFlights = warningFlights.filter { $0.key.id != id }
  }

  func checkActiveWarnings(_ due: [SavedArea]) async {
    await withTaskGroup(of: Void.self) { group in
      for item in due {
        guard let bounds = item.chart.area else { continue }
        let id = item.id
        group.addTask { await self.checkWarnings(id, bounds: bounds, mobile: true) }
      }
    }
  }

  func checkWarnings(_ id: UUID, bounds: Bounds, mobile: Bool) async {
    let scope = WarningScope(id: id, bounds: bounds)
    let token = UUID()
    guard warningsEnabled, !Task.isCancelled else { return }
    warningFlights[scope] = token
    defer { if warningFlights[scope] == token { warningFlights[scope] = nil } }
    let http = checkHTTP
    let transport = warningTransport
    let budget = WarningBudget(bounds)
    for family in WarningFamily.allCases {
      guard !Task.isCancelled, warningFlights[scope] == token else { return }
      let started = now()
      let session = WarningSession(
        bytes: family.maximum, requests: family.requests, mobile: mobile, link: link, now: now,
        transport: { url, limit, mobile in
          try await RequestPolicy.$constrained.withValue(true) {
            try await http.fetch(
              url, limit: limit, mobile: mobile, transport: transport,
              cache: family == .weather && WeatherFeed.cacheable(url))
          }
        })
      let result: Bulletin
      if (warningLog.retry[family] ?? .distantPast) > started {
        result = Bulletin(notices: [], gap: .limited)
      } else if available() < budget.peak {
        result = Bulletin(notices: [], gap: .storage)
      } else {
        result = await family.check(bounds, at: started, session: session)
        if let retry = await session.retry { warningLog.retry[family] = retry }
      }
      guard !Task.isCancelled, warningFlights[scope] == token,
        areas.contains(where: { $0.id == id && $0.chart.area == bounds })
          || jobs.contains(where: { $0.target == id && $0.bounds == bounds })
      else { return }
      let downloaded = await session.downloaded
      guard !Task.isCancelled, warningFlights[scope] == token else { return }
      warningLog.apply(
        result, family: family, area: id, bounds: bounds, at: now(), downloaded: downloaded)
      if let i = warningLog.checks.lastIndex(where: {
        $0.area == id && $0.family == family && $0.bounds == bounds
      }) {
        warningLog.checks[i].attempted = started
      }
      enforceRights()
      saveWarnings()
    }
  }
}
