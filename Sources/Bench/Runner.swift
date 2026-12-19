import Coast
import Foundation

struct Denied: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    fatalError("Offline process attempted transport")
  }
}

actor Audit: RangeTransport {
  // One ephemeral session for the command lifetime avoids a Linux libcurl teardown race.
  private static let http = HTTPTransport()
  var bytes = 0, requests = 0
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    requests += 1
    do {
      let reply = try await Self.http.fetch(request)
      bytes += reply.body.count
      print(
        request.url.lastPathComponent, reply.status, reply.media, reply.contentRange,
        reply.body.count, reply.validator ?? "-")
      return reply
    } catch {
      print(
        "request failed", request.url.lastPathComponent, request.range, error.localizedDescription)
      throw error
    }
  }
  func report() {
    print("Requests", requests, "Body bytes", bytes, "Headroom", 250_000_000 - bytes)
    requests = 0
    bytes = 0
  }
}

@main struct Runner {
  static func main() async {
    let args = CommandLine.arguments
    let root = URL(fileURLWithPath: args[2])
    do {
      switch args[1] {
      case "sweep": sweep()
      case "basin": try await basin(root)
      case "busy", "sparse": try await benchmark(root, args[1] == "busy")
      case "realRead":
        let chart = await ChartEngine(directory: root, transport: Denied()).restore()
        try comparePlaceSamples(chart)
        let queue = Downloads(
          directory: root, transport: Denied(), warningsEnabled: true, tidesEnabled: true,
          seabedEnabled: true, forecastsEnabled: true, link: { .offline })
        try await queue.open()
        guard let area = await queue.areas.first, chart.selected != nil,
          try fingerprint(chart, area.forecasts) == args[3]
        else { throw CoastError.invalid }
        try VisitComparison.visit(area, cold: true)
        try await exercise(queue, cold: true)
        print(
          "Cold real read", chart.selected!.id,
          "geometry, facts, forecasts, view, selection, credits and holes match. No transport.")
      default: try await replay(root, args[1])
      }
    } catch {
      print("UNVERIFIED", error)
      exit(1)
    }
  }
  static func fingerprint(_ snapshot: Snapshot, _ forecasts: [ForecastSeries]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return digest(
      try encoder.encode(snapshot) + encoder.encode(forecasts) + Data(Overview.credit.utf8)
        + Data(contentsOf: Overview.resource))
  }
  static func benchmark(_ root: URL, _ busy: Bool) async throws {
    let audit = Audit()
    let comparison = VisitComparison()
    let queue = Downloads(
      directory: root, transport: audit, warningsEnabled: true, tidesEnabled: true,
      seabedEnabled: true, forecastsEnabled: true,
      original: { cells, transport, _ in
        try await comparison.extract(cells, transport)
      })
    try await queue.open()
    var s = Snapshot()
    let p = busy ? Point(8.95, 44.3) : Point(22, 32.85)
    let dy = 1.0 / 3
    let dx = dy / cos(p.lat * .pi / 180)
    s.first = Point(p.lon - dx, p.lat - dy)
    s.second = Point(p.lon + dx, p.lat + dy)
    let cells = s.selection!.cells
    let start = Date()
    print(
      start, "LIVE requested", s.selection!, "public", cells.first!, cells.last!, "blocks",
      cells.count)
    print("Installed overview + seed bytes", try Data(contentsOf: Overview.resource).count)
    do {
      let estimate = await queue.estimate(s.selection!, window: RequestWindow(start))
      print("Preview", estimate)
      let quote = await queue.forecastQuote(s.selection!, window: RequestWindow(start))
      print("Forecast weight", quote.weight, "remaining", quote.remaining)
      for batch in MeteoBatch.plan(s.selection!, window: RequestWindow(start), now: start) {
        print(
          "Public batch", batch.product, batch.cells.count, batch.cells.first!, batch.cells.last!,
          batch.start, batch.end, batch.weight)
      }
      try await queue.enqueue(s.selection!, window: RequestWindow(start))
      try await queue.wait()
      guard let saved = await queue.areas.first else {
        for job in await queue.jobs { print(job.state, job.message, job.stats) }
        throw CoastError.invalid
      }
      await reportLayers(queue, saved)
      var result = saved.chart
      print("Extract seconds", Date().timeIntervalSince(start), "revisions", result.revisions)
      print(
        "Covered", cells.count - result.holes.count, "holes", result.holes, "gaps", result.messages)
      print("Features", Dictionary(grouping: result.features, by: { $0.kind }).mapValues(\.count))
      try await comparison.verify(result)
      try comparePierSamples(result, busy: busy)
      try comparePlaceSamples(result)
      let piers = result.features.filter { $0.kind == "pier" && s.selection!.contains($0.position) }
      let seams = result.features.filter { item in
        guard let a = item.paths.first?.first else { return false }
        return item.paths.joined().contains {
          floor($0.lon * 10) != floor(a.lon * 10) || floor($0.lat * 10) != floor(a.lat * 10)
        }
      }
      for item in [
        piers.max(by: { $0.paths[0].count < $1.paths[0].count }),
        seams.first(where: { $0.kind == "pier" }), seams.first(where: { $0.kind == "coastline" }),
      ].compactMap({ $0 }) {
        print("Public sample", item.id, item.kind, item.paths.map(\.count), item.position)
      }
      guard let mark = piers.first ?? result.features.first(where: { $0.kind == "coastline" }),
        !busy || !piers.isEmpty, result.features.contains(where: { $0.kind == "coastline" })
      else { throw CoastError.unsupported }
      result.center = mark.position
      result.selectedID = mark.id
      result.span = 0.015
      try await queue.saveView(result)
      await audit.report()
      let update = Date()
      print(
        "Replacement preview", await queue.estimate(s.selection!, window: RequestWindow(update)))
      try await queue.enqueue(s.selection!, window: RequestWindow(update), replacing: saved.id)
      try await queue.wait()
      guard let latest = await queue.areas.first, latest.hasRecovery else {
        for job in await queue.jobs { print(job.state, job.message, job.stats) }
        throw CoastError.invalid
      }
      print(
        "Replacement seconds", Date().timeIntervalSince(update), "recovery", latest.recoveryBytes,
        "gaps", latest.chart.holes.count)
      try await comparison.verify(latest.chart)
      try VisitComparison.visit(latest, cold: false)
      await reportLayers(queue, latest)
      try await exercise(queue, cold: false)
      result = latest.chart
      result.center = mark.position
      result.selectedID = mark.id
      result.span = 0.015
      let check = await ChartEngine(directory: root, transport: Denied()).restore()
      guard check == result else { throw CoastError.invalid }
      print("Verified local read", check.selectedID ?? "missing")
      print("Fingerprint", try fingerprint(result, latest.forecasts))
    } catch {
      await audit.report()
      throw error
    }
    await audit.report()
  }

  static func replay(_ root: URL, _ mode: String) async throws {
    let engine = ChartEngine(directory: root, transport: Denied())
    var expected = Snapshot()
    expected.center = Point(8.93, 44.34)
    expected.span = 0.01
    expected.area = Bounds(Point(8.9, 44.3), Point(9.2, 44.4))
    expected.holes = [expected.area!.cells[2]]
    expected.features = [
      Feature(
        id: "a", kind: "pier", name: "Μώλος", paths: [[expected.center, Point(9.04, 44.35)]]),
      Feature(
        id: "b", kind: "light", paths: [[Point(9.01, 44.31)]], tags: ["seamark:light:colour": "red"]
      ),
    ]
    expected.revisions = ["display-test", "original-test"]
    expected.messages = ["Incomplete", "Local shelter unknown"]
    expected.selectedID = "a"
    expected.downloaded = Date(timeIntervalSince1970: 123456)
    let store = LocalStore(directory: root)
    if mode == "write" { return try store.writeLegacy(expected) }
    let queue = Downloads(
      directory: root, transport: Denied(),
      display: { cells, _, _ in
        if mode == "stage" { exit(73) }
        throw CoastError.offline
      })
    try await queue.open()
    let all = await queue.areas
    guard let area = all.first else { throw CoastError.invalid }
    var newer = expected
    newer.holes = []
    newer.downloaded = Date(timeIntervalSince1970: 223456)
    newer.features.append(
      Feature(id: "c", kind: "pier", name: "New", paths: [[Point(9.15, 44.33)]]))
    let route = [expected.center, Point(9.18, 44.34)]
    let personal = await queue.personal
    if !["read", "missing", "stage"].contains(mode) {
      guard personal.plans.first?.outbound == route,
        personal.waypoints.first == expected.features.first,
        personal.recordings.values.first == route, personal.incidents.count == 1,
        personal.notes.count == 1
      else { throw CoastError.invalid }
    }
    switch mode {
    case "stage":
      var local = Personal()
      local.plans = [Voyage(name: "Out", outbound: route, home: route.reversed())]
      local.waypoints = [expected.features[0]]
      local.recordings[UUID()] = route
      local.incidents[UUID()] = Data([1])
      local.notes[UUID()] = "Keep"
      try await queue.savePersonal(local)
      try await queue.enqueue(expected.area!, window: RequestWindow(Date()), replacing: area.id)
      try await queue.wait()
      throw CoastError.invalid
    case "paused", "outage":
      guard let job = await queue.jobs.first, job.state == .paused else { throw CoastError.invalid }
      if mode == "outage" {
        try await queue.resume(job.id)
        try await queue.saveView(expected)
        try await queue.wait()
        guard await queue.jobs.first?.state == .failed else { throw CoastError.invalid }
        try await queue.discard(job.id)
      }
      let chart = await queue.chart(try await queue.view())
      guard chart.selected?.name == "Μώλος", chart.downloaded == expected.downloaded,
        chart.lookup("μωλ").count == 1, chart.center == expected.center
      else { throw CoastError.invalid }
      print(mode, "Saved", chart.downloaded!.chartTime, "same highlighted Μώλος, one gap")
    case "blocked", "commit":
      do {
        try store.promote(newer, id: area.id, name: area.name, pinned: false)
        if mode == "commit" { exit(74) }
        throw CoastError.invalid
      } catch CoastError.storage where mode == "blocked" {}
    case "committed":
      guard area.chart == newer, area.hasRecovery, area.lookup("new").count == 1 else {
        throw CoastError.invalid
      }
    case "recovered":
      guard area.chart.features == expected.features, area.chart.holes == expected.holes,
        area.chart.downloaded == expected.downloaded, area.chart.messages[0].hasPrefix("Recovered")
      else { throw CoastError.invalid }
    case "overlap":
      newer.area = Bounds(Point(9.05, 44.3), Point(9.20, 44.4))
      newer.features.removeFirst(2)
      newer.selectedID = nil
      try store.promote(newer, id: UUID(), name: "East", pinned: false)
      let saved = try store.library(now: Date(), permitted: true)
      guard
        coverage(path: route, areas: saved, proposal: nil, replacing: nil).allSatisfy({
          $0.state == .saved
        }),
        area.chart.holes.count == 1
      else { throw CoastError.invalid }
    case "cleanupBlocked", "cleanup":
      guard all.count == 2 else { throw CoastError.invalid }
      do {
        try await queue.remove(area.id)
        guard mode == "cleanup" else { throw CoastError.invalid }
      } catch CoastError.storage where mode == "cleanupBlocked" {}
    case "survivor":
      guard all.count == 1, area.name == "East", area.lookup("new").count == 1 else {
        throw CoastError.invalid
      }
    default:
      let chart = await engine.restore()
      guard !Overview.features.isEmpty, chart.area == expected.area, chart.span == expected.span,
        chart.center == expected.center, chart.features.last == expected.features.last,
        chart.messages.contains("Local shelter unknown")
      else { throw CoastError.invalid }
      if mode == "read" {
        guard chart == expected, chart.selected?.name == "Μώλος" else { throw CoastError.invalid }
      } else {
        guard chart.selectedID == "a", chart.matches(expected.center, tolerance: 0.001).isEmpty,
          mode != "missing" || chart.holes.count == 2
        else { throw CoastError.invalid }
      }
      print(
        "Fixture", mode, "selected", chart.selected?.name ?? "cleared", "holes", chart.holes.count,
        "neighbor", chart.features.last!.tags, "network requests 0")
    }
    print("Replay", mode, "verified offline")
  }
}
