import Foundation
import Testing

@testable import Coast

private actor PieceSource: RangeTransport {
  var calls = [RangeQuery]()
  let tag: String?
  let size: Int
  let status: Int
  init(_ tag: String? = "\"a\"", size: Int = 80, status: Int = 206) {
    self.tag = tag
    self.size = size
    self.status = status
  }
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    calls.append(request)
    return RangeReply(
      status: status, media: "application/octet-stream",
      contentRange: "bytes \(request.range.dropFirst(6))/\(size)", length: request.limit,
      validator: tag, body: Data(count: request.limit))
  }
}
private let pieceQuery = RangeQuery(
  url: URL(string: "https://build.protomaps.com/20261216.pmtiles")!, range: "bytes=0-7",
  validator: nil, limit: 8, media: ["application/octet-stream"])

@Test func testPieceReuse() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = PieceSource()
  let first = Pieces(directory: dir, transport: source, limit: 12, mobile: false)
  try await first.validate()
  _ = try await first.fetch(pieceQuery)
  let next = Pieces(directory: dir, transport: source, limit: 12, mobile: false)
  #expect(await source.calls.count == 1)
  try await next.validate()
  _ = try await next.fetch(pieceQuery)
  let calls = await source.calls
  #expect(calls.map(\.limit) == [8, 1])
  #expect(calls.last?.validator == "\"a\"")
  let stats = await next.stats()
  #expect(stats.bytes == 9 && stats.requests == 2 && stats.reused == 8)
  for change in [
    PieceSource(nil), PieceSource("W/\"a\""), PieceSource("\"b\""), PieceSource(size: 90),
    PieceSource(status: 410),
  ] {
    let invalid = Pieces(directory: dir, transport: change, limit: 100, mobile: false)
    await #expect(throws: PieceError.restart) { try await invalid.validate() }
  }
}
@Test func testPieceLimits() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = PieceSource()
  let limited = Pieces(directory: dir, transport: source, limit: 7, mobile: false)
  await #expect(throws: PieceError.overrun) { try await limited.fetch(pieceQuery) }
  #expect(await limited.stats().required == 8)
  let quota = Pieces(
    directory: dir, transport: source, limit: 80, mobile: false, quota: 1, weight: 2)
  await #expect(throws: PieceError.quota) { try await quota.fetch(pieceQuery) }
  let mobile = Pieces(
    directory: dir, transport: source, limit: 80, mobile: false, link: { .mobile })
  await #expect(throws: PieceError.mobile) { try await mobile.fetch(pieceQuery) }
  let constrained = Pieces(
    directory: dir, transport: source, limit: 80, mobile: true, link: { .constrained })
  await #expect(throws: PieceError.constrained) { try await constrained.fetch(pieceQuery) }
  let disk = Pieces(directory: dir, transport: source, limit: 80, mobile: false, available: { 0 })
  await #expect(throws: PieceError.space) { try await disk.fetch(pieceQuery) }
  #expect(await source.calls.isEmpty)
}

@Test func testPieceCorruption() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = PieceSource()
  let first = Pieces(directory: dir, transport: source, limit: 100, mobile: false)
  _ = try await first.fetch(pieceQuery)
  let stats = try Pieces.savedStats(directory: dir)
  #expect(stats?.bytes == 8)
  let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
  let payload = try #require(files.first { $0.lastPathComponent != "ranges" })
  try Data(count: 52).write(to: payload)
  let second = Pieces(directory: dir, transport: source, limit: 100, mobile: false)
  try await second.validate()
  await #expect(throws: PieceError.restart) { try await second.fetch(pieceQuery) }
  #expect(await source.calls.count == 2)
}

@Test func testPieceRateLimit() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = PieceSource(status: 429)
  for _ in 0..<2 {
    let attempt = Pieces(directory: dir, transport: source, limit: 100, mobile: false)
    await #expect(throws: PieceError.rateLimited) { try await attempt.fetch(pieceQuery) }
  }
  #expect(await source.calls.count == 1)
}

private actor InterruptedRaw: RangeTransport {
  let bytes: Data
  var requests = [RangeQuery]()
  init() throws {
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    bytes = try Data(contentsOf: base.appendingPathComponent("Scripts/raw/seam.parquet"))
  }
  func fetch(_ query: RangeQuery) throws -> RangeReply {
    requests.append(query)
    if requests.count == 5 {
      query.meter?.receive(3)
      throw CoastError.offline
    }
    let start = Int(query.range.dropFirst(6).prefix { $0 != "-" }) ?? bytes.count - query.limit
    let end = start + query.limit
    return RangeReply(
      status: 206, media: "application/vnd.apache.parquet",
      contentRange: "bytes \(start)-\(end-1)/\(bytes.count)", length: query.limit,
      validator: "\"one\"", body: bytes.subdata(in: start..<end))
  }
}

@Test func testPieceRawResume() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = try InterruptedRaw()
  let cells = Bounds(Point(8.9, 44.2), Point(9.1, 44.4)).cells
  let interrupted = Pieces(directory: dir, transport: source, limit: 1 << 20, mobile: false)
  await #expect(throws: PieceError.offline) { try await extractRaw(cells, transport: interrupted) }
  let resumed = Pieces(directory: dir, transport: source, limit: 1 << 20, mobile: false)
  try await resumed.validate()
  let result = try await extractRaw(cells, transport: resumed)
  #expect(result.covered == cells)
  #expect(result.features.first?.name == "Píer")
  let trace = await source.requests
  #expect(trace[5].limit == 1 && trace[5].validator == "\"one\"")
  #expect(trace[4].range == trace[6].range)
  let totals = await resumed.stats()
  #expect(totals.requests == trace.count)
  #expect(totals.bytes == trace.reduce(0) { $0 + $1.limit } - trace[4].limit + 3)
  #expect(totals.reused == trace.prefix(4).reduce(0) { $0 + $1.limit })
  #expect(totals.projected == totals.bytes && totals.remainingRequests == 0)
}

@Test func testPieceEstimateBenchmarks() {
  let genoa = Estimate(
    bounds: Bounds(Point(8.484251, 43.966667), Point(9.415749, 44.633333)), retained: 2_237_960)
  let cyrenaica = Estimate(
    bounds: Bounds(Point(21.603219, 32.516667), Point(22.396781, 33.183333)), retained: 528928)
  #expect((genoa.low...genoa.high).contains(182_305_127))
  #expect((cyrenaica.low...cyrenaica.high).contains(45_817_649))
  #expect(genoa.requests >= 63 && cyrenaica.requests >= 27)
  #expect(genoa.peak == genoa.retained + genoa.additional)
  let box = Bounds(Point(8, 43), Point(10, 45))
  let first = Estimate(bounds: box, retained: 0)
  let update = Estimate(
    bounds: box, retained: 3_000_000, extraBytes: 300_000, extraRequests: 6, reuse: 1_000_000,
    weight: 3)
  #expect(update.high > 250_000_000)
  #expect(update.high == first.high - 700_000)
  #expect(update.cost == (first.requests + 6) * 3)
}

private final class PieceLink: @unchecked Sendable {
  private let lock = NSLock()
  private var value = TransferLink.wifi
  func read() -> TransferLink { lock.withLock { value } }
  func switchToMobile() { lock.withLock { value = .mobile } }
}

@Test func testPieceMobileSwitch() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = PieceLink()
  let source = PieceSource()
  let wifi = Pieces(directory: dir, transport: source, limit: 100, mobile: false, link: path.read)
  _ = try await wifi.fetch(pieceQuery)
  path.switchToMobile()
  let second = RangeQuery(
    url: pieceQuery.url, range: "bytes=8-15", validator: "\"a\"", limit: 8, media: pieceQuery.media)
  await #expect(throws: PieceError.mobile) { try await wifi.fetch(second) }
  #expect(await source.calls.count == 1)
  let permitted = Pieces(
    directory: dir, transport: source, limit: 100, mobile: true, link: path.read)
  try await permitted.validate()
  _ = try await permitted.fetch(second)
  #expect(await source.calls.map(\.mobileAllowed) == [false, true, true])
}

@Test func testPieceRevisedTotalIncludesResumeProbe() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = PieceSource()
  let first = Pieces(directory: dir, transport: source, limit: 15, mobile: false)
  _ = try await first.fetch(pieceQuery)
  let second = RangeQuery(
    url: pieceQuery.url, range: "bytes=8-15", validator: "\"a\"", limit: 8, media: pieceQuery.media)
  await #expect(throws: PieceError.overrun) { try await first.fetch(second) }
  let revised = await first.stats().required
  #expect(revised == 17)
  let resumed = Pieces(directory: dir, transport: source, limit: revised, mobile: false)
  try await resumed.validate()
  _ = try await resumed.fetch(second)
  #expect(await resumed.stats().bytes == revised)
}
