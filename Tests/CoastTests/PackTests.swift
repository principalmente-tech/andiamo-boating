import Foundation
import Testing

@testable import Coast

private let now = Date(timeIntervalSince1970: 1_000_000)
private let box = Bounds(Point(9, 40), Point(9.2, 40.1))

@Test func packDates() {
  var dates = RequestWindow(now)
  #expect(dates.end.timeIntervalSince(now) == 172800)
  let tomorrow = now.addingTimeInterval(86400)
  #expect(dates.fresh(tomorrow).start == tomorrow)
  dates.start = now
  #expect(dates.fresh(tomorrow).start == now)
  #expect(dates.isPast(tomorrow))
  dates.end = now
  #expect(!dates.valid)
}

@Test func packHours() {
  let interval = RequestWindow(now)
  let older = Supplement(
    subject: "Wind", bounds: box, downloaded: now, valid: DateInterval(start: now, duration: 3600))
  let failed = Supplement(subject: "Wind", bounds: box, downloaded: now, failure: .offline)
  let retained = Supplement.resolve(previous: [older], updates: [failed], now: now)
  #expect(retained.first?.downloaded == now)
  #expect(retained.first?.valid == older.valid)
  #expect(retained.first?.failure == .offline)
  #expect(retained.first?.missing(interval).first?.duration == 169200.0)
  #expect(
    Supplement.resolve(previous: [older], updates: [failed], now: interval.end).first?.valid == nil)
}

private actor Trace {
  var starts = [Double]()
  var running = 0
  var peak = 0
  private var held: Bool
  init(held: Bool = false) { self.held = held }
  func release() { held = false }
  func display(_ cells: [Bounds]) async throws -> Layer {
    starts.append(cells[0].west)
    running += 1
    peak = max(peak, running)
    defer { running -= 1 }
    while held { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(45))
    return Layer(revision: "chart", features: [], covered: cells)
  }
}

private let complete: ChartEngine.Extractor = { cells, _, _ in
  Layer(
    revision: "raw",
    features: [Feature(id: "m", kind: "pier", name: "Μώλος", paths: [[cells[0].center]])],
    covered: cells)
}
private let partial: ChartEngine.Extractor = { cells, _, _ in
  Layer(revision: "partial", features: [], covered: [cells[0]])
}

@Test func packQueue() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trace = Trace(held: true)
  let queue = Downloads(
    directory: root, display: { cells, _, _ in try await trace.display(cells) }, original: complete)
  try await queue.open()
  let first = try await queue.enqueue(box, window: RequestWindow(now))
  let second = try await queue.enqueue(
    Bounds(Point(10, 40), Point(10.2, 40.1)), window: RequestWindow(now))
  try await queue.pause(second)
  await trace.release()
  try await queue.wait()
  #expect(await trace.starts == [9])
  let saved = try #require(await queue.areas.first)
  #expect(saved.chart.request?.attempt == first)
  var view = Snapshot()
  view.center = box.center
  view.selectedID = "m"
  try await queue.saveView(view)
  let restart = Downloads(directory: root, display: partial, original: complete)
  try await restart.open()
  #expect(await restart.jobs.first?.state == .paused)
  try await restart.resume(second)
  let update = try await restart.enqueue(box, window: RequestWindow(now), replacing: saved.id)
  try await restart.wait()
  #expect(await restart.areas.count == 2)
  #expect(await restart.jobs.first?.state == .partial)
  #expect(await restart.areas.first(where: { $0.id == saved.id })?.chart.holes.isEmpty == true)
  try await restart.saveSeparately(update)
  #expect(await restart.areas.count == 3)
  #expect(try LocalStore(directory: root).view().center == box.center)
  #expect(await trace.peak == 1)
}

@Test func packPinAndDiscard() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trace = Trace()
  let queue = Downloads(
    directory: root, display: { cells, _, _ in try await trace.display(cells) }, original: complete)
  try await queue.open()
  _ = try await queue.enqueue(box, window: RequestWindow(now))
  try await queue.wait()
  let saved = try #require(await queue.areas.first)
  var personal = Personal()
  personal.notes[UUID()] = "Keep"
  personal.plans = [Voyage(name: "Day", outbound: [box.center], home: [], activeAreas: [saved.id])]
  try await queue.savePersonal(personal)
  await #expect(throws: CoastError.self) { try await queue.remove(saved.id) }
  _ = try await queue.enqueue(box, window: RequestWindow(now), replacing: saved.id)
  try await queue.wait()
  #expect(await queue.areas.first?.pinnedChart != nil)
  personal.plans = []
  try await queue.savePersonal(personal)
  try await queue.releasePin(saved.id)
  _ = try await queue.enqueue(box, window: RequestWindow(now), replacing: saved.id)
  try await queue.remove(saved.id)
  try await queue.wait()
  let restart = Downloads(directory: root)
  try await restart.open()
  #expect(await restart.areas.isEmpty)
  #expect(await restart.jobs.isEmpty)
  #expect(await restart.personal.notes == personal.notes)
}

@Test func packImpact() {
  var chart = Snapshot()
  chart.area = box
  let id = UUID()
  let area = SavedArea(id: id, name: "Bay", chart: chart)
  let path = [Point(9.01, 40.05), Point(9.19, 40.05)]
  var local = Personal()
  local.plans = [Voyage(name: "Return", outbound: path, home: path.reversed())]
  local.waypoints = [Feature(id: "a", kind: "pier", paths: [[path[1]]])]
  let impact = Impact(areas: [area], personal: local, proposal: box.cells[0], replacing: id)
  #expect(impact.stretches.map(\.state) == [.proposed, .uncovered, .uncovered, .proposed])
  #expect(impact.lines.contains { $0.contains("Return") })
  #expect(impact.lines.contains { $0.contains("pier") && $0.contains("Uncovered") })
}

@Test func packRetainedInformation() throws {
  let old = Supplement(
    subject: "Wind", bounds: box, downloaded: now, valid: DateInterval(start: now, duration: 3600))
  let failure = Supplement(
    subject: "Wind", bounds: box, downloaded: now.addingTimeInterval(60), failure: .offline)
  let preserved = Supplement.resolve(previous: [old], updates: [failure], now: now)
  #expect(Supplement.resolve(previous: [], updates: preserved, now: now) == preserved)
  #expect(Supplement.resolve(previous: preserved, updates: [failure], now: now) == preserved)
}

@Test func packSerialRecheck() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trace = Trace()
  let queue = Downloads(
    directory: root, display: { cells, _, _ in try await trace.display(cells) }, original: complete)
  try await queue.open()
  try await queue.enqueue(box, window: RequestWindow(now))
  try await queue.enqueue(Bounds(Point(10, 40), Point(10.1, 40.1)), window: RequestWindow(now))
  try await queue.wait()
  #expect(await trace.starts == [9, 10])
  #expect(await trace.peak == 1)
  let saved = try #require(await queue.areas.first)
  let low = Downloads(directory: root, available: { 0 }, display: complete, original: complete)
  try await low.open()
  let id = try await low.enqueue(box, window: RequestWindow(now), replacing: saved.id)
  try await low.wait()
  #expect(await low.jobs.first?.state == .failed)
  #expect(await low.jobs.first?.message.contains("space") == true)
  try await low.discard(id)
  #expect(await low.areas.first?.chart == saved.chart)
}

@Test func packUrgentIsIndependent() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(
    directory: root, now: { now }, display: { _, _, _ in throw CoastError.offline },
    original: complete)
  try await queue.open()
  var warning = Supplement(
    subject: "Closure", bounds: box, downloaded: now, valid: DateInterval(start: now, duration: 60))
  warning.urgent = "Channel closed"
  let id = try await queue.enqueue(box, window: RequestWindow(now), layers: [warning])
  try await queue.wait()
  try await queue.discard(id)
  #expect(await queue.restrictions() == ["Channel closed"])
  let restart = Downloads(directory: root, now: { now.addingTimeInterval(61) })
  try await restart.open()
  #expect(await restart.restrictions().isEmpty)
}

@Test func packBoundedExtraction() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(
    directory: root, available: { Int.max },
    display: { cells, _, _ in
      #expect(cells.count <= 128)
      return Layer(revision: "one", features: [], covered: cells)
    },
    original: { cells, _, _ in
      #expect(cells.count <= 128)
      return Layer(revision: "two", features: [], covered: cells)
    })
  try await queue.open()
  try await queue.enqueue(Bounds(Point(9, 40), Point(10.5, 41)), window: RequestWindow(now))
  try await queue.wait()
  let saved = try #require(await queue.areas.first)
  #expect(saved.chart.holes.isEmpty && saved.chart.features.isEmpty)
}

@Test func packLateCancellation() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trace = Trace(held: true)
  let queue = Downloads(
    directory: root,
    display: { cells, _, _ in
      _ = try? await trace.display(cells)
      return Layer(revision: "late", features: [], covered: cells)
    }, original: complete)
  try await queue.open()
  let id = try await queue.enqueue(box, window: RequestWindow(now))
  while await trace.starts.isEmpty { await Task.yield() }
  try await queue.discard(id)
  try await queue.wait()
  #expect(await queue.areas.isEmpty)
  #expect(await queue.jobs.isEmpty)
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path)
      .isEmpty)
}

@Test func packPartialChoiceTampering() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let first = Downloads(directory: root, display: complete, original: complete)
  try await first.open()
  try await first.enqueue(box, window: RequestWindow(now))
  try await first.wait()
  let saved = try #require(await first.areas.first)
  let queue = Downloads(directory: root, display: partial, original: complete)
  try await queue.open()
  let id = try await queue.enqueue(box, window: RequestWindow(now), replacing: saved.id)
  try await queue.wait()
  try Data([1]).write(to: root.appendingPathComponent("staging/\(id.uuidString)/candidate"))
  await #expect(throws: CoastError.invalid) { try await queue.saveSeparately(id) }
  #expect(await queue.areas.first?.chart == saved.chart)
  try await queue.resume(id)
  try await queue.wait()
  #expect(await queue.jobs.first?.state == .partial)
  try await queue.discard(id)
  #expect(await queue.areas.count == 1)
}

@Test func packStageReview() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(
    directory: root, display: { _, _, _ in throw PieceError.restart }, original: complete)
  try await queue.open()
  let id = try await queue.enqueue(box, window: RequestWindow(now))
  try await queue.wait()
  await #expect(throws: CoastError.invalid) { try await queue.resume(id) }
  #expect(await queue.jobs.first?.state == .restart)
  try await queue.restart(id)
  try await queue.wait()
  #expect(await queue.jobs.first?.id != id)
}

@Test func packResumeKeepsIntervalAndLatestView() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let initial = Downloads(directory: root, now: { now }, display: complete, original: complete)
  try await initial.open()
  try await initial.enqueue(box, window: RequestWindow(now))
  try await initial.wait()
  let old = try #require(await initial.areas.first)
  let interrupted = Downloads(
    directory: root, now: { now }, display: { _, _, _ in throw CoastError.offline },
    original: complete)
  try await interrupted.open()
  var request = RequestWindow(now)
  request.end = now.addingTimeInterval(7200)
  let id = try await interrupted.enqueue(box, window: request, replacing: old.id)
  try await interrupted.wait()
  let trace = Trace()
  let queue = Downloads(
    directory: root, now: { now.addingTimeInterval(86400) },
    display: { cells, _, start in
      #expect(start == now)
      return try await trace.display(cells)
    }, original: complete)
  try await queue.open()
  #expect(await trace.starts.isEmpty)
  try await queue.resume(id)
  var view = Snapshot()
  view.center = Point(9.05, 40.05)
  view.span = 0.06
  view.selectedID = "m"
  try await queue.saveView(view)
  try await queue.wait()
  let chart = await queue.chart(try await queue.view())
  #expect(chart.request?.start == now)
  #expect(chart.request?.end == request.end)
  #expect(chart.selected?.name == "Μώλος")
  #expect(chart.span == view.span && chart.center == view.center)
  #expect(await queue.areas.first?.hasRecovery == true)
}

@Test func packOptionalAfterReplacement() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(directory: root, now: { now }, display: complete, original: complete)
  try await queue.open()
  var wind = Supplement(
    subject: "Wind", bounds: box, downloaded: now, valid: DateInterval(start: now, duration: 10800))
  wind.issue = nil
  wind.gaps = [box.cells[1]]
  wind.missingFields = ["Gust"]
  wind.missingHours = [DateInterval(start: now.addingTimeInterval(3600), duration: 3600)]
  wind.bytesPerHour = 1000
  wind.requestsPerHour = 2
  let window = RequestWindow(now)
  let cost = await queue.estimate(box, window: window, layers: [wind])
  let base = await queue.estimate(box, window: window)
  #expect(cost.high == base.high + 48000)
  #expect(cost.requests == base.requests + 96)
  try await queue.enqueue(box, window: window, layers: [wind])
  try await queue.wait()
  let saved = try #require(await queue.areas.first)
  let failure = Supplement(subject: "Wind", bounds: box, downloaded: now, failure: .offline)
  try await queue.enqueue(box, window: window, replacing: saved.id, layers: [failure])
  try await queue.wait()
  let reopened = Downloads(directory: root, now: { now })
  try await reopened.open()
  let layer = try #require(await reopened.areas.first?.chart.layers?.first)
  #expect(layer.issue == nil && layer.valid == wind.valid)
  #expect(layer.gaps == wind.gaps && layer.failure == .offline)
  #expect(layer.missingFields == ["Gust"] && layer.missing(window).count == 2)
}

@Test func thermalCheckpoint() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trace = Trace(held: true)
  let queue = Downloads(
    directory: root, display: { cells, _, _ in try await trace.display(cells) }, original: complete)
  try await queue.open()
  await queue.setPower(low: true, hot: false)
  #expect(await queue.bulkPriority == .background)
  let first = try await queue.enqueue(box, window: RequestWindow(now))
  let second = try await queue.enqueue(box, window: RequestWindow(now))
  for _ in 0..<1000 where await trace.running == 0 {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(await trace.running == 1)
  await queue.setPower(low: true, hot: true)
  await trace.release()
  let third = try await queue.enqueue(box, window: RequestWindow(now))
  try await queue.resume(second)
  try await queue.wait()
  #expect(await trace.starts == [9])
  #expect(await queue.jobs.allSatisfy { $0.state == .paused && $0.message.contains("cool") })
  await queue.setPower(low: true, hot: false)
  try await queue.wait()
  #expect(await queue.areas.isEmpty)
  try await queue.resume(first)
  try await queue.wait()
  #expect(await queue.areas.first?.chart.request?.attempt == first)
  #expect(await queue.jobs.map(\.id) == [second, third])
  #expect(await queue.jobs.allSatisfy { $0.state == .paused })
}
