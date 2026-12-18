import Foundation
import Testing

@testable import Coast

struct ForecastDownloadTests {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let bounds = Bounds(west: 8.91, south: 44.1, east: 8.98, north: 44.22)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  func queue(_ enabled: Bool, link: TransferLink = .wifi) -> Downloads {
    let map: ChartEngine.Extractor = { cells, _, _ in
      Layer(revision: "chart", features: [], covered: cells)
    }
    return Downloads(
      directory: root, now: { now }, forecastsEnabled: enabled,
      forecastTransport: { _, _, _ in
        WarningPacket(status: 200, media: "text/html", data: Data("invalid".utf8), date: nil)
      }, link: { link }, display: map, original: map)
  }

  @Test func legacyRepairAndConsent() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let old = queue(false)
    try await old.open()
    let window = RequestWindow(now)
    try await old.enqueue(bounds, window: window)
    try await old.wait()
    let area = try #require(await old.areas.first)
    let next = queue(true, link: .mobile)
    try await next.open()
    let quote = await next.forecastQuote(bounds, window: window)
    #expect(quote.estimate.requests >= 2 && quote.weight >= 4)
    try await next.enqueueForecasts(area.id, window: window)
    try await next.wait()
    let job = try #require(await next.jobs.first)
    #expect(job.forecastsOnly && job.state == .mobile)
    try await next.resume(job.id, mobile: true)
    try await next.wait()
    let cold = queue(true, link: .offline)
    try await cold.open()
    let reopened = try #require(await cold.areas.first)
    #expect(reopened.chart == area.chart)
    #expect(reopened.forecastRequests == quote.estimate.requests)
    #expect(reopened.forecastTransfer == 7 * quote.estimate.requests)
    #expect(!reopened.forecastNotes.isEmpty)
    let revised = await cold.forecastQuote(bounds, window: window)
    #expect(quote.remaining - revised.remaining == quote.weight)
  }
}

private func packet(_ batch: MeteoBatch) throws -> WarningPacket {
  let items = batch.cells.enumerated().map { (index, point) -> [String: Any] in
    var units = ["time": "unixtime"]
    var hourly = [
      "time": (0..<batch.hours).map { batch.start.timeIntervalSince1970 + Double($0 * 3600) }
    ]
    for field in batch.product.fields {
      units[field.rawValue] = field.unit
      hourly[field.rawValue] = Array(
        repeating: field == .pressure ? 1013.0 : 1.0, count: batch.hours)
    }
    return [
      "latitude": point.lat, "longitude": point.lon, "location_id": index, "utc_offset_seconds": 0,
      "hourly_units": units, "hourly": hourly,
    ]
  }
  return WarningPacket(
    status: 200, media: "application/json", data: try JSONSerialization.data(withJSONObject: items),
    date: nil)
}

extension ForecastDownloadTests {
  @Test func rectangleReuseAndIndependentDamage() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let window = RequestWindow(now)
    let batches = MeteoBatch.plan(bounds, window: window, now: now)
    let map: ChartEngine.Extractor = { cells, _, _ in
      Layer(revision: "chart", features: [], covered: cells)
    }
    let writer = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { url, _, _ in
        try packet(#require(batches.first { $0.url == url }))
      }, display: map, original: map)
    try await writer.open()
    try await writer.enqueue(bounds, window: window)
    try await writer.wait()
    let area = try #require(await writer.areas.first)
    #expect(area.forecasts.count == bounds.cells.count * ForecastField.allCases.count)
    #expect(area.forecastBytes > 0 && area.forecastRequests == batches.count)
    #expect(!area.forecastCoverage(at: now).contains { $0.contains("Missing") })
    let reuse = await writer.forecastQuote(bounds, window: window)
    #expect(reuse.estimate.requests == 0)
    try await writer.enqueue(bounds, window: window)
    try await writer.wait()
    let copy = try #require(await writer.areas.first { $0.id != area.id })
    #expect(copy.forecastRequests == 0 && copy.forecasts.count == area.forecasts.count)
    #expect(copy.forecastCoverage(at: now).contains { $0.contains("Retained") })
    try await writer.remove(area.id)
    let id = try #require(copy.forecastRevision)
    let file = root.appendingPathComponent("forecast-" + copy.id.uuidString).appendingPathComponent(
      id.uuidString + "-weather")
    try Data([1, 2, 3]).write(to: file)
    let cold = queue(true, link: .offline)
    try await cold.open()
    let saved = try #require(await cold.areas.first)
    #expect(saved.chart == copy.chart)
    #expect(!saved.forecasts.isEmpty && saved.forecasts.allSatisfy { $0.field.product == .marine })
    #expect(saved.forecastCoverage(at: now).contains { $0.contains("Missing Weather") })
    let expired = Downloads(directory: root, now: { now + 72 * 3600 }, forecastsEnabled: true)
    try await expired.open()
    #expect(await expired.areas.first?.forecasts.isEmpty == true)
  }
}

extension ForecastDownloadTests {
  @Test func laterWindowAndOverrun() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let old = queue(false)
    try await old.open()
    var saturday = RequestWindow(now)
    saturday.end = now + 24 * 3600
    var sunday = RequestWindow(now + 24 * 3600)
    sunday.end = now + 48 * 3600
    try await old.enqueue(bounds, window: saturday)
    try await old.wait()
    let area = try #require(await old.areas.first)
    let batches = [saturday, sunday].flatMap { MeteoBatch.plan(bounds, window: $0, now: now) }
    let add = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { url, _, _ in
        try packet(#require(batches.first { $0.url == url }))
      })
    try await add.open()
    for window in [saturday, sunday] {
      try await add.enqueueForecasts(area.id, window: window)
      try await add.wait()
    }
    let retained = try #require(await add.areas.first)
    #expect(Set(retained.forecasts.map(\.start)) == [saturday.start, sunday.start])
    let interrupted = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { _, limit, _ in
        WarningPacket(
          status: 200, media: "application/json", data: Data(count: limit + 1), date: nil)
      })
    try await interrupted.open()
    try await interrupted.enqueueForecasts(area.id, window: saturday, refresh: true)
    try await interrupted.wait()
    let job = try #require(await interrupted.jobs.first)
    #expect(job.state == .approval && job.revised > job.limit)
    try await interrupted.discard(job.id)
    let cold = queue(true, link: .offline)
    try await cold.open()
    #expect(await cold.areas.first?.forecasts == retained.forecasts)
  }
}

extension ForecastDownloadTests {
  @Test func partialRefreshAcrossRestart() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let window = RequestWindow(now)
    let old = queue(false)
    try await old.open()
    try await old.enqueue(bounds, window: window)
    try await old.wait()
    let id = try #require(await old.areas.first?.id)
    let batches = MeteoBatch.plan(bounds, window: window, now: now)
    let initial = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { url, _, _ in try packet(#require(batches.first { $0.url == url })) })
    try await initial.open()
    try await initial.enqueueForecasts(id, window: window)
    try await initial.wait()
    let update = Downloads(
      directory: root, now: { now + 3600 }, forecastsEnabled: true,
      forecastTransport: { url, _, mobile in
        #expect(mobile)
        if url.host?.contains("marine") == true {
          return WarningPacket(status: 502, media: "", data: Data(), date: now + 3600)
        }
        let revised = MeteoBatch.plan(bounds, window: window, now: now + 3600)
        return try packet(#require(revised.first { $0.url == url }))
      })
    try await update.open()
    let result = await update.refreshForecasts(nil, area: id)
    #expect(result.contains("Partial"))
    let cold = Downloads(directory: root, now: { now + 3600 }, forecastsEnabled: true)
    try await cold.open()
    let area = try #require(await cold.areas.first)
    let wave = try #require(area.forecasts.first { $0.field == .wave })
    let wind = try #require(
      area.forecasts.first { $0.field == .wind && $0.retrieved == now + 3600 })
    #expect(wave.lastSuccess == now)
    #expect(wave.lastAttempt == now + 3600 && wave.retained)
    #expect(wind.lastSuccess == now + 3600 && !wind.retained)
    #expect(area.forecastWindow == window)
  }
}

extension ForecastDownloadTests {
  @Test func singleChargeAndRevalidation() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let window = RequestWindow(now)
    let batch = try #require(MeteoBatch.plan(bounds, window: window, now: now).first)
    let downloads = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { _, _, _ in
        try await Task.sleep(for: .milliseconds(60))
        if RequestPolicy.validator == "\"A\"" {
          return WarningPacket(status: 304, media: "", data: Data(), date: now + 50, etag: "\"A\"")
        }
        var response = try packet(batch)
        response.etag = "\"A\""
        return response
      })
    try await downloads.open()
    async let bulk = downloads.requestForecast(batch, limit: 2_000_000, mobile: false, small: false)
    async let trip = downloads.requestForecast(batch, limit: 128_000, mobile: true, small: true)
    let (first, second) = try await (bulk, trip)
    #expect(!first.revalidated && first.data == second.data)
    let checks = try await downloads.requestForecast(
      batch, limit: 128_000, mobile: true, small: true)
    let revised = try #require(batch.decode(checks, at: now + 50).first)
    let original = try #require(batch.decode(first, at: now).first)
    #expect(checks.revalidated && revised.retrieved == now && revised.lastSuccess == now + 50)
    #expect(original.expiry == revised.expiry && original.issue == revised.issue)
    #expect(
      await downloads.forecastQuote(bounds, window: window).remaining == 599 - 2 * batch.weight)
    var forbidden = checks
    forbidden.cacheControl = "private, no-store"
    #expect(throws: WarningGap.invalid) { try batch.decode(forbidden, at: now + 50) }
  }

  @Test func tripBeyondDownloadOnConstrainedLink() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let old = queue(false)
    try await old.open()
    let window = RequestWindow(now)
    try await old.enqueue(bounds, window: window)
    try await old.wait()
    let area = try #require(await old.areas.first)
    let start = now + 3 * 86400
    let finish = start + 7 * 3600
    var days = RequestWindow(start)
    days.start = Date(timeIntervalSince1970: floor(start.timeIntervalSince1970 / 86400) * 86400)
    days.end = Date(timeIntervalSince1970: ceil(finish.timeIntervalSince1970 / 86400) * 86400)
    let plan = MeteoBatch.plan(bounds, window: days, now: now)
    let queue = Downloads(
      directory: root, now: { now }, forecastsEnabled: true,
      forecastTransport: { url, limit, mobile in
        #expect(limit <= 128_000 && mobile && RequestPolicy.constrained)
        for token in ["Private-7A29", "34.7321", "293.627", "EUR", "2.17845"] {
          #expect(!url.absoluteString.contains(token))
        }
        #expect(!url.absoluteString.contains("8.91345") && !url.absoluteString.contains("tripName"))
        return try packet(#require(plan.first { $0.url == url }))
      }, link: { .constrained })
    try await queue.open()
    var book = Personal()
    try book.start("tripName", points: [Point(8.91345, 44.11), Point(8.95, 44.21)])
    try book.addReturn(reverse: true)
    var version = PassageVersion(book.current!)
    version.boat.profile = BoatProfile(label: "Private-7A29", rate: 34.7321)
    version.boat.fuel = FuelInputs(
      rate: "34.7321", reserve: "293.627", price: "2.17845", currency: "EUR")
    let row = try DeparturePreview(
      book, version: version,
      timing: TripTiming(
        homeZone: "UTC", departure: start, knots: 12, stay: 3600, deadline: finish),
      areas: [area], board: WarningBoard())
    #expect(await queue.refreshForecasts(row, area: nil).contains("checked"))
    #expect(await queue.refreshForecasts(row, area: nil).isEmpty)
    let fresh = try #require(await queue.areas.first)
    #expect(fresh.forecastWindow?.end == window.end)
    #expect(fresh.forecasts.contains { $0.expiry >= finish })
  }
}
