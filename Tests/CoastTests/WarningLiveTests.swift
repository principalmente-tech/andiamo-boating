import Foundation
import Testing

@testable import Coast

private actor LiveTrace {
  var urls = [URL]()
  var maps = 0
  func extract(_ cells: [Bounds], _ transport: any RangeTransport, _ time: Date) async throws
    -> Layer
  {
    maps += 1
    return Layer(revision: "fixture", features: [], covered: cells)
  }
  func fetch(_ url: URL, _ limit: Int, _ mobile: Bool) async throws -> WarningPacket {
    urls.append(url)
    let packet = try await warningGET(url, limit, mobile)
    print(
      "\(url.host ?? "-") \(packet.status) \(packet.media) \(packet.data.count) bytes",
      "ETag", packet.etag != nil, "Last-Modified", packet.modified != nil, "no-store",
      packet.noStore,
      "conditional", RequestPolicy.validator != nil || RequestPolicy.modified != nil)
    return packet
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_WARNINGS"] == "1"))
func liveWarningFeeds() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let trace = LiveTrace()
  let queue = Downloads(
    directory: dir, warningsEnabled: true, display: trace.extract, original: trace.extract)
  await queue.useWarningTransport(trace.fetch)
  try await queue.open()
  let bounds = Bounds(Point(4.6, 43), Point(6, 43.4))
  print("Public samples \(Date().ISO8601Format()) · \(bounds) · local map fixture")
  try await queue.enqueue(bounds, window: RequestWindow(Date()))
  try await queue.wait()
  let id = try #require(await queue.areas.first?.id)
  var previousCount = 0
  for phase in ["Download", "Refresh"] {
    if phase == "Refresh" {
      try await queue.refreshWarnings(id)
      try await queue.wait()
    }
    let board = await queue.warnings()
    let report = board.summary([id])
    #expect(report.checks.count == 2)
    for check in report.checks {
      print(
        "\(phase) \(check.family) · \(check.status) · issued \(check.issued?.chartTime ?? "unknown") · through \(check.until?.chartTime ?? "unknown")"
      )
      #expect(check.successful != nil && check.gap == .incomplete)
      if !report.ordered.contains(where: { $0.family == check.family }) {
        print("No applicable sample for \(check.family) · inspector unverified")
      }
    }
    for item in report.ordered {
      print(
        "\(item.series) \(item.kind) \(item.shapes.count) shapes · \(item.start.chartTime) to \(item.end?.chartTime ?? "unknown") · \(item.credit)"
      )
    }
    let requests = await trace.urls
    print("Cumulative free requests \(requests.count) · map fixture calls \(await trace.maps)")
    #expect((3...4).contains(requests.count - previousCount))
    previousCount = requests.count
    #expect(
      requests.allSatisfy { $0.query == nil || $0.query == "nameOfSeries=AVURNAV%20TOULON&lang=en" }
    )
    #expect(await trace.maps == 2)
    var view = Snapshot()
    view.center = Point(5.9034567, 43.1045678)
    _ = await queue.chart(view)
    for n in report.ordered { _ = board.notice(n.id) }
    #expect(await trace.urls == requests)
  }
  let retained = await queue.warnings().summary([id])
  let cold = Downloads(directory: dir, warningsEnabled: true, link: { .offline })
  try await cold.open()
  let restored = await cold.warnings().summary([id])
  #expect(restored.ordered == retained.ordered)
  #expect(restored.checks.map(\.successful) == retained.checks.map(\.successful))
  let outside = Bounds(Point(12.01, 42), Point(12.10, 43))
  #expect(WarningBudget(outside).requests == 0)
  try await queue.enqueue(outside, window: RequestWindow(Date()))
  try await queue.wait()
  let edge = try #require(await queue.areas.first(where: { $0.id != id }))
  let gaps = await queue.warnings().summary([edge.id]).checks
  #expect(gaps.count == 2 && gaps.allSatisfy { $0.gap == .unsupported })
  #expect(await trace.urls.count == previousCount)
  print("East of 12°E outside supported series · zero requests")
}
