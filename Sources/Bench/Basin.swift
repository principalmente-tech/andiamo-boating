import Coast
import Foundation

// Fixed public sea segments independent of the overview and the two profile areas.
private struct Cut {
  let label: String
  let bounds: Bounds
  let start, stop, outside: Point

  static let samples = [
    Cut(
      label: "Gibraltar", bounds: Bounds(Point(-5.61, 35.84), Point(-5.27, 36.16)),
      start: Point(-5.41, 36.01), stop: Point(-5.53, 35.99), outside: Point(-5.68, 35.99)),
    Cut(
      label: "Malta", bounds: Bounds(Point(14.39, 35.82), Point(14.68, 35.99)),
      start: Point(14.57, 35.94), stop: Point(14.61, 35.87), outside: Point(14.73, 35.86)),
    Cut(
      label: "Kos to Bodrum", bounds: Bounds(Point(27.23, 36.84), Point(27.52, 37.06)),
      start: Point(27.30, 36.92), stop: Point(27.34, 36.98), outside: Point(27.61, 36.97)),
    Cut(
      label: "Dardanelles", bounds: Bounds(Point(26.02, 39.91), Point(26.27, 40.1)),
      start: Point(26.09, 39.98), stop: Point(26.17, 40.015), outside: Point(26.33, 40.1)),
    Cut(
      label: "Port Said", bounds: Bounds(Point(32.16, 31.18), Point(32.46, 31.43)),
      start: Point(32.29, 31.39), stop: Point(32.32, 31.33), outside: Point(32.32, 31.13)),
  ]
}

// Reuse only identical validator-pinned reads within this one public sweep.
// Re-read archive heads. Never carry bytes into the cold profile benchmarks.
private actor SweepReader: RangeTransport {
  struct Key: Hashable {
    let url: URL
    let range, validator: String
  }
  let audit = Audit()
  private var records = [Key: RangeReply]()
  private var bytes = 0
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    guard let tag = request.validator else { return try await audit.fetch(request) }
    let key = Key(url: request.url, range: request.range, validator: tag)
    if let saved = records[key] { return saved }
    let reply = try await audit.fetch(request)
    if reply.status == 206, reply.validator == tag, bytes + reply.body.count <= 64 << 20 {
      records[key] = reply
      bytes += reply.body.count
    }
    return reply
  }
}

extension Runner {
  static func sweep() {
    let interval = DateInterval(start: Date(), duration: 0)
    let rim = Bounds(Point(-7.1, 28.9), Point(37.1, 47.1))
    for cell in rim.cells {
      var view = Snapshot()
      view.first = Point(cell.west, cell.south)
      view.second = Point(cell.east, cell.north)
      guard view.canDownload,
        [Meaning.display, .original].allSatisfy({ meaning in
          Source.registry.contains {
            $0.eligible(
              cell, meaning: meaning, interval: interval,
              maximumStep: meaning == .display ? 2.2 : 0)
          }
        })
      else { continue }
      print(Int((cell.west * 10).rounded()), Int((cell.south * 10).rounded()))
    }
  }

  static func basin(_ root: URL) async throws {
    let reader = SweepReader()
    var failed = false
    let consent = Int(ProcessInfo.processInfo.environment["BASIN_MAX_BYTES"] ?? "") ?? 0
    for cut in Cut.samples {
      print(Date(), "LIVE base sample", cut.label, cut.bounds)
      do {
        let queue = Downloads(directory: root.appendingPathComponent(cut.label), transport: reader)
        try await queue.open()
        try await queue.enqueue(cut.bounds, window: RequestWindow(Date()))
        try await queue.wait()
        var approved = 0
        while let job = await queue.jobs.first, job.state == .approval {
          print("Estimate exceeded", job.limit, "revised", job.revised)
          guard job.revised > approved, job.revised <= consent else { throw CoastError.invalid }
          approved = job.revised
          try await queue.resume(job.id, approve: true)
          try await queue.wait()
        }
        try await verify(cut, queue)
      } catch {
        failed = true
        print("UNVERIFIED", cut.label, error)
      }
      await reader.audit.report()
    }
    if failed { throw CoastError.unsupported }
  }

  private static func verify(_ cut: Cut, _ queue: Downloads) async throws {
    let maps = await queue.areas
    guard let saved = maps.first, saved.chart.area == cut.bounds else {
      for job in await queue.jobs { print(job.state, job.message) }
      throw CoastError.invalid
    }
    var chart = saved.chart
    print("Returned", cut.bounds, chart.revisions, "missing", chart.holes, chart.messages)
    let originals = chart.features.filter { $0.id.hasPrefix("osm/") }
    print(
      "Originals", originals.count, "places", originals.filter { !$0.stopRoles.isEmpty }.count,
      "credit", Overview.credit)
    guard chart.holes.isEmpty,
      originals.contains(where: { $0.kind == "coastline" && $0.paths.contains { $0.count > 1 } }),
      chart.features.contains(where: { $0.kind == "water" && $0.id.hasPrefix("pm/") })
    else { throw CoastError.unsupported }
    chart.span = 0.002
    chart.center = cut.stop
    guard chart.detailLabel(width: 390) == "Overzoom" else { throw CoastError.invalid }
    chart.center = cut.outside
    let onward = try LegCheck(path: [cut.stop, cut.outside], areas: maps, notices: [], now: Date())
    guard chart.detailLabel(width: 390) == "Missing detail",
      onward.issues.contains(where: { $0.kind == .gap && $0.lower > 0 })
    else { throw CoastError.invalid }
    var book = await queue.personal
    try book.start(cut.label, points: [cut.start, cut.stop])
    try await queue.savePersonal(book)
    let review = try PassageResult(book, areas: maps, board: await queue.warnings())
    print("Review", review.active.issues.map(\.reason), "onward", onward.issues.map(\.reason))
    let accepted = try await queue.approvePassage(review)
    guard accepted.current?.outbound == [cut.start, cut.stop] else { throw CoastError.invalid }
    if cut.label == "Kos to Bodrum" {
      let timing = TripTiming(
        homeZone: "Europe/Athens", departure: Date(), knots: 9, stay: 3600,
        stopZone: "Europe/Istanbul", origin: cut.start, stop: cut.stop)
      let schedule = Schedule(out: review.active.path, home: [], timing: timing)
      let visit = timing.label(schedule.arrival, atStop: true)
      guard visit.contains("Europe/Istanbul") else { throw CoastError.invalid }
      print("Explicit port clocks", timing.summary, visit)
    }
    print("Reviewed public base segment", cut.label, "overzoom and outside gap verified")
  }
}
