import Foundation
import Testing

@testable import Coast

private let bay = Bounds(west: 14.2, south: 40.7, east: 14.3, north: 40.8)

private func raster(_ level: Float = -150) throws -> WarningPacket {
  // Fixed TIFF directory and GeoKeys from WCS 2.0.1, synthetic constant tile.
  let header = try #require(
    Data(
      base64Encoded:
        "TU0AKgAAAAgAEAEAAAMAAAABAGAAAAEBAAMAAAABAGAAAAECAAMAAAABACAAAAEDAAMAAAABAAEAAAEGAAMAAAABAAEAAAEVAAMAAAABAAEAAAEaAAUAAAABAAAA0AEbAAUAAAABAAAA2AEoAAMAAAABAAEAAAFCAAMAAAABAGAAAAFDAAMAAAABAGAAAAFEAAQAAAABAAABgAFFAAQAAAABAACQAAFTAAMAAAABAAMAAIXYAAwAAAAQAAAA4IevAAMAAAAQAAABYAAAAAAAAAAAAAEAAAABAAAAAQAAAAE/UREREREREQAAAAAAAAAAAAAAAAAAAABALGZmZmZmbAAAAAAAAAAAv1EREREREREAAAAAAAAAAEBEZmZmZmZlAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/8AAAAAAAAAABAAEAAAADBAAAAAABAAIEAQAAAAEAAQgAAAAAARDm"
    ))
  var data = header
  var word = level.bitPattern.bigEndian
  for _ in 0..<9216 { withUnsafeBytes(of: &word) { data.append(contentsOf: $0) } }
  return WarningPacket(
    status: 200, media: "image/tiff", data: data, date: nil,
    disposition: "inline; filename=emodnet__mean_2022.tif")
}

@Test func checkSeabedFormat() throws {
  let good = try raster()
  let tile = try SeabedTile(bay, good)
  #expect(tile.depth(at: bay.center) == 150)
  #expect(tile.depth(at: Point(12, 40)) == nil)
  for sample: Float in [0, 100, .nan, -9999] {
    let missing = try SeabedTile(bay, raster(sample))
    #expect(missing.depth(at: bay.center) == nil)
  }
  #expect(throws: CoastError.invalid) {
    try SeabedTile(Bounds(west: 14.1, south: 40.7, east: 14.2, north: 40.8), good)
  }
  var bad = good
  bad.data = Data("<Exception/>".utf8)
  #expect(throws: CoastError.invalid) { try SeabedTile(bay, bad) }
  bad = good
  bad.data[224] = 0
  #expect(throws: CoastError.invalid) { try SeabedTile(bay, bad) }
  bad = good
  bad.data[380] = 1
  #expect(throws: CoastError.invalid) { try SeabedTile(bay, bad) }
}
private func store(_ box: Bounds, root: URL) throws -> UUID {
  let id = UUID()
  var chart = Snapshot()
  chart.area = box
  chart.revisions = ["fixture", "footprint"]
  chart.downloaded = Date()
  try LocalStore(directory: root).promote(chart, id: id, name: "Private", pinned: false)
  return id
}

@Test func checkSeabedQueue() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let source: ChartEngine.Extractor = { cells, _, _ in
    Layer(revision: "fixture", features: [], covered: cells)
  }
  let queue = Downloads(directory: root, seabedEnabled: true, display: source, original: source)
  try await queue.open()
  await queue.setGridTransport { url, limit, mobile in
    #expect(try url == SeabedTile.url(bay))
    #expect(!mobile && limit == 37248)
    return try raster()
  }
  let window = RequestWindow(Date())
  let estimate = await queue.estimate(bay, window: window)
  #expect(estimate.high == Estimate(bounds: bay, retained: 0).high + 37248)
  try await queue.enqueue(bay, window: window)
  try await queue.wait()
  let id = try #require(await queue.areas.first?.id)
  #expect(await queue.seabed()[id]?.tiles.first?.depth(at: bay.center) == 150)
  await queue.setGridTransport { _, _, _ in
    var packet = try raster()
    packet.data = Data("<XML/>".utf8)
    return packet
  }
  try await queue.enqueueSeabed(id)
  try await queue.wait()
  #expect(await queue.seabed()[id]?.tiles.first?.depth(at: bay.center) == 150)
  await queue.setGridTransport { _, _, _ in try raster(.nan) }
  try await queue.enqueueSeabed(id)
  try await queue.wait()
  let reader = Downloads(directory: root, seabedEnabled: true, link: { .offline })
  try await reader.open()
  let layer = try #require(await reader.seabed()[id])
  #expect(layer.tiles.first?.depth(at: bay.center) == 150)
  #expect(layer.retained == 1)
  try await reader.remove(id)
  #expect(await reader.seabed().isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_LEG"] == "1"))
func liveLegSeabed() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let cases: [(String, Bounds, Float)] = [
    ("Naples", bay, 172.1900),
    ("Málaga", Bounds(west: -4.5, south: 36.6, east: -4.4, north: 36.7), 75.155),
  ]
  for (name, cell, expected) in cases {
    let id = try store(cell, root: root)
    let queue = Downloads(directory: root, seabedEnabled: true)
    try await queue.open()
    await queue.setGridTransport { url, limit, mobile in
      #expect(try url == SeabedTile.url(cell))
      let packet = try await warningGET(url, limit, mobile)
      print(
        "LIVE", Date(), name, "WCS EMODnet DTM 2022", packet.status, packet.media,
        packet.data.count, "bytes", SeabedLayer.credit)
      return packet
    }
    try await queue.enqueueSeabed(id)
    try await queue.wait()
    for delay in [5, 15, 30] {
      guard let job = await queue.jobs.first, job.state == .restart,
        job.message == CoastError.offline.rawValue
      else { break }
      print("Transient WCS failure", name, "retry after", delay, "seconds")
      try await Task.sleep(for: .seconds(delay))
      try await queue.restart(job.id)
      try await queue.wait()
    }
    let offline = Downloads(directory: root, seabedEnabled: true, link: { .offline })
    try await offline.open()
    let layer = try #require(await offline.seabed()[id])
    print(name, "offline", layer.message)
    let tile = try #require(layer.tiles.first)
    // Independent big-endian unpack of the provider TIFF at row 72, column 70.
    let point = Point(cell.west + 70.5 / 960, cell.north - 72.5 / 960)
    let depth = try #require(tile.depth(at: point))
    #expect(abs(depth - expected) < 0.01)
  }
}

@Test func checkSeabedIsolation() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let id = try store(bay, root: root)
  let queue = Downloads(directory: root, seabedEnabled: true, link: { .mobile })
  try await queue.open()
  let path = [bay.center, Point(14.27, 40.73)]
  let now = Date()
  let baseline = try LegCheck(path: path, areas: await queue.areas, notices: [], now: now)
  let snapshot = await queue.chart(Snapshot())
  for level: Float in [-1, -5999, -9999] {
    await queue.setGridTransport { _, _, mobile in
      #expect(mobile)
      return try raster(level)
    }
    try await queue.enqueueSeabed(id)
    try await queue.wait()
    let job = try #require(await queue.jobs.first)
    #expect(job.state == .mobile)
    try await queue.resume(job.id, mobile: true)
    try await queue.wait()
    let grid = try #require(await queue.seabed()[id]?.tiles.first)
    #expect(grid.depth(at: bay.center) == (level == -1 ? 1 : 5999))
    let check = try LegCheck(path: path, areas: await queue.areas, notices: [], now: now)
    #expect(check == baseline)
    #expect(await queue.chart(Snapshot()) == snapshot)
  }
}

@Test func checkSeabedRetryAfterGatewayFailure() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let id = try store(bay, root: root)
  let queue = Downloads(directory: root, seabedEnabled: true)
  try await queue.open()
  await queue.setGridTransport { _, _, _ in
    WarningPacket(status: 502, media: "text/html", data: Data(), date: nil)
  }
  try await queue.enqueueSeabed(id)
  try await queue.wait()
  let failed = try #require(await queue.jobs.first)
  #expect(failed.state == .restart)
  await queue.setGridTransport { _, _, _ in try raster() }
  try await queue.restart(failed.id)
  try await queue.wait()
  #expect(await queue.seabed()[id]?.tiles.count == 1)
}
