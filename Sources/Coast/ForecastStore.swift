import Foundation

public struct ForecastQuote: Sendable {
  public let estimate: Estimate
  public let remaining: Int
  public var weight: Int { estimate.cost }
  public let horizons: [MeteoProduct: Date]
  let batches: [MeteoBatch]
}

struct ForecastAttempt: Codable, Sendable {
  let only: Bool
  var allowance: Int
  let batches: [MeteoBatch]
  var bytes = 0
  var requests = 0
  var spent = 0
  var needed: Int?
  var failure: String?
  var checks: [ForecastCheck]?
  var completed = Set<Int>()
  let version: String

  init(_ quote: ForecastQuote, only: Bool) {
    self.only = only
    version = MeteoProduct.evidence
    allowance = quote.estimate.high
    batches = quote.batches
  }
}

private struct ForecastReceipt: Codable {
  let id: UUID
  let bounds: Bounds
  let window: RequestWindow
  let bytes, requests: Int
  let failure: String?
  let layers: [MeteoProduct: Int]
  let acquired: Set<Date>?
  var checks: [ForecastCheck]?
}

private struct ForecastStage: Codable {
  let batch: MeteoBatch
  let series: [ForecastSeries]
}

extension ForecastSeries {
  fileprivate func covers(_ batch: MeteoBatch) -> Bool {
    let first = Int(batch.start.timeIntervalSince(start) / 3600)
    let last = Int(batch.end.timeIntervalSince(start) / 3600)
    return first >= 0 && last < values.count && values[first...last].allSatisfy { $0 != nil }
  }
}

extension Downloads {
  private func directory(_ target: UUID) -> URL {
    store.directory.appendingPathComponent("forecast-" + target.uuidString)
  }

  func recentForecastChecks(_ target: UUID) -> [ForecastCheck] {
    (try? receipt(target).read()?.checks) ?? []
  }

  private func receipt(_ target: UUID) -> RecordFile<ForecastReceipt> {
    RecordFile(url: directory(target).appendingPathComponent("receipt"))
  }

  private func layer(_ target: UUID, _ id: UUID, _ product: MeteoProduct) -> RecordFile<
    [ForecastSeries]
  > {
    RecordFile(
      url: directory(target).appendingPathComponent(
        id.uuidString + "-" + String(describing: product)))
  }

  var quotaFile: RecordFile<MeteoQuota> {
    RecordFile(url: store.directory.appendingPathComponent("forecast-quota"))
  }

  var retryFile: RecordFile<Date> {
    RecordFile(url: store.directory.appendingPathComponent("forecast-retry"))
  }

  func removeForecasts(_ target: UUID) {
    try? FileManager.default.removeItem(at: directory(target))
    Task { await checkHTTP.invalidate() }
  }

  func loadForecasts(_ area: SavedArea) -> SavedArea {
    var result = area
    do {
      guard let record = try receipt(area.id).read(), record.bounds == area.chart.area else {
        result.forecastNotes.append("Forecasts · Never checked")
        return result
      }
      result.forecastRevision = record.id
      result.acquiredForecasts = record.acquired ?? []
      result.forecastWindow = record.window
      result.forecastRequests = record.requests
      result.forecastTransfer = record.bytes
      var seen = Set<String>()
      for check in record.checks ?? [] where seen.insert(check.summary).inserted {
        result.forecastNotes.append(check.summary)
      }
      if let failure = record.failure { result.forecastNotes.append(failure) }
      for product in MeteoProduct.allCases {
        let file = layer(area.id, record.id, product)
        guard product.permitted, let size = record.layers[product],
          (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size,
          let series = try? file.read()
        else {
          result.forecastNotes.append("\(product) unavailable · Add forecasts")
          continue
        }
        result.forecastBytes += size
        let eligible = series.filter { $0.usable(at: now()) }
        result.forecasts += eligible
        if eligible.count < series.count {
          result.forecastNotes.append("\(product) · Expired or unavailable readings hidden")
        }
      }
    } catch {
      result.forecastNotes.append("Forecast record damaged · Add forecasts")
    }
    return result
  }

  public func forecastQuote(_ bounds: Bounds, window: RequestWindow, refresh: Bool = false)
    -> ForecastQuote
  {
    let time = now()
    let plan = MeteoBatch.plan(bounds, window: window, now: time)
    let requested = Set(bounds.supported ? bounds.cells.map { MeteoBatch.cell($0.center) } : [])
    let cache = Dictionary(
      grouping: areas.flatMap(\.forecasts).filter {
        $0.usable(at: time) && ($0.lastSuccess ?? $0.retrieved) > time - 3600
      }, by: \.cell)
    let batches = plan.compactMap { batch -> MeteoBatch? in
      guard !refresh else { return batch }
      let missing = batch.cells.filter { cell in
        guard requested.contains(cell) else { return false }
        let fields = Set((cache[cell] ?? []).filter { $0.covers(batch) }.map(\.field))
        return !fields.isSuperset(of: batch.product.fields)
      }
      return batch.selecting(Set(missing))
    }
    let quota = try? quotaFile.read() ?? MeteoQuota()
    let remaining =
      ((try? retryFile.read()) ?? .distantPast) > time ? 0 : quota?.remaining(at: time) ?? 0
    let saved = areas.reduce(0) { $0 + $1.forecastBytes }
    let limits = Dictionary(plan.map { ($0.product, $0.end) }, uniquingKeysWith: max)
    return ForecastQuote(
      estimate: Estimate(forecasts: batches, retained: saved), remaining: remaining,
      horizons: limits, batches: batches)
  }

  public func enqueueForecasts(
    _ id: UUID, window: RequestWindow, refresh: Bool = false, mobile: Bool = false
  ) throws {
    guard opened, forecastsEnabled, window.valid, let area = areas.first(where: { $0.id == id }),
      let bounds = area.chart.area, !jobs.contains(where: { $0.target == id })
    else { throw CoastError.invalid }
    let quote = forecastQuote(bounds, window: window, refresh: refresh)
    let job = Download(
      id: UUID(), target: id, replacement: true, name: area.name, bounds: bounds,
      window: window, started: now(), estimate: quote.estimate, limit: quote.estimate.high,
      forecast: ForecastAttempt(quote, only: true), mobile: mobile, layers: [])
    try commit(jobs + [job])
    pump()
  }

  private func stage(_ folder: URL, _ slot: Int) -> RecordFile<ForecastStage> {
    RecordFile(url: folder.appendingPathComponent("forecast-\(slot)"))
  }

  func acquireForecasts(_ job: Download, folder: URL) async throws {
    guard forecastsEnabled, var attempt = job.forecast, attempt.version == MeteoProduct.evidence
    else {
      throw PieceError.restart
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func save() throws {
      let i = try index(job.id)
      jobs[i].forecast = attempt
      try journal.write(jobs)
    }
    guard (try retryFile.read() ?? .distantPast) <= now() else { throw PieceError.rateLimited }
    for (slot, batch) in attempt.batches.enumerated() {
      try Task.checkCancellation()
      guard batch.product.permitted else { continue }
      if attempt.completed.contains(slot) {
        guard try stage(folder, slot).read()?.batch == batch else { throw PieceError.restart }
        continue
      }
      switch link() {
      case .mobile where !job.mobile: throw PieceError.mobile
      case .offline: throw PieceError.offline
      case .constrained: throw PieceError.constrained
      default: break
      }
      let limit = min(MeteoBatch.maxBytes, attempt.allowance - attempt.bytes)
      guard limit >= batch.estimate else {
        attempt.needed = job.limit + batch.estimate - limit
        try save()
        throw PieceError.overrun
      }
      guard available() >= limit * 3 else { throw PieceError.space }
      // Reserve transfer capacity before the first suspension. The shared
      // transport separately charges quota exactly once per dispatched task.
      if attempt.checks == nil { attempt.checks = [] }
      attempt.checks?.append(ForecastCheck(batch: batch, time: now(), result: .failed))
      attempt.spent += batch.weight
      attempt.requests += 1
      attempt.bytes += limit
      try save()
      let packet: WarningPacket
      do {
        packet = try await requestForecast(batch, limit: limit, mobile: job.mobile, small: false)
      } catch {
        try Task.checkCancellation()
        if let problem = error as? PieceError { throw problem }
        if error as? WarningGap == .limited { throw PieceError.rateLimited }
        if (error as? URLError)?.code == .cancelled && limit < MeteoBatch.maxBytes {
          attempt.needed = job.limit + MeteoBatch.maxBytes
          try save()
          throw PieceError.overrun
        }
        attempt.failure = "Forecast transfer interrupted · Retry missing intervals"
        try save()
        break
      }
      attempt.bytes -= max(0, limit - (packet.revalidated ? 0 : packet.data.count))
      try save()
      try Task.checkCancellation()
      if packet.status == 429 {
        attempt.failure = "Request limit reached · Try later or reduce dates or area"
        try save()
        break
      }
      if packet.data.count > limit {
        attempt.needed = job.limit + MeteoBatch.maxBytes
        try save()
        throw PieceError.overrun
      }
      let checked = now()
      guard let rows = try? batch.decode(packet, at: checked) else {
        attempt.failure = "Some forecast data unavailable · Retry missing intervals"
        try save()
        continue
      }
      attempt.checks?.removeLast()
      let check = ForecastCheck(batch: batch, time: checked, series: rows)
      attempt.checks?.append(check)
      if check.result != .checked { attempt.failure = "Partial forecast · Check gaps" }
      try stage(folder, slot).write(ForecastStage(batch: batch, series: rows))
      attempt.completed.insert(slot)
      try save()
    }
  }

  func publishForecasts(_ job: Download, folder: URL, target: UUID) throws {
    guard forecastsEnabled, let attempt = job.forecast, attempt.version == MeteoProduct.evidence
    else { return }
    let cells = Set(job.bounds.cells.map { MeteoBatch.cell($0.center) })
    var rows = areas.flatMap(\.forecasts).filter { cells.contains($0.cell) }
    var acquired = Set<Date>()
    for slot in attempt.completed.sorted() {
      guard attempt.batches.indices.contains(slot) else { throw PieceError.restart }
      guard let data = try stage(folder, slot).read(), data.batch == attempt.batches[slot] else {
        throw PieceError.restart
      }
      acquired.formUnion(data.series.map(\.retrieved))
      rows += data.series.filter { cells.contains($0.cell) }
    }
    try writeForecasts(
      target, revision: job.id, bounds: job.bounds, window: job.window,
      bytes: attempt.bytes, requests: attempt.requests, failure: attempt.failure,
      rows: rows, checks: attempt.checks ?? [], acquired: acquired)
  }

  func writeForecasts(
    _ target: UUID, revision: UUID, bounds: Bounds, window: RequestWindow,
    bytes: Int, requests: Int, failure: String?, rows: [ForecastSeries],
    checks: [ForecastCheck], acquired: Set<Date>
  ) throws {
    let files = FileManager.default
    let root = directory(target)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let current = now()
    var sizes = [MeteoProduct: Int]()
    for product in MeteoProduct.allCases where product.permitted {
      let eligible = rows.filter {
        $0.usable(at: current) && $0.field.product == product
      }.map { row in
        var result = row
        for check in checks where check.applies(to: result) {
          result.lastAttempt = check.time
          result.outcome = check.result == .checked ? .partial : check.result
        }
        return result
      }
      let kept = compactForecasts(eligible)
      guard !kept.isEmpty else { continue }
      let file = layer(target, revision, product)
      try file.write(kept)
      guard try file.read()?.count == kept.count else { throw CoastError.invalid }
      sizes[product] = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }
    let prior = recentForecastChecks(target).filter { $0.time > current - 3600 }
    let history = Dictionary(
      (prior + checks).map { ($0.batch, $0) },
      uniquingKeysWith: { $0.time > $1.time ? $0 : $1 })
    let record = ForecastReceipt(
      id: revision, bounds: bounds, window: window, bytes: bytes,
      requests: requests, failure: failure, layers: sizes, acquired: acquired,
      checks: history.values.sorted { $0.time > $1.time })
    // The receipt alone switches both layers. Until then readers see the prior verified revision.
    try receipt(target).write(record)
    for file in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    where file.lastPathComponent != "receipt"
      && !file.lastPathComponent.hasPrefix(revision.uuidString)
    {
      try? files.removeItem(at: file)
    }
  }
}

// Retain whole series whenever an older run still supplies a distinct instant or interpolation pair.
private func compactForecasts(_ rows: [ForecastSeries]) -> [ForecastSeries] {
  var result = [ForecastSeries]()
  for cell in Dictionary(grouping: rows, by: \.cell).values {
    for grid in Dictionary(grouping: cell, by: \.grid).values {
      for field in Dictionary(grouping: grid, by: \.field).values {
        var covered = Set<Date>()
        var pairs = Set<Date>()
        for run in field.sorted(by: ForecastSeries.newest) {
          var keep = false
          for i in run.values.indices where run.values[i] != nil {
            let date = run.start + Double(i) * 3600
            if covered.insert(date).inserted { keep = true }
            if i > 0 && run.values[i - 1] != nil && pairs.insert(date).inserted { keep = true }
          }
          if keep { result.append(run) }
        }
      }
    }
  }
  return result
}

extension SavedArea {
  public func forecastCoverage(at now: Date) -> [String] {
    guard let bounds = chart.area, let window = forecastWindow ?? chart.request else {
      return ["Forecasts unavailable"]
    }
    let current = forecasts.filter { $0.usable(at: now) }
    let cache = Dictionary(grouping: current, by: \.cell)
    var lines = [String]()
    var labels = [Date: String]()
    func stamp(_ date: Date) -> String {
      if let label = labels[date] { return label }
      let label = date.chartTime
      labels[date] = label
      return label
    }
    let start = Date(timeIntervalSince1970: floor(window.start.timeIntervalSince1970 / 3600) * 3600)
    let end = Date(timeIntervalSince1970: ceil(window.end.timeIntervalSince1970 / 3600) * 3600)
    for product in MeteoProduct.allCases {
      let rows = current.filter { $0.field.product == product }
      let title = product.rawValue.capitalized
      var byInterval = [String: Set<String>]()
      for series in rows {
        guard let first = series.values.firstIndex(where: { $0 != nil }),
          let last = series.values.lastIndex(where: { $0 != nil })
        else { continue }
        let a = series.start + Double(first - (series.field.interval ? 1 : 0)) * 3600
        let b = min(series.start + Double(last) * 3600, series.validUntil)
        guard b >= a else { continue }
        let state = acquiredForecasts.contains(series.retrieved) ? "" : "Retained · "
        let history = series.history(at: now, stamp: stamp)
        let dates = state + history + " · Valid for " + stamp(a) + " – " + stamp(b)
        byInterval[dates, default: []].insert(series.field.label)
      }
      for dates in byInterval.keys.sorted() {
        let fields = byInterval[dates, default: []].sorted().joined(separator: ", ")
        lines.append(title + " · " + fields + " · " + dates)
      }
      for box in bounds.cells {
        if Task.isCancelled { return [] }
        let point = MeteoBatch.cell(box.center)
        let place = "\(point.lat)° N · \(abs(point.lon))° " + (point.lon < 0 ? "W" : "E")
        let records = cache[point] ?? []
        var gaps = [DateInterval: [String]]()
        for field in product.fields {
          let available = records.filter { $0.field == field }
          var cursor = start
          var periods = [DateInterval]()
          for series in available {
            for i in 1..<max(1, series.values.count)
            where series.values[i] != nil && (field.interval || series.values[i - 1] != nil) {
              let hour = series.start + Double(i - 1) * 3600
              guard hour + 3600 <= series.expiry, hour + 3600 < (series.useUntil ?? .distantFuture)
              else { continue }
              periods.append(DateInterval(start: hour, duration: 3600))
            }
          }
          for period in periods.sorted(by: { $0.start < $1.start })
          where period.start < end && period.end > cursor {
            if period.start > cursor {
              gaps[DateInterval(start: cursor, end: period.start), default: []].append(field.label)
            }
            cursor = period.end
          }
          if cursor < end {
            gaps[DateInterval(start: cursor, end: end), default: []].append(field.label)
          }
        }
        for gap in gaps.keys.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
          let fields = gaps[gap] ?? []
          let missing =
            fields.count == product.fields.count
            ? title + " · all fields" : fields.joined(separator: ", ")
          lines.append("\(place) · Missing \(missing) · \(stamp(gap.start)) – \(stamp(gap.end))")
        }
      }
    }
    return lines
  }
}
