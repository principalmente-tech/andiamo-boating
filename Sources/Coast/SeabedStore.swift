import Foundation

public struct SeabedLayer: Sendable {
  public static let credit =
    "This data product was created by EMODnet (https://emodnet.ec.europa.eu/en/), and is owned by the EU and licensed under the Creative Commons Attribution 4.0 International (CC BY 4.0) license."
  public let bounds: Bounds
  public let tiles: [SeabedTile]
  public let attempted: Bool
  public let retained: Int
  public let requests: Int
  public let bytes: Int
  public var missing: Int { bounds.cells.count - tiles.count }
  public var message: String {
    guard attempted else { return "Not saved" }
    let previous = retained > 0 ? " · \(retained) previous sections kept" : ""
    return "\(tiles.count) grid sections · \(missing) missing" + previous
  }
  public func tile(at point: Point) -> SeabedTile? {
    guard bounds.contains(point) else { return nil }
    return tiles.first { $0.bounds.contains(point) }
  }
}

struct SeabedAttempt: Codable {
  let only: Bool
  let allowance: Int
  var sent = 0
  var bytes = 0
}

private struct GridRecord: Codable {
  let revision: String
  let attempt: UUID
  let retrieved: Date
  let image: Data
  func verify(_ cell: Bounds) throws -> SeabedTile {
    guard revision == SeabedTile.coverage else { throw CoastError.invalid }
    return try SeabedTile(
      cell,
      WarningPacket(
        status: 200, media: "image/tiff", data: image, date: nil,
        disposition: SeabedTile.disposition), retrieved: retrieved)
  }
}

private struct GridReceipt: Codable {
  let attempt: SeabedAttempt
  let id: UUID
}

extension Downloads {
  private var gridFolder: URL { store.directory.appendingPathComponent("seabed") }
  private func gridFile(_ folder: URL, _ cell: Bounds) -> RecordFile<GridRecord> {
    RecordFile(url: folder.appendingPathComponent("\(cell.west)_\(cell.south)"))
  }
  private func gridReceipt(_ folder: URL) -> RecordFile<GridReceipt> {
    RecordFile(url: folder.appendingPathComponent("receipt"))
  }
  private var gridRetry: RecordFile<Date> {
    RecordFile(url: store.directory.appendingPathComponent("grid-retry"))
  }

  var retainedGridBytes: Int {
    guard seabedEnabled,
      let files = FileManager.default.enumerator(
        at: gridFolder, includingPropertiesForKeys: [.fileSizeKey])
    else { return 0 }
    var count = 0
    for case let url as URL in files {
      count += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
    return count
  }

  func setGridTransport(_ transport: @escaping WarningTransport) { gridTransport = transport }
  func cleanGrid() {
    let fm = FileManager.default
    if !seabedEnabled { return }
    for folder in (try? fm.contentsOfDirectory(at: gridFolder, includingPropertiesForKeys: nil))
      ?? []
    {
      guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
      guard let area = areas.first(where: { $0.id == id })?.chart.area else {
        try? fm.removeItem(at: folder)
        continue
      }
      let keep = Set(area.cells.map { gridFile(folder, $0).url.lastPathComponent } + ["receipt"])
      for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
      where !keep.contains(file.lastPathComponent) {
        try? fm.removeItem(at: file)
      }
    }
  }

  public func seabed() -> [UUID: SeabedLayer] {
    guard seabedEnabled else { return [:] }
    var layers = [UUID: SeabedLayer]()
    for area in areas {
      guard let bounds = area.chart.area else { continue }
      let folder = gridFolder.appendingPathComponent(area.id.uuidString)
      let receipt = try? gridReceipt(folder).read()
      var tiles = [SeabedTile]()
      var retained = 0
      for cell in bounds.cells {
        let file = gridFile(folder, cell)
        guard let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size < 65536,
          let data = try? file.read(), let tile = try? data.verify(cell)
        else { continue }
        tiles.append(tile)
        if let receipt, data.attempt != receipt.id { retained += 1 }
      }
      layers[area.id] = SeabedLayer(
        bounds: bounds, tiles: tiles, attempted: receipt != nil || !tiles.isEmpty,
        retained: retained, requests: receipt?.attempt.sent ?? 0, bytes: receipt?.attempt.bytes ?? 0
      )
    }
    return layers
  }

  func acquireGrid(_ job: Download, folder: URL) async throws {
    guard seabedEnabled, let attempt = job.grid else { throw CoastError.unsupported }
    let cells = job.bounds.cells
    guard cells.count * SeabedTile.bytes == attempt.allowance, attempt.sent <= cells.count else {
      throw CoastError.invalid
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let retry = try? gridRetry.read(), retry > now() { throw PieceError.rateLimited }
    for cell in cells.dropFirst(attempt.sent) {
      try Task.checkCancellation()
      switch link() {
      case .mobile where !job.mobile: throw PieceError.mobile
      case .constrained: throw PieceError.constrained
      case .offline: throw PieceError.offline
      default: break
      }
      guard available() >= 131072 else { throw PieceError.space }
      let url = try SeabedTile.url(cell)
      try reserveGrid(job.id)
      let packet = try await gridTransport(url, SeabedTile.bytes, job.mobile)
      try Task.checkCancellation()
      try receivedGrid(job.id, count: packet.data.count)
      if packet.status == 429 || packet.retry != nil {
        let meter = ResponseMeter()
        meter.rateLimited(packet.retry)
        try gridRetry.write(max(meter.retryAfter ?? now(), now() + 600))
        throw PieceError.rateLimited
      }
      guard packet.status == 200 else { throw CoastError.offline }
      guard (try? SeabedTile(cell, packet).hasDepth) == true else { continue }
      try gridFile(folder, cell).write(
        GridRecord(
          revision: SeabedTile.coverage, attempt: job.id, retrieved: now(), image: packet.data))
    }
  }

  func publishGrid(_ job: Download, folder: URL, target: UUID) throws {
    guard seabedEnabled, let attempt = job.grid else { return }
    let saved = gridFolder.appendingPathComponent(target.uuidString)
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
    for cell in job.bounds.cells {
      guard let record = try? gridFile(folder, cell).read(), (try? record.verify(cell)) != nil
      else { continue }
      try gridFile(saved, cell).write(record)
    }
    try gridReceipt(saved).write(GridReceipt(attempt: attempt, id: job.id))
  }
}
