import Coast
import Foundation
import Testing

private struct Denied: RangeTransport {
  func fetch(_ query: RangeQuery) async throws -> RangeReply {
    Issue.record("Unexpected chart transport")
    throw CoastError.offline
  }
}

private func storage(_ root: URL) -> Int {
  guard
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
  else { return 0 }
  var total = 0
  for case let url as URL in files {
    total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
  }
  return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_TIDES"] == "1"))
func liveTides() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appendingPathComponent("tides")
  let store = LocalStore(directory: root)
  let start = Date()
  let busy = UUID()
  let sparse = UUID()
  let repeatBusy = UUID()
  // Pre-existing area footprints isolate tide traffic and incremental storage.
  for (id, p, label) in [
    (busy, Point(8.95, 44.3), "busy"), (sparse, Point(22, 32.85), "sparse"),
    (repeatBusy, Point(8.95, 44.3), "reuse"),
  ] {
    let dy = 1.0 / 3
    let dx = dy / cos(p.lat * .pi / 180)
    var chart = Snapshot()
    chart.area = Bounds(Point(p.lon - dx, p.lat - dy), Point(p.lon + dx, p.lat + dy))
    chart.downloaded = start
    chart.request = RequestWindow(start)
    chart.revisions = ["benchmark", "footprint"]
    try store.promote(chart, id: id, name: label, pinned: false)
  }
  print("LIVE", start, Ticon.revision, "Tide sheet and Saved areas", Ticon.credit)
  let writer = Downloads(directory: root, transport: Denied(), tidesEnabled: true)
  try await writer.open()
  for (id, label) in [(busy, "busy"), (sparse, "sparse"), (repeatBusy, "reuse")] {
    let before = Date()
    let estimate = await writer.tideEstimate()
    try await writer.enqueueTides(id)
    var peak = 0
    while await writer.jobs.contains(where: { $0.state == .running || $0.state == .queued }) {
      peak = max(peak, storage(folder))
      try await Task.sleep(for: .milliseconds(5))
    }
    try await writer.wait()
    if let failure = await writer.jobs.first {
      print(
        "FAILED", label, failure.state, failure.message, failure.stats.bytes, failure.stats.requests
      )
      throw CoastError.offline
    }
    let record = try #require(await writer.tides()[id])
    #expect(record.requests == (id == busy ? 1 : 0))
    #expect(record.bytes == (id == busy ? Ticon.bytes : 0))
    #expect(record.retrieved != nil)
    #expect(record.stations.count == (id == sparse ? 0 : 1))
    let disk = storage(folder)
    print(
      label, id == busy ? "206 application/zip public TICON_3.zip" : "local reuse", record.message,
      "requests", record.requests, "bytes", record.bytes, "seconds",
      Date().timeIntervalSince(before),
      "disk", disk, "sampled peak", max(peak, disk), "estimated peak", estimate.peak)
    #if os(Linux)
      let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
      print(
        label, status.split(separator: "\n").first { $0.hasPrefix("VmHWM:") } ?? "RSS unavailable")
    #endif
  }
  let reader = Downloads(
    directory: root, transport: Denied(), tidesEnabled: true,
    tideFetch: {
      Issue.record("Unexpected tide retrieval")
      throw CoastError.offline
    }, link: { .offline })
  try await reader.open()
  let stations = await reader.tides()
  let options = TideOptions(
    point: Point(8.925, 44.41),
    sources: await reader.areas.map { ($0, stations[$0.id]?.stations ?? []) })
  let match = try #require(options.local.first)
  let day = TideDay(station: match.station, date: start)
  let level = try #require(day.height)
  #expect(day.next.count == 2)
  print(
    "OFFLINE", match.station.id, day.clock.label(start), TideDay.reading(level), TideDay.reference,
    "turns", day.turns.count)
}

// Two real series with synthetic clear water to exercise both arms of the
// station chooser. This geometry is not evidence of connectivity in the bay.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["TIDE_REPLAY"] != nil))
func tideReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["TIDE_REPLAY"]))
  let id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000004"))
  let date = Date(timeIntervalSince1970: 1_801_349_100)
  let point = Point(-5.4155, 36.147)
  if env["REPLAY_MODE"] == "write" {
    var chart = Snapshot()
    chart.area = Bounds(Point(-5.44, 36.11), Point(-5.4, 36.18))
    chart.features = [
      Feature(
        id: "exercise", kind: "water",
        paths: [
          [
            Point(-5.45, 36.10), Point(-5.39, 36.10), Point(-5.39, 36.19),
            Point(-5.45, 36.19), Point(-5.45, 36.10),
          ]
        ])
    ]
    chart.request = RequestWindow(date)
    chart.downloaded = date
    chart.revisions = ["training", "water"]
    try LocalStore(directory: root).promote(chart, id: id, name: "Exercise", pinned: false)
    let path = try #require(env["TIDE_ARCHIVE"])
    let writer = Downloads(
      directory: root, transport: Denied(), now: { date }, tidesEnabled: true,
      tideFetch: { try Data(contentsOf: URL(fileURLWithPath: path)) })
    try await writer.open()
    try await writer.enqueueTides(id)
    try await writer.wait()
    #expect(await writer.jobs.isEmpty)
    return
  }
  #expect(env["TIDE_ARCHIVE"] == nil)
  let reader = Downloads(
    directory: root, transport: Denied(), now: { date }, tidesEnabled: true,
    tideFetch: {
      Issue.record("Unexpected archive request")
      throw CoastError.offline
    }, link: { .offline })
  try await reader.open()
  let area = try #require(await reader.areas.first)
  let stations = try #require(await reader.tides()[id]?.stations)
  let panel = TidePanel(point: point, original: .inspection, now: date + 4 * 86400) { _ in }
  panel.reload([(area, stations)])
  try await waitForReading(panel)
  let matches = try #require(panel.options?.local)
  try #require(matches.count == 2)
  #expect(matches.filter(\.outside).count == 1)
  let window = try #require(area.chart.request)
  panel.select(window.start)
  try await waitForReading(panel)
  let evening = try #require(panel.reading)
  #expect(evening.day.end == date + 900)
  panel.choose(matches[1])
  try await waitForReading(panel)
  #expect(panel.reading?.date == window.start)
  #expect(panel.reading?.station != evening.station)
  panel.select(evening.day.end)
  try await waitForReading(panel)
  #expect(panel.reading?.day.start == evening.day.end)
  panel.select(window.end + 86400)
  try await waitForReading(panel)
  #expect(panel.reading?.height != nil)
  #expect(panel.reading?.station == matches[1].station)
  print("Offline tide replay · two stations, midnight, beyond saved window · network requests 0")
}

@MainActor private func waitForReading(_ panel: TidePanel) async throws {
  for _ in 0..<500 where panel.reading == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(panel.reading != nil)
}
