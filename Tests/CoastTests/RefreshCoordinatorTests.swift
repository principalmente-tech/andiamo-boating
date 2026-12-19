import Foundation
import Synchronization
import Testing

@testable import Coast

private final class ReplayLink: Sendable {
  let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
  let path = Mutex(TransferLink.offline)
  let requests = Mutex([String]())
  var now: Date { time.withLock { $0 } }
  var link: TransferLink { path.withLock { $0 } }
  func advance(_ seconds: Double) { time.withLock { $0 += seconds } }
  func record(_ layer: String) -> WarningPacket {
    requests.withLock { $0.append(layer) }
    return WarningPacket(status: 200, media: "text/html", data: Data(), date: now)
  }
  var log: [String] { requests.withLock { $0 } }
}

@Test func refreshCoordinatorPriority() async throws {
  let wire = ReplayLink()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let id = UUID()
  var map = Snapshot()
  map.area = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  map.revisions = ["pm/4.15.2/20261216/z12/test", "raw"]
  map.downloaded = wire.now
  map.request = RequestWindow(wire.now)
  try LocalStore(directory: folder).promote(map, id: id, name: "Training", pinned: false)
  let queue = Downloads(
    directory: folder, now: { wire.now }, warningsEnabled: true,
    forecastsEnabled: true, forecastTransport: { _, _, _ in wire.record("forecast") },
    link: { wire.link })
  try await queue.open()
  await queue.useWarningTransport { _, _, _ in wire.record("warning") }
  await queue.useReleaseTransport { _, _, _ in wire.record("map") }
  await queue.refreshVisible(.beforeStart, area: id)
  #expect(wire.log.isEmpty)
  wire.path.withLock { $0 = .constrained }
  await queue.refreshVisible(.beforeStart, area: id)
  let urgent = wire.log
  #expect(!urgent.isEmpty && urgent.allSatisfy { $0 == "warning" })
  wire.path.withLock { $0 = .mobile }
  async let a: Void = queue.refreshVisible(.beforeStart, area: id)
  async let b: Void = queue.refreshVisible(.beforeStart, area: id)
  _ = await (a, b)
  #expect(wire.log.dropFirst(urgent.count).first == "forecast")
  #expect(wire.log.last == "map")
  #expect(wire.log.filter { $0 == "map" }.count == 1)
  let initial = wire.log
  wire.advance(599)
  await queue.refreshVisible(.visible, area: id)
  #expect(wire.log == initial)
  wire.advance(1)
  await queue.refreshVisible(.beforeStart, area: id)
  #expect(wire.log.dropFirst(initial.count).first == "warning")
  try await queue.setAutomaticRefresh(false)
  let paused = wire.log
  wire.advance(86400)
  await queue.refreshVisible(.beforeStart, area: id)
  #expect(wire.log == paused)
  await queue.refreshVisible(.manual, area: id)
  #expect(wire.log.last == "map" && wire.log.count > paused.count)
}

@Test func refreshWriteFailure() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let scene = try DepartureExercise(minute: 0)
  var map = scene.area.chart
  map.revisions = ["exercise", "coast"]
  try LocalStore(directory: folder).promote(map, id: scene.area.id, name: "Training", pinned: false)
  let queue = Downloads(directory: folder, now: { scene.board.now })
  try await queue.open()
  try await queue.savePersonal(scene.book)
  for side in [Course.home, .out] {
    var local = await queue.personal
    local.openPassage(local.passageID, side)
    try await queue.savePersonal(local)
    let check = try PassageResult(local, areas: await queue.areas, board: await queue.warnings())
    _ = try await queue.approvePassage(check)
  }
  let book = await queue.personal
  let trip = try #require(book.current)
  let areas = await queue.areas
  let board = await queue.warnings()
  let row = try #require(try PassageResult(book, areas: areas, board: board).preview)
  let save = try ComparisonSave(trip: trip, row: row, areas: areas, board: board, landmark: nil)
  let records = folder.appendingPathComponent("personal")
  let backup = folder.appendingPathComponent("backup")
  try FileManager.default.moveItem(at: records, to: backup)
  try FileManager.default.createDirectory(at: records, withIntermediateDirectories: false)
  await #expect(throws: CocoaError.self) { try await queue.saveComparison(save) }
  #expect(await queue.personal.current?.revisions.count == 1)
  try FileManager.default.removeItem(at: records)
  try FileManager.default.moveItem(at: backup, to: records)
  let saved = try await queue.saveComparison(save)
  #expect(saved.current?.revisions.count == 2)
  await #expect(throws: PlotError.stale) { try await queue.saveComparison(save) }
}

@Test func refreshStatusWhileOff() async throws {
  let wire = ReplayLink()
  wire.path.withLock { $0 = .wifi }
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let id = UUID()
  var map = Snapshot()
  let box = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  map.area = box
  map.revisions = ["synthetic", "raw"]
  map.downloaded = wire.now
  try LocalStore(directory: folder).promote(map, id: id, name: "Training", pinned: false)
  var log = WarningLog()
  for family in WarningFamily.allCases {
    log.apply(
      Bulletin(
        notices: [], gap: nil, issued: wire.now, until: wire.now + 200000, completeBounds: box),
      family: family, area: id, bounds: box, at: wire.now)
  }
  try WarningStore(directory: folder.appendingPathComponent("warnings")).save(log, at: wire.now)
  let queue = Downloads(directory: folder, now: { wire.now }, warningsEnabled: true)
  try await queue.open()
  await queue.refreshVisible(.beforeStart, area: id)
  try await queue.setAutomaticRefresh(false)
  #expect(await queue.warnings().summary([id]).checks.allSatisfy { $0.gap == nil })
  wire.advance(1200)
  #expect(await !queue.refreshStatus.joined().contains("No notices"))
  #expect(await queue.warnings().summary([id]).checks.allSatisfy { $0.gap == .stale })
}

@Test func refreshKnownIssueOrdering() {
  let epoch = Date(timeIntervalSince1970: 1_800_000_000)
  func row(_ issue: Double?, _ downloaded: Double) -> ForecastSeries {
    ForecastSeries(
      field: .gust, cell: Point(8, 42), grid: Point(8, 42), start: epoch,
      values: [11], retrieved: epoch + downloaded, issue: issue.map { epoch + $0 },
      expiry: epoch + 86400, revision: "Test", coarse: false)
  }
  let newest = row(2, 3)
  let unknown = row(nil, 4)
  let obsolete = row(1, 5)
  for rows in [
    [newest, unknown, obsolete], [obsolete, unknown, newest], [unknown, newest, obsolete],
  ] {
    #expect(rows.sorted(by: ForecastSeries.newest).first == newest)
  }
}

@Test func refreshClockChart() async throws {
  let wire = ReplayLink()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  var map = Snapshot()
  let box = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  map.area = box
  map.revisions = ["synthetic", "raw"]
  map.downloaded = wire.now
  map.expires = wire.now + 60
  try LocalStore(directory: folder).promote(map, id: UUID(), name: "Training", pinned: false)
  let queue = Downloads(directory: folder, now: { wire.now }, link: { wire.link })
  try await queue.open()
  try await queue.setAutomaticRefresh(false)
  wire.advance(59)
  #expect(await queue.chart(Snapshot()).hasDetail(at: box.center))
  wire.advance(1)
  #expect(await !queue.chart(Snapshot()).hasDetail(at: box.center))
}

private actor DelayedCheck {
  var waiting: CheckedContinuation<Void, Never>?
  func response() async -> WarningPacket {
    await withCheckedContinuation { waiting = $0 }
    return WarningPacket(status: 200, media: "text/html", data: Data(), date: nil)
  }
  func finish() { waiting?.resume() }
}

@Test func refreshCancelledResponse() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let wire = ReplayLink()
  let delay = DelayedCheck()
  let id = UUID()
  var map = Snapshot()
  map.area = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  map.revisions = ["synthetic", "raw"]
  map.downloaded = wire.now
  try LocalStore(directory: dir).promote(map, id: id, name: "Training", pinned: false)
  let queue = Downloads(
    directory: dir, now: { wire.now }, forecastsEnabled: true,
    forecastTransport: { _, _, _ in await delay.response() })
  try await queue.open()
  let pending = Task { await queue.refreshVisible(.beforeStart, area: id) }
  for _ in 0..<500 where await delay.waiting == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(await delay.waiting != nil)
  try await queue.setAutomaticRefresh(false)
  await delay.finish()
  await pending.value
  #expect(await queue.areas.first?.forecastRevision == nil)
  #expect(await !queue.refreshing)
}

@Test(arguments: [false, true]) func thermalRefresh(hot: Bool) async throws {
  let wire = ReplayLink()
  wire.path.withLock { $0 = .wifi }
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let id = UUID()
  var map = Snapshot()
  map.area = Bounds(Point(5.9, 43.08), Point(5.98, 43.12))
  map.revisions = ["pm/4.15.2/20261216/z12/test", "raw"]
  map.downloaded = wire.now
  map.request = RequestWindow(wire.now)
  try LocalStore(directory: folder).promote(map, id: id, name: "Training", pinned: false)
  let queue = Downloads(
    directory: folder, now: { wire.now }, warningsEnabled: true,
    forecastsEnabled: true, forecastTransport: { _, _, _ in wire.record("forecast") },
    link: { wire.link })
  try await queue.open()
  await queue.useWarningTransport { _, _, _ in wire.record("warning") }
  await queue.useReleaseTransport { _, _, _ in wire.record("map") }
  await queue.setPower(low: !hot, hot: hot)
  let path = [Point(5.92, 43.09), Point(5.95, 43.1)]
  await queue.refreshVisible(.beforeStart, area: id, areaOnly: true, guided: path)
  #expect(wire.log.first == "warning")
  #expect(wire.log.contains("forecast"))
  #expect(!wire.log.contains("map"))
  let initial = wire.log
  try await queue.setAutomaticRefresh(false)
  await queue.setPower(low: false, hot: false)
  wire.advance(86400)
  await queue.refreshVisible(.beforeStart, area: id, areaOnly: true, guided: path)
  #expect(wire.log == initial)
}
