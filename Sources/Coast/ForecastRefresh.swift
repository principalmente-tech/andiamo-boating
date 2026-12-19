import Foundation

extension ForecastSeries {
  static func newest(_ a: Self, _ b: Self) -> Bool {
    // A later download of an undated run cannot establish a later issue.
    // Use a total order even when dated and undated sources coexist.
    if a.issue != b.issue {
      guard let first = a.issue else { return false }
      guard let second = b.issue else { return true }
      return first > second
    }
    if a.retrieved != b.retrieved { return a.retrieved > b.retrieved }
    if a.lastSuccess != b.lastSuccess {
      return (a.lastSuccess ?? .distantPast) > (b.lastSuccess ?? .distantPast)
    }
    return a.revision > b.revision
  }
}

struct ForecastCheck: Codable, Sendable {
  let batch: MeteoBatch
  let time: Date
  let result: ForecastOutcome

  init(batch: MeteoBatch, time: Date, result: ForecastOutcome) {
    self.batch = batch
    self.time = time
    self.result = result
  }

  init(batch: MeteoBatch, time: Date, series: [ForecastSeries]) {
    let complete =
      series.count == batch.product.fields.count * batch.cells.count
      && series.allSatisfy { $0.outcome == .checked }
    self.init(batch: batch, time: time, result: complete ? .checked : .partial)
  }

  var summary: String {
    batch.product.rawValue.capitalized + " · " + result.rawValue + " · " + time.chartTime
  }

  func applies(to series: ForecastSeries) -> Bool {
    batch.product == series.field.product && batch.cells.contains(series.cell)
      && series.start <= batch.end && series.expiry >= batch.start
      && (series.lastAttempt ?? series.retrieved) < time
  }
}

extension Downloads {
  private func debit(_ weight: Int) throws {
    try Task.checkCancellation()
    guard (try retryFile.read() ?? .distantPast) <= now() else { throw PieceError.rateLimited }
    var quota = try quotaFile.read() ?? MeteoQuota()
    do { try quota.spend(weight, at: now()) } catch { throw PieceError.quota }
    try quotaFile.write(quota)
  }

  func requestForecast(_ batch: MeteoBatch, limit: Int, mobile: Bool, small: Bool) async throws
    -> WarningPacket
  {
    guard batch.product.permitted, batch.end > now() else { throw WarningGap.expired }
    let packet = try await RequestPolicy.$constrained.withValue(small) {
      try await checkHTTP.fetch(
        batch.url, limit: limit, mobile: mobile,
        transport: { [forecastTransport, now] url, cap, mobile in
          var result = try await forecastTransport(url, cap, mobile)
          if result.data.count > cap { throw URLError(.cancelled) }
          if result.status == 200, result.etag != nil || result.modified != nil,
            (try? batch.decode(result, at: now()))?.count != batch.cells.count
              * batch.product.fields.count
          {
            result.etag = nil
            result.modified = nil
          }
          return result
        }, cache: true, charge: { try await self.debit(batch.weight) })
    }
    if packet.status == 429 {
      let delay = packet.retry.flatMap(Double.init).flatMap { $0.isFinite ? now() + $0 : nil }
      let resume = delay ?? httpDate(packet.retry) ?? now() + 600
      try retryFile.write(max(now() + 60, resume, try retryFile.read() ?? .distantPast))
    }
    return packet
  }

  public func refreshForecasts(
    _ row: DeparturePreview?, area: UUID?, force: Bool = false, guided: [Point]? = nil
  ) async
    -> String
  {
    guard opened, forecastsEnabled, link() != .offline else { return "Forecast check deferred" }
    let clock = now()
    var marks = [SeaMark]()
    let underway = guided != nil
    let paths = guided.map { [$0] } ?? row.map { [$0.version.out, $0.version.back] } ?? []
    for path in paths {
      let track = SeaTrack(path, start: nil, knots: nil)
      guard let samples = try? track.marks() else { return "Forecast coverage incomplete" }
      marks += samples
    }
    var successes = 0
    var gaps = Set<String>()
    var planned = false
    for saved in areas where row != nil || guided != nil || saved.id == area {
      guard let box = saved.chart.area else { continue }
      let chosen = saved.forecastWindow ?? saved.chart.request ?? RequestWindow(clock)
      var window = chosen
      var cells = Set<Point>()
      if row != nil || underway {
        for mark in marks where saved.chart.hasDetail(at: mark.point) {
          cells.insert(MeteoBatch.cell(mark.point))
        }
        guard !cells.isEmpty else { continue }
      }
      if underway {
        window = RequestWindow(clock)
      } else if let row {
        guard let start = row.timing.departure else { continue }
        // All cells use the same UTC dates, including the hypothetical return.
        let end =
          [row.schedule.arrival, row.schedule.leave, row.schedule.home, row.timing.deadline]
          .compactMap { $0 }.max() ?? start
        window.start = Date(
          timeIntervalSince1970: floor(start.timeIntervalSince1970 / 86400) * 86400)
        window.end = Date(timeIntervalSince1970: ceil(end.timeIntervalSince1970 / 86400) * 86400)
      } else {
        guard link() != .constrained else { return "Wider forecasts deferred · Low Data Mode" }
        cells = Set(box.cells.map { MeteoBatch.cell($0.center) })
        if cells.count > 8 {
          let center = box.center
          func rank(_ p: Point) -> (Double, Double, Double) {
            (hypot(p.lon - center.lon, p.lat - center.lat), p.lon, p.lat)
          }
          cells = Set(cells.sorted { rank($0) < rank($1) }.prefix(8))
          gaps.insert("Area centre only · Download for wider coverage")
        }
      }
      let all = MeteoBatch.plan(box, window: window, now: clock).compactMap { $0.selecting(cells) }
      guard !all.isEmpty else {
        gaps.insert("Dates outside forecast horizon")
        continue
      }
      planned = true
      let prior = recentForecastChecks(saved.id)
      var checks = [ForecastCheck]()
      var rows = [ForecastSeries]()
      var bytes = 0
      for batch in all {
        if Task.isCancelled { return "" }
        if !force && prior.contains(where: { $0.covers(batch, at: clock, series: saved.forecasts) })
        {
          continue
        }
        let small = (row != nil || underway) && batch.estimate <= 128_000
        if link() == .offline || (link() == .constrained && !small) {
          gaps.insert("Forecast check deferred · Limited connection")
          continue
        }
        let limit = small ? 128_000 : MeteoBatch.maxBytes
        guard available() > limit * 3 + saved.forecastBytes else {
          return "Forecast check deferred · Free space"
        }
        do {
          let packet = try await requestForecast(batch, limit: limit, mobile: true, small: small)
          try Task.checkCancellation()
          bytes += packet.revalidated ? 0 : packet.data.count
          if packet.status == 429 { throw PieceError.rateLimited }
          let checked = now()
          let values = try batch.decode(packet, at: checked)
          let check = ForecastCheck(batch: batch, time: checked, series: values)
          checks.append(check)
          if check.result != .checked { gaps.insert("Some hours missing") }
          if !values.isEmpty { successes += 1 }
          rows += values
        } catch {
          let limited = error as? WarningGap == .limited || error is PieceError
          gaps.insert(
            limited
              ? "Request limit · Check deferred"
              : batch.product.rawValue.capitalized + " check failed")
          checks.append(
            ForecastCheck(batch: batch, time: now(), result: limited ? .deferred : .failed))
        }
      }
      guard !checks.isEmpty else { continue }
      guard !Task.isCancelled, let current = areas.first(where: { $0.id == saved.id }),
        current.chart == saved.chart, current.forecastRevision == saved.forecastRevision
      else { return "" }
      do {
        let local = rows.filter { cells.contains($0.cell) }
        try writeForecasts(
          saved.id, revision: UUID(), bounds: box, window: chosen, bytes: bytes,
          requests: checks.count, failure: nil, rows: saved.forecasts + local, checks: checks,
          acquired: Set(local.map(\.retrieved)))
        try refresh()
      } catch { return "Could not save forecast check" }
    }
    if !gaps.isEmpty {
      return (successes > 0 ? "Partial forecast · " : "Forecast · ")
        + gaps.sorted().joined(separator: " · ")
    }
    return !planned ? "No trip forecasts in saved detail" : successes > 0 ? "Forecasts checked" : ""
  }
}

extension ForecastCheck {
  func covers(_ next: MeteoBatch, at clock: Date, series: [ForecastSeries]) -> Bool {
    guard batch.product == next.product, batch.start <= next.start, batch.end >= next.end,
      Set(batch.cells).isSuperset(of: next.cells), clock < time + 3600, time <= clock,
      result == .checked || result == .partial
    else { return false }
    return !series.contains { row in
      row.field.product == next.product && next.cells.contains(row.cell)
        && time < row.validUntil && row.validUntil <= clock
    }
  }
}
