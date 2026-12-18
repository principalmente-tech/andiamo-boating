import Coast
import Foundation
import Testing

@Test func reopenCold() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  var s = Snapshot()
  s.first = Point(-7.1, 34)
  s.second = Point(-6, 35)
  #expect(!s.canDownload)
  s.first = Point(8.9, 44.3)
  s.second = Point(9.1, 44.4)
  #expect(s.canDownload)
  s.area = s.selection
  s.downloaded = Date(timeIntervalSince1970: 12345)
  s.features = [
    Feature(id: "pier", kind: "pier", name: "Δ", paths: [[Point(8.91, 44.31), Point(9.07, 44.35)]])
  ]
  s.selectedID = "pier"
  s.span = 0.02
  s.center = Point(8.99, 44.33)
  #expect(s.matches(s.center, tolerance: 0.0001).first?.id == "pier")
  try await ChartEngine(directory: directory).save(s)
  let restored = await ChartEngine(directory: directory).restore()
  #expect(restored == s)
}

private actor Capture: RangeTransport {
  var requests = [String]()
  func fetch(_ query: RangeQuery) async throws -> RangeReply {
    requests.append(query.range)
    throw CoastError.offline
  }
}

private func framed() -> Snapshot {
  var s = Snapshot()
  s.first = Point(8.94, 44.31)
  s.second = Point(9.03, 44.39)
  return s
}

private actor Barrier {
  var suspended: CheckedContinuation<Void, Never>?
  func wait() async { await withCheckedContinuation { suspended = $0 } }
  func ready() async { while suspended == nil { await Task.yield() } }
  func release() { suspended?.resume() }
}

@Test func rightsAndPrivacy() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  var sources = Source.registry
  sources[0].rights.remove(.retain)
  let capture = Capture()
  let denied = ChartEngine(directory: dir, transport: capture, sources: sources)
  var copy = framed()
  await #expect(throws: CoastError.unsupported) { try await denied.download(copy) }
  let engine = ChartEngine(directory: dir, transport: capture)
  copy.first = Point(-8, 41)
  await #expect(throws: CoastError.unsupported) { try await engine.download(copy) }
  try await engine.save(copy)
  let local = await engine.restore()
  _ = local.matches(local.center, tolerance: 0.1)
  #expect(await capture.requests.isEmpty)
}

@Test(arguments: [false, true]) func lateResult(cancel: Bool) async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let gate = Barrier()
  let engine = ChartEngine(directory: dir, transport: Capture())
  let task = Task {
    try await engine.prepare(
      framed(),
      display: { cells, _, _ in
        await gate.wait()
        return Layer(revision: "old", features: [], covered: cells)
      },
      original: { _, _, _ in
        Issue.record("obsolete second request")
        throw CoastError.invalid
      })
  }
  await gate.ready()
  if cancel { task.cancel() } else { try await engine.save(Snapshot()) }
  await gate.release()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(await engine.restore().area == nil)
}

@Test func verifiedNeighbors() async throws {
  let engine = ChartEngine(transport: Capture())
  let snapshot = framed()
  let point = Point(8.95, 44.34)
  let pier = Feature(id: "p", kind: "pier", paths: [[point, Point(9.01, 44.34)]])
  let verified = try await engine.prepare(
    snapshot,
    display: { cells, _, _ in
      Layer(revision: "map", features: [], covered: [cells[0]])
    },
    original: { cells, _, _ in
      Layer(revision: "raw", features: [pier, pier], covered: cells, gaps: ["Light color unknown"])
    })
  #expect(verified.holes == [snapshot.selection!.cells[1]])
  #expect(verified.messages.first?.hasPrefix("Incomplete") == true)
  #expect(verified.features == [pier])
  #expect(verified.matches(point, tolerance: 0.00001) == [pier])
  #expect(verified.matches(Point(9.01, 44.34), tolerance: 0.00001).isEmpty)
  await #expect(throws: CoastError.mixed) {
    try await engine.prepare(
      snapshot, display: { cells, _, _ in Layer(revision: "map", features: [], covered: cells) },
      original: { _, _, _ in throw CoastError.mixed })
  }
}

@Test func firstSaveThenPan() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let engine = ChartEngine(directory: dir, transport: Capture())
  var chart = await engine.restore()
  chart.span = 3
  try await engine.save(chart)
  chart.span = 2
  try await engine.save(chart)
  #expect(await ChartEngine(directory: dir, transport: Capture()).restore().span == 2)
}

@Test func expiryAndWithdrawal() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let time = Date(timeIntervalSince1970: 50)
  var snapshot = framed()
  snapshot.area = snapshot.selection
  snapshot.features = [Feature(id: "x", kind: "light", paths: [[snapshot.first!]])]
  snapshot.selectedID = "x"
  snapshot.expires = time
  try LocalStore(directory: dir).write(snapshot)
  let old = await ChartEngine(directory: dir, clock: { time }).restore()
  #expect(
    old.features.isEmpty && old.selectedID == nil
      && old.messages.contains(CoastError.expired.rawValue))
  let denied = await ChartEngine(
    directory: dir, clock: { time.addingTimeInterval(-1) }, sources: []
  ).restore()
  #expect(denied.features.isEmpty && denied.messages.contains(CoastError.unsupported.rawValue))
}
