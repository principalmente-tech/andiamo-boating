import Foundation
import Testing

@testable import Coast

@Test func surveyEvidence() throws {
  let rimini = Bounds(Point(12.56, 44.07), Point(12.59, 44.10))
  let contours = try SurveyCatalog.read([rimini])
  #expect(contours.count > 100)
  #expect(
    contours.allSatisfy {
      $0.chartFacts.joined().contains("m below MSL") && $0.kind == "depth_contour"
    })
  let muro = Bounds(Point(3.1, 39.8), Point(3.2, 39.9))
  let points = try SurveyCatalog.read([muro])
  #expect(points.count > 100)
  #expect(
    points.allSatisfy {
      $0.chartFacts.joined().contains("m below survey geoid") && $0.positions.count == 1
    })
  #expect(try SurveyCatalog.read([Bounds(Point(6, 43), Point(6.1, 43.1))]).isEmpty)
}

actor CoastalTraffic: RangeTransport {
  static let transport = HTTPTransport()
  var bytes = 0
  var requests = 0
  func fetch(_ query: RangeQuery) async throws -> RangeReply {
    guard query.url.query == nil, query.limit <= 16 << 20, query.range.hasPrefix("bytes="),
      ["download.openplanetdata.com", "build.protomaps.com"].contains(query.url.host),
      query.url.lastPathComponent == "planet-latest.osm.parquet"
        || query.url.pathExtension == "pmtiles",
      requests < 100, bytes + query.limit <= 300 << 20
    else { throw CoastError.invalid }
    requests += 1
    bytes += query.limit
    return try await Self.transport.fetch(query)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_LEG"] == "1"))
func liveLegEvidence() async throws {
  for (label, box, id, count, first, last, sample) in [
    (
      "Rimini", Bounds(Point(12.5, 44), Point(12.6, 44.1)), "osm/way/857881338", 139,
      Point(12.5639753, 44.076954), Point(12.5037933, 44.1157894), "survey/rimini/3"
    ),
    (
      "Muro", Bounds(Point(3.1, 39.8), Point(3.2, 39.9)), "osm/way/75487308", 10,
      Point(3.1169677, 39.8150866), Point(3.1195125, 39.8291571), "survey/muro/246"
    ),
  ] {
    var request = Snapshot()
    request.first = Point(box.east, box.north)
    request.second = Point(box.west, box.south)
    let traffic = CoastalTraffic()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let downloaded = try await ChartEngine(directory: dir, transport: traffic).download(request)
    print(
      Date(), label, Overview.credit, downloaded.revisions, await traffic.bytes, "bytes",
      await traffic.requests, "bounded ranges", downloaded.holes.count, "gaps", downloaded.messages)
    let key = UUID()
    try LocalStore(directory: dir).promote(downloaded, id: key, name: label, pinned: false)
    let areas = try LocalStore(directory: dir).library(now: Date(), permitted: true)
    let reopened = try #require(areas.first?.chart)
    #expect(reopened.holes.isEmpty)
    let evidence = ChartEvidence(areas: areas, now: Date())
    let coast = try #require(evidence.patches.first?.features.first { $0.id == id })
    #expect(coast.kind == "coastline" && coast.solid)
    // Independent PyArrow v1 row groups 5806 and 5931, including an
    // endpoint beyond the requested rectangle.
    #expect(
      coast.paths.first?.count == count && coast.position == first && coast.paths.last?.last == last
    )
    let value = try #require(reopened.features.first { $0.id == sample })
    let expected = label == "Muro" ? "Depth · 0.05 m below survey geoid" : "Depth · 8.0 m below MSL"
    #expect(value.chartFacts.contains(expected))
    #expect(reopened.matches(value.position, tolerance: 1e-9).contains(value))
    #expect(reopened.matches(coast.position, tolerance: 1e-9).contains(coast))
    let rejected = Dictionary(
      grouping: reopened.features.compactMap(\.clearanceRejection), by: \.rawValue)
    let supported = evidence.patches.flatMap(\.features).compactMap(\.clearance)
    #expect(supported.isEmpty)
    #expect(value.clearanceRejection == (label == "Muro" ? .isolatedSounding : .contour))
    print(label, "reopened", reopened.features.count, "features", expected, "CC BY 4.0")
    print(label, "clearance records", supported.count, "excluded", rejected.mapValues(\.count))
  }
}
