import Foundation
import Testing

@testable import Coast

private let clockOrigin = Date(timeIntervalSince1970: 1_800_000_000)
private let probeURL = URL(string: "https://example.invalid/forecast")!

private actor Conditional {
  var count = 0
  var charges = 0
  func bill() { charges += 1 }
  func get(_ url: URL, _ limit: Int, _ mobile: Bool) async throws -> WarningPacket {
    count += 1
    try await Task.sleep(for: .milliseconds(40))
    let found = RequestPolicy.validator == "\"A\""
    return WarningPacket(
      status: found ? 304 : 200, media: "application/json", data: found ? Data() : Data([1]),
      date: clockOrigin, etag: "\"A\"")
  }
}

@Test func warningRefreshConditional() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let http = CheckHTTP(directory: dir, now: { clockOrigin })
  let wire = Conditional()
  @Sendable func run() async throws -> WarningPacket {
    try await http.fetch(
      probeURL, limit: 200, mobile: true, transport: wire.get, cache: true,
      charge: { await wire.bill() })
  }
  async let first = run()
  async let second = run()
  let (a, b) = try await (first, second)
  #expect(!a.revalidated && !b.revalidated)
  #expect(await wire.count == 1)
  #expect(await wire.charges == 1)
  let validated = try await run()
  #expect(validated.revalidated && validated.data == a.data)
  #expect(validated.downloaded == clockOrigin)
  await http.invalidate()
  #expect(try await run().revalidated == false)
}
@Test func warningRefreshCooldown() async throws {
  for (status, wait) in [(401, 86400.0), (429, 1800), (502, 30), (0, 30)] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    @Sendable func run(_ offset: Double) async throws -> WarningPacket {
      let http = CheckHTTP(directory: dir, now: { clockOrigin + offset }, jitter: { 0 })
      return try await http.fetch(
        probeURL, limit: 100, mobile: true,
        transport: { _, _, _ in
          if status == 0 && offset == 0 { throw URLError(.timedOut) }
          return WarningPacket(
            status: status, media: "", data: Data(), date: clockOrigin,
            retry: status == 429 ? "1800" : nil)
        }, cache: true)
    }
    _ = try? await run(0)
    await #expect(throws: WarningGap.limited) { try await run(wait - 1) }
    _ = try await run(wait)
  }
}

private func mapSample() -> Snapshot {
  var chart = Snapshot()
  chart.area = Bounds(Point(7.9, 39.9), Point(10.1, 40.1))
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(7.9, 39), Point(7.9, 41)]])
  ]
  chart.downloaded = clockOrigin
  chart.revisions = ["pm/4.15.2/20261216/z12/etag", "raw"]
  return chart
}

@Test func warningRefreshStaleReview() throws {
  let week = 7 * 86400.0
  var area = SavedArea(id: UUID(), name: "Exercise", chart: mapSample())
  func check(_ elapsed: Double) throws -> LegCheck {
    try LegCheck(
      path: [Point(8, 40), Point(10, 40)], areas: [area], notices: [], now: clockOrigin + elapsed)
  }
  let proof = try ReviewProof(check(0))
  #expect(try proof.equivalent(to: check(week - 1)))
  #expect(try !proof.equivalent(to: check(week)))
  let saved = try JSONEncoder().encode(ReviewProof(check(week)))
  let renewed = try JSONDecoder().decode(ReviewProof.self, from: saved)
  #expect(try renewed.equivalent(to: check(week + 100)))
  area.release.successful = clockOrigin + week + 200
  #expect(try renewed.equivalent(to: check(week + 201)))
  #expect(try !renewed.equivalent(to: check(2 * week + 200)))
  #expect(!area.release.updateAvailable)
}

@Test func warningRefreshRelease() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let maps = LocalStore(directory: dir)
  let id = UUID()
  try maps.promote(mapSample(), id: id, name: "Exercise", pinned: false)
  let queue = Downloads(directory: dir, now: { clockOrigin })
  try await queue.open()
  await queue.checkReleases { url, cap, _ in
    #expect(url == ReleaseIndex.url && cap <= 131072)
    let json =
      #"[{"key":"20270113.pmtiles","size":140000000000,"version":"4.15.2","uploaded":"2027-01-13T09:00:00.000Z"}]"#
    return WarningPacket(
      status: 200, media: "application/json", data: Data(json.utf8), date: clockOrigin)
  }
  #expect(await queue.areas.first?.release.updateAvailable == true)
  #expect(await queue.areas.first?.chart.downloaded == clockOrigin)
  let cold = Downloads(directory: dir, now: { clockOrigin + 86400 })
  try await cold.open()
  await cold.checkReleases { _, _, _ in
    WarningPacket(status: 200, media: "text/html", data: Data(), date: clockOrigin + 86400)
  }
  let area = try #require(await cold.areas.first)
  #expect(area.release.attempted == clockOrigin + 86400)
  #expect(area.release.successful == clockOrigin)
  #expect(area.chart.revisions == mapSample().revisions)
}
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_RELEASE"] == "1"))
func liveReleaseIndex() async throws {
  let packet = try await warningGET(ReleaseIndex.url, ReleaseIndex.cap, false)
  let now = Date()
  print(
    "Global display builds", now.ISO8601Format(), packet.status, packet.media, packet.data.count,
    "bytes", packet.cacheControl ?? "no directive", "ETag", packet.etag != nil, "Last-Modified",
    packet.modified != nil)
  print("Eligible build", try ReleaseIndex.build(packet, now: now))
}

@Test func warningRefreshRenewalPreservesReference() throws {
  let week = 7 * 86400.0
  var area = SavedArea(id: UUID(), name: "Exercise", chart: mapSample())
  var board = WarningBoard()
  board.now = clockOrigin
  var book = Personal()
  try book.start("Exercise", points: [Point(8, 40), Point(10, 40)])
  func review() throws -> PassageResult {
    try PassageResult(book, areas: [area], board: board)
  }
  let out = try review()
  try book.approve(out, current: out)
  try book.addReturn(reverse: true)
  let back = try review()
  try book.approve(back, current: back)
  let references = try #require(book.current?.revisions.map(\.id))
  board.now += week
  for side in [Course.home, .out] {
    book.openPassage(book.passageID, side)
    let check = try review()
    #expect(check.renewal && !check.reviewed && check.active.staleDetail)
    try book.approve(check, current: check)
    book = try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(book))
    #expect(try review().reviewed)
    #expect(book.current?.revisions.map(\.id) == references)
  }
  area.release.successful = board.now
  #expect(try review().reviewed)
  board.now += week
  #expect(try !review().reviewed)
}

@Test func warningRefreshNoStore() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let http = CheckHTTP(directory: dir, now: { clockOrigin })
  let packet = try await http.fetch(
    probeURL, limit: 500, mobile: true,
    transport: { _, _, _ in
      WarningPacket(
        status: 200, media: "application/json", data: Data([1]), date: clockOrigin, etag: "\"A\"",
        cacheControl: "private, no-store")
    }, cache: true)
  #expect(packet.noStore)
  await #expect(throws: WarningGap.stale) {
    try await http.fetch(
      probeURL, limit: 500, mobile: true,
      transport: { _, _, _ in
        #expect(RequestPolicy.validator == nil)
        return WarningPacket(status: 304, media: "", data: Data(), date: clockOrigin, etag: "\"A\"")
      }, cache: true)
  }
}
