import Foundation
import Testing

@testable import Coast

private let epoch = Date(timeIntervalSince1970: 1_750_000_000)
private let bay = Bounds(Point(8, 42), Point(9, 43))
private let area = UUID()
private func sample(
  _ name: String = "1", _ offset: Double = 0, _ action: NoticeAction = .issue, _ refs: [String] = []
) -> Notice {
  Notice(
    authority: "port", series: "test", identifier: name, issued: epoch + offset,
    start: epoch + offset, end: epoch + 3600, kind: .closure, title: "Closed", wording: "Official",
    scope: "Bay", credit: "Port", shapes: [.point(bay.center)], action: action, references: refs)
}
private func update(
  _ log: inout WarningLog, _ items: [Notice], _ time: Date = epoch, _ gap: WarningGap? = nil
) {
  log.apply(
    Bulletin(notices: items, gap: gap, issued: time, until: time + 200000, completeBounds: bay),
    family: .navigation,
    area: area, bounds: bay, at: time)
}
private func read(_ log: WarningLog, _ time: Date = epoch) -> WarningBoard {
  log.board([area: bay], windows: [:], now: time)
}
@Test func warningIdentity() throws {
  var log = WarningLog()
  let first = sample()
  var other = first
  other.series = "different"
  update(&log, [first, other, first])
  #expect(read(log).summary([area]).current.count == 2)
  var revised = sample("2", 10, .update, ["1"])
  revised.start = epoch + 50
  update(&log, [revised], epoch + 10)
  #expect(read(log, epoch + 49).notice(first.id)?.identifier == "1")
  #expect(read(log, epoch + 50).notice(first.id)?.identifier == "2")
  update(&log, [sample("3", 60, .cancel, ["2", "unknown"])], epoch + 60)
  #expect(read(log, epoch + 60).notice(first.id)?.review == true)
  update(&log, [sample("4", 70, .cancel, ["2"])], epoch + 70)
  update(&log, [first], epoch + 80)
  update(&log, [], epoch + 90, .offline)
  let board = read(log, epoch + 100)
  #expect(board.notice(first.id)?.endedAt == epoch + 70)
  #expect(board.summary([area]).current.map(\.id) == [other.id])
  #expect(board.summary([area]).checks.first?.successful == epoch + 80)
  #expect(read(log, epoch + 3600).summary([area]).current.isEmpty)
}
@Test func warningScope() {
  var log = WarningLog()
  update(&log, [])
  #expect(read(log).summary([area]).checks.first?.status == "No notices reported for this area")
  #expect(read(log).summary([area]).checks.last?.gap == .missing)
  #expect(read(log, epoch + 1200).summary([area]).checks.first?.gap == .stale)
  update(&log, [], epoch + 1300, .incomplete)
  #expect(read(log, epoch + 1300).summary([area]).checks.first?.gap == .incomplete)
}
@Test func warningBusy() {
  let board = WarningBoard.busy(at: bay.center, now: epoch)
  let summary = board.summary(Set(board.areas.keys))
  #expect(summary.current.count == 1 && summary.upcoming.count == 3)
  #expect(summary.uncertain.count == 1 && summary.regional.count == 1)
  #expect(summary.ordered.first?.kind == .closure)
}

@Test func warningStorage() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = WarningStore(directory: dir)
  var log = WarningLog()
  var restricted = sample("9")
  restricted.retainUntil = nil
  restricted.wording = "Forbidden"
  update(&log, [sample(), restricted])
  update(&log, [sample("2", 10, .cancel, ["1"])], epoch + 10)
  try store.save(log, at: epoch + 15)
  let db = try Database(dir)
  try db.execute("UPDATE blocks SET data=x'00'")
  let restored = try store.load()
  #expect(restored.compromised)
  #expect(restored.events.count == 2)
  #expect(read(restored, epoch + 20).notice(sample().id)?.action == .cancel)
  #expect(
    try !Data(contentsOf: dir.appendingPathComponent("chart.sqlite")).contains(
      Data("Forbidden".utf8)))
}
@Test func warningGeometry() {
  let ring = [Point(7, 41), Point(10, 41), Point(10, 44), Point(7, 44), Point(7, 41)]
  #expect(NoticeShape.polygon([ring]).intersects(bay))
  #expect(
    !NoticeShape.polygon([
      ring, ring.map { Point(8.5 + ($0.lon - 8.5) * 0.6, 42.5 + ($0.lat - 42.5) * 0.6) },
    ]).intersects(bay))
  #expect(NoticeShape.line([Point(7, 42), Point(12, 42)]).intersects(bay))
}
@Test func warningDedup() {
  var log = WarningLog()
  update(&log, [sample()], epoch + 5)
  update(&log, [sample()], epoch + 10)
  #expect(log.events.count == 1)
}
@Test func warningTransport() async throws {
  let url = URL(string: "https://example.invalid/public")!
  for (status, gap) in [
    (304, WarningGap.stale), (401, .unauthorized), (429, .limited), (404, .missing), (503, .failed),
    (200, .stale),
  ] {
    let session = WarningSession(
      bytes: 100, requests: 1, mobile: false, link: { .wifi }, now: { epoch },
      transport: { _, _, _ in
        WarningPacket(
          status: status, media: "application/xml", data: Data(), date: epoch - 1300, retry: "600")
      })
    await #expect(throws: gap) { try await session.fetch(url) }
    if status == 429 { #expect(await session.retry == epoch + 600) }
  }
}

private actor Requests {
  var urls = [URL]()
  func packet(_ url: URL, _ cap: Int, _ mobile: Bool) async throws -> WarningPacket {
    urls.append(url)
    return WarningPacket(status: 429, media: "", data: Data(), date: epoch, retry: "3600")
  }
}
@Test func warningQueue() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let requests = Requests()
  let map: ChartEngine.Extractor = { cells, _, _ in
    Layer(revision: "map", features: [], covered: cells)
  }
  let queue = Downloads(
    directory: dir, now: { epoch }, warningsEnabled: true, display: map, original: map)
  await queue.useWarningTransport(requests.packet)
  try await queue.open()
  let bounds = Bounds(Point(5.90, 43.08), Point(5.98, 43.12))
  try await queue.enqueue(bounds, window: RequestWindow(epoch))
  try await queue.wait()
  let id = try #require(await queue.areas.first?.id)
  #expect(await requests.urls.count == 2)
  try await queue.rename(id, name: "PRIVATE")
  try await queue.refreshWarnings(id)
  try await queue.wait()
  #expect(await requests.urls.count == 2)
  #expect(await queue.warnings().summary([id]).checks.allSatisfy { $0.gap == .limited })
  let cold = Downloads(
    directory: dir, now: { epoch + 60 }, warningsEnabled: true, link: { .offline })
  try await cold.open()
  #expect(await cold.warnings().summary([id]).checks.allSatisfy { $0.gap == .limited })
  #expect(
    await requests.urls.allSatisfy {
      !$0.absoluteString.contains("PRIVATE") && !$0.absoluteString.contains("5.90")
    })
}

@Test func warningExpiryCannotProveEmpty() {
  var log = WarningLog()
  var brief = sample()
  brief.end = epoch + 10
  update(&log, [brief])
  #expect(read(log, epoch + 10).summary([area]).checks.first?.gap != nil)
}
@Test func warningWindow() {
  var log = WarningLog()
  var next = sample("2")
  next.start = epoch + 100
  next.end = nil
  update(&log, [sample(), next])
  var dates = RequestWindow(epoch)
  dates.start = epoch + 5000
  dates.end = epoch + 6000
  let snapshot = log.board([area: bay], windows: [area: dates], now: epoch)
  #expect(snapshot.summary([area]).current.count == 1)
  #expect(snapshot.summary([area]).upcoming.count == 1)
  #expect(read(log, epoch + 100).summary([area]).current.count == 2)
  #expect(read(log, epoch + 6000).summary([area]).current.count == 1)
}
@Test func warningWithdrawal() {
  var log = WarningLog()
  var short = sample()
  short.retainUntil = epoch + 10
  update(&log, [short, sample("2")])
  #expect(log.purge(at: epoch + 10, online: true, permitted: { _ in true }) == true)
  #expect(log.events.count == 1)
  #expect(log.purge(at: epoch + 10, online: true, permitted: { _ in false }) == true)
  #expect(log.events.isEmpty)
  #expect(read(log, epoch + 10).summary([area]).checks.first?.gap == .online)
}

@Test func warningConflictAndReplacement() {
  var log = WarningLog()
  let original = sample()
  update(&log, [original])
  var weaker = sample("1", 10)
  weaker.shapes = [.point(Point(10, 43))]
  weaker.end = epoch + 12
  update(&log, [weaker], epoch + 10, .incomplete)
  let board = read(log, epoch + 20)
  #expect(board.summary([area]).current.count == 1)
  #expect(board.notice(original.id)?.review == true)
  var replacement = sample("2", 30, .update, ["1"])
  replacement.end = epoch + 50
  update(&log, [replacement], epoch + 30)
  #expect(read(log, epoch + 40).notice(original.id)?.identifier == "2")
  #expect(read(log, epoch + 50).summary([area]).current.isEmpty)
}
@Test func warningIncompleteScope() {
  var log = WarningLog()
  let part = Bounds(bay.center, Point(9, 43))
  log.apply(
    Bulletin(notices: [], gap: nil, issued: epoch, until: epoch + 200000, completeBounds: part),
    family: .navigation, area: area, bounds: bay, at: epoch)
  #expect(read(log).summary([area]).checks.first?.gap == .incomplete)
  update(&log, [sample()], epoch + 60)
  update(&log, [], epoch + 90, .timeout)
  let board = read(log, epoch + 90)
  #expect(board.summary([area]).current.count == 1)
  #expect(board.summary([area]).checks.first?.successful == epoch + 60)
}
@Test func warningNoLiveOutsideScope() async {
  for family in WarningFamily.allCases {
    let session = WarningSession(
      bytes: 1, requests: 1, mobile: false, link: { .wifi }, now: { epoch },
      transport: { _, _, _ in
        Issue.record("Out of area")
        throw WarningGap.failed
      })
    let outside = Bounds(Point(12.001, 42), Point(13, 43))
    let response = await family.check(outside, at: epoch, session: session)
    #expect(response.gap == .unsupported)
    #expect(await session.count == 0)
  }
}

@Test func warningStalledReplacement() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let now = try Date("2026-12-18T12:00:00Z", strategy: .iso8601)
  let existing = UUID()
  let store = LocalStore(directory: dir)
  var chart = Snapshot()
  chart.area = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  chart.downloaded = now - 600
  chart.revisions = ["a", "b"]
  try store.promote(chart, id: existing, name: "Private", pinned: false)
  let queue = Downloads(
    directory: dir, now: { now }, warningsEnabled: true,
    display: { _, _, _ in throw CoastError.offline })
  let data = Data(
    NavigationFeedTests().xml.replacingOccurrences(of: "CAUTION", with: "NAVIGATION PROHIBITED")
      .utf8)
  await queue.useWarningTransport { url, _, _ in
    guard url.host == "services.ping-info-nautique.fr" else { throw WarningGap.timeout }
    return WarningPacket(status: 200, media: "application/xml", data: data, date: now)
  }
  try await queue.open()
  let replacement = Bounds(Point(3, 43), Point(3.10, 43.06))
  let job = try await queue.enqueue(replacement, window: RequestWindow(now), replacing: existing)
  try await queue.wait()
  let board = await queue.warnings()
  #expect(board.summary([existing]).current.isEmpty)
  #expect(board.summary([job]).current.first?.kind == .closure)
  #expect(board.summary([job]).checks.last?.gap == .timeout)
  #expect(await queue.areas.first?.chart.downloaded == now - 600)
  let cold = Downloads(directory: dir, now: { now + 20 }, warningsEnabled: true, link: { .offline })
  try await cold.open()
  #expect(await cold.warnings().summary([job]).current.first?.kind == .closure)
}

@Test func warningDisputedCancellationCannotReleaseClosure() {
  for scenario in ["review", "unknown", "tie", "unreferenced"] {
    var log = WarningLog()
    let first = sample("Z")
    var change = sample("A", 10, .cancel, ["Z"])
    switch scenario {
    case "review": change.review = true
    case "unknown": change.references = ["Z", "unknown"]
    case "tie": change.issued = first.issued
    default:
      change.action = .update
      change.identifier = first.identifier
      change.references = []
      change.end = epoch + 12
    }
    update(&log, [change, first], epoch + 10)
    let board = read(log, epoch + 20)
    #expect(board.notice(first.id)?.review == true, "\(scenario)")
    #expect(board.passageNotices.map(\.id) == [first.id], "\(scenario)")
  }
}

@Test func warningScheduledRevisionCannotReviveCancelledIncident() {
  var log = WarningLog()
  let first = sample()
  var revision = sample("2", 10, .update, ["1"])
  revision.start = epoch + 90
  let cancel = sample("3", 20, .cancel, ["1"])
  update(&log, [first, revision, cancel], epoch + 20)
  #expect(read(log, epoch + 20).passageNotices.isEmpty)
  #expect(read(log, epoch + 90).passageNotices.isEmpty)
}

@Test func warningPartialResponseCannotEraseIssueWatermark() {
  var log = WarningLog()
  update(&log, [sample()])
  log.apply(
    Bulletin(notices: [], gap: .incomplete), family: .navigation, area: area, bounds: bay,
    at: epoch + 10)
  log.apply(
    Bulletin(notices: [], gap: nil, issued: epoch - 1, until: epoch + 200000, completeBounds: bay),
    family: .navigation, area: area, bounds: bay, at: epoch + 20)
  let check = read(log, epoch + 20).navigationChecks.first
  #expect(check?.gap == .stale)
  #expect(check?.successful == epoch)
  #expect(check?.issued == epoch)
}

@Test func warningClockBoundariesAndRights() throws {
  var log = WarningLog()
  var first = sample("A")
  first.kind = .marine
  first.title = "Exercise · Severe marine warning"
  let reviseAt = epoch + 80
  var updated = sample("B", 1, .update, ["A"])
  updated.kind = .marine
  updated.start = reviseAt
  var cancellation = sample("C", 2, .cancel, ["B"])
  cancellation.kind = .marine
  cancellation.start = epoch + 100
  let weather = Bulletin(notices: [first, updated, cancellation])
  log.apply(weather, family: .weather, area: area, bounds: bay, at: epoch + 2)
  var limited = sample("D")
  limited.retainUntil = epoch + 90
  update(&log, [limited], epoch + 2)
  let board = read(log, epoch + 2)
  #expect(board.passageNotices.first { $0.identifier == "A" }?.end == reviseAt)
  #expect(board.passageNotices.first { $0.identifier == "B" }?.end == cancellation.start)
  let changed = board.advanced(to: reviseAt)
  #expect(changed.notice(first.id)?.identifier == "B")
  let restricted = changed.advanced(to: epoch + 90)
  #expect(restricted.navigationChecks.first?.gap == .online)
  #expect(restricted.notice(limited.id) == nil)
  #expect(restricted.passageNotices.map(\.id) == [first.id])
  let ended = restricted.advanced(to: epoch + 100)
  #expect(ended.notice(first.id)?.action == .cancel)
  #expect(ended.summary([area]).current.isEmpty)
  #expect(ended.passageNotices.isEmpty)
}

@Test func warningDocumentedSupersessionIsScoped() throws {
  var log = WarningLog()
  var other = sample("2")
  other.series = "Elsewhere"
  var edge = sample("3")
  edge.shapes = [.line([bay.center, Point(10, 42)])]
  let original = sample()
  update(&log, [original, other, edge])
  update(&log, [], epoch + 5)
  #expect(read(log, epoch + 5).passageNotices.count == 3)
  for (time, gap) in [(epoch + 10, WarningGap.incomplete), (epoch + 20, nil)] {
    let bulletin = Bulletin(
      notices: [], gap: gap, issued: time, until: time + 200000, completeBounds: bay,
      superseding: (original.authority, original.series))
    log.apply(bulletin, family: .navigation, area: area, bounds: bay, at: time)
    #expect(read(log, time).passageNotices.count == (gap == nil ? 2 : 3))
  }
  let saved = try JSONDecoder().decode(WarningLog.self, from: JSONEncoder().encode(log))
  var cold = saved
  update(&cold, [original], epoch + 30)
  let result = read(cold, epoch + 30)
  #expect(result.notice(original.id)?.endedAt == epoch + 20)
  #expect(Set(result.passageNotices.map(\.id)) == [other.id, edge.id])
}

@Test func warningUnlocatedRepeatKeepsMappedAdvisory() {
  var log = WarningLog()
  var item = sample()
  item.kind = .navigation
  update(&log, [item])
  var uncertain = item
  uncertain.issued = epoch + 40
  uncertain.review = true
  uncertain.shapes = []
  update(&log, [uncertain], epoch + 40, .incomplete)
  let board = read(log, epoch + 41)
  #expect(board.notice(item.id)?.review == true)
  #expect(board.passageNotices.first?.shapes == item.shapes)
}
