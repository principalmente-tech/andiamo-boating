import Coast
import Foundation
import Synchronization
import Testing

private actor Suspension {
  var pending: CheckedContinuation<Data, Never>?
  func fetch() async -> Data { await withCheckedContinuation { pending = $0 } }
  func ready() async throws {
    for _ in 0..<500 where pending == nil { try await Task.sleep(for: .milliseconds(10)) }
    try #require(pending != nil)
  }
  func release(_ data: Data) { pending?.resume(returning: data) }
}

struct TideStoreTests {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let bounds = Bounds(west: 8.9, south: 44.39, east: 8.96, north: 44.42)
  let date = Date(timeIntervalSince1970: 1_800_000_000)
  func queue(
    enabled: Bool = true, link: TransferLink = .wifi,
    fetch: @escaping @Sendable () async throws -> Data = {
      Issue.record("unexpected request")
      throw CoastError.offline
    }
  ) -> Downloads {
    let map: ChartEngine.Extractor = { cells, _, _ in
      Layer(revision: "chart", features: [], covered: cells)
    }
    return Downloads(
      directory: directory, now: { date }, tidesEnabled: enabled, tideFetch: fetch, link: { link },
      display: map, original: map)
  }
  func save(_ queue: Downloads) async throws -> SavedArea {
    try await queue.open()
    try await queue.enqueue(bounds, window: RequestWindow(date))
    try await queue.wait()
    return try #require(await queue.areas.last)
  }

  @Test func interruptedAndPartial() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let failed = queue { Data([1, 2, 3]) }
    let area = try await save(failed)
    let gap = try #require(await failed.tides()[area.id])
    #expect(gap.attempted && gap.stations.isEmpty && gap.bytes == 3)
    let gate = Suspension()
    let next = queue { await gate.fetch() }
    try await next.open()
    try await next.enqueueTides(area.id)
    try await gate.ready()
    let job = try #require(await next.jobs.first)
    #expect(job.tidesOnly && job.estimate.high == Ticon.bytes)
    try await next.pause(job.id)
    await gate.release(Data([1, 2, 3]))
    try await next.wait()
    #expect(await next.jobs.first?.state == .paused)
    try await next.resume(job.id)
    try await next.wait()
    #expect(await next.jobs.first?.state == .approval)
    try await next.discard(job.id)
    #expect(await next.areas.first?.chart == area.chart)
  }

  @Test func throttledArchiveDoesNotBlockMap() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let throttled = queue { throw CoastError.rateLimited }
    let area = try await save(throttled)
    let retry = queue()
    try await retry.open()
    try await retry.enqueueTides(area.id)
    try await retry.wait()
    let job = try #require(await retry.jobs.first)
    #expect(job.stats.retryAfter != nil && job.stats.requests == 0)
    #expect(await retry.areas.first?.chart == area.chart)
  }

  @Test func legacyAndBudget() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let old = queue(enabled: false)
    let area = try await save(old)
    let next = queue(link: .mobile)
    try await next.open()
    #expect(await next.tides()[area.id]?.attempted == false)
    var period = RequestWindow(date)
    period.end = date.addingTimeInterval(3600)
    let base = await old.estimate(bounds, window: period)
    let extended = await next.estimate(bounds, window: RequestWindow(date))
    #expect(extended.high == base.high + Ticon.bytes)
    #expect(extended.requests == base.requests + 1)
    #expect(extended.additional > base.additional + Ticon.bytes)
    try await next.enqueueTides(area.id)
    try await next.wait()
    #expect(await next.jobs.first?.state == .mobile)
    #expect(await next.areas.first?.chart == area.chart)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TIDE_ARCHIVE"] != nil))
  func realOfflineRepair() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = try #require(ProcessInfo.processInfo.environment["TIDE_ARCHIVE"])
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let legacy = try await save(queue(enabled: false))
    let old = Downloads(
      directory: directory, now: { date }, warningsEnabled: true, link: { .offline })
    try await old.open()
    try await old.refreshWarnings(legacy.id)
    try await old.wait()
    var personal = Personal()
    personal.notes[legacy.id] = "kept"
    try await old.savePersonal(personal)
    let next = Downloads(
      directory: directory, now: { date }, warningsEnabled: true, tidesEnabled: true,
      tideFetch: { data })
    try await next.open()
    try await next.enqueueTides(legacy.id)
    try await next.wait()
    #expect(await next.jobs.isEmpty)
    #expect(await next.personal.notes[legacy.id] == "kept")
    let checks = await next.warnings().summary([legacy.id]).checks
    #expect(checks.count == 2 && checks.allSatisfy { $0.attempted == date })
    #expect(await next.areas.first?.chart == legacy.chart)
    let layer = try #require(await next.tides()[legacy.id])
    #expect(layer.bytes == Ticon.bytes && layer.requests == 1 && layer.retrieved == date)
    let station = try #require(layer.stations.first)
    #expect(Harmonics.height(station, at: date) != nil)
    let reader = queue()
    try await reader.open()
    #expect(await reader.tideCost() == 0)
    #expect(await reader.tides()[legacy.id]?.stations == layer.stations)
    _ = try await save(reader)
    let saved = await reader.areas
    let second = try #require(saved.first { $0.id != legacy.id })
    let torn = directory.appendingPathComponent("tides/" + legacy.id.uuidString)
    try Data([0]).write(to: torn)
    #expect(await reader.tides()[legacy.id]?.stations.isEmpty == true)
    let offline = queue(link: .offline)
    try await offline.open()
    try await offline.enqueueTides(legacy.id)
    try await offline.wait()
    #expect(await offline.tides()[legacy.id]?.retrieved == layer.retrieved)
    try await reader.remove(legacy.id)
    let copy = try #require(await reader.tides()[second.id])
    #expect(copy.bytes == 0 && copy.requests == 0 && copy.stations == layer.stations)
    let file = directory.appendingPathComponent("tides/archive")
    try Data([1]).write(to: file)
    let damaged = queue(link: .offline)
    try await damaged.open()
    #expect(await damaged.tides()[second.id]?.stations.isEmpty == true)
    #expect(await damaged.areas.first?.chart == second.chart)
    let gate = Suspension()
    let late = queue { await gate.fetch() }
    try await late.open()
    try await late.enqueueTides(second.id)
    try await gate.ready()
    let pending = try #require(await late.jobs.first)
    try await late.discard(pending.id)
    await gate.release(data)
    try await late.wait()
    #expect(await late.tides()[second.id]?.stations.isEmpty == true)
    let revoked = Mutex(false)
    let pendingRights = Suspension()
    let revokedQueue = Downloads(
      directory: directory, now: { date }, tidesEnabled: true,
      tideFetch: { await pendingRights.fetch() },
      tideAllowed: { right in
        right != .retain || !revoked.withLock { $0 }
      })
    try await revokedQueue.open()
    try await revokedQueue.enqueueTides(second.id)
    try await pendingRights.ready()
    revoked.withLock { $0 = true }
    await pendingRights.release(data)
    try await revokedQueue.wait()
    #expect(await revokedQueue.tides()[second.id]?.stations.isEmpty == true)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    let revokedJob = try #require(await revokedQueue.jobs.first)
    try await revokedQueue.discard(revokedJob.id)
    let retry = queue { data }
    try await retry.open()
    try await retry.enqueueTides(second.id)
    try await retry.wait()
    #expect(await retry.tides()[second.id]?.stations == layer.stations)
    try await retry.remove(second.id)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}
