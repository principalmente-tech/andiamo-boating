import Foundation

public struct TideLayer: Sendable {
  public let stations: [TideStation]
  public let retrieved: Date?
  public let message: String
  public let attempted: Bool
  public let bytes, requests: Int
}

struct TideAttempt: Codable {
  let only: Bool
  let allowance: Int
  var bytes = 0
  var requests = 0
  var reused = false
  var pending = false
  var retryAfter: Date?
  var needed = 0
}

private struct TideArchive: Codable {
  let retrieved: Date
  let data: Data
}

private struct TideReceipt: Codable {
  let revision: String
  let area: UUID
  let bounds: Bounds
  let ids: [String]?
  let bytes, requests: Int
}

struct TideIndex {
  let stations: [TideStation]
  let retrieved: Date
  let fileBytes: Int

  func subset(_ bounds: Bounds) -> [TideStation] {
    stations.filter { $0.relevant(to: bounds) }
  }

  static func verified(_ data: Data) throws -> [TideStation] {
    guard Ticon.permitted(.derive), Ticon.permitted(.retain) else { throw CoastError.unsupported }
    let stations = try Ticon.decode(data)
    let unique = Dictionary(grouping: stations, by: \.id)
    var checked = [TideStation]()
    // Decode never substitutes another gauge. Exercise the prediction path
    // even when the user's requested window lies outside its horizon.
    for station in stations {
      try Task.checkCancellation()
      guard station.point.valid, !station.id.isEmpty, unique[station.id]?.count == 1,
        Harmonics.height(station, at: Harmonics.range.lowerBound)?.isFinite == true
      else { continue }
      checked.append(station)
    }
    guard !checked.isEmpty else { throw CoastError.invalid }
    return checked.sorted { $0.id < $1.id }
  }
}

extension Downloads {
  private var tideDirectory: URL { store.directory.appendingPathComponent("tides") }
  private var tideFile: RecordFile<TideArchive> {
    RecordFile(url: tideDirectory.appendingPathComponent("archive"))
  }
  private func receipt(_ id: UUID) -> RecordFile<TideReceipt> {
    RecordFile(url: tideDirectory.appendingPathComponent(id.uuidString))
  }
  var canUseTides: Bool {
    tidesEnabled && allowsTide(.retain) && allowsTide(.derive)
      && allowsTide(.display)
  }

  public func tideCost() -> Int {
    canUseTides && tideIndex == nil && allowsTide(.access) ? Ticon.bytes : 0
  }

  public func tideEstimate() -> Estimate {
    Estimate(tideBytes: tideCost(), retained: tideIndex?.fileBytes ?? 0)
  }

  public func tides() -> [UUID: TideLayer] {
    guard tidesEnabled else { return [:] }
    if !allowsTide(.retain) { purgeTides() }
    var layers = [UUID: TideLayer]()
    for area in areas {
      let file = receipt(area.id)
      let attempted = FileManager.default.fileExists(atPath: file.url.path)
      var stations = [TideStation]()
      var retrieved: Date?
      let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      let record = (size ?? Int.max) <= 65536 ? try? file.read() : nil
      let message: String
      if !canUseTides {
        message = "Tides disabled"
      } else if !attempted {
        message = "Tides not saved"
      } else if let record, let index = tideIndex, record.revision == Ticon.revision,
        record.area == area.id, record.bounds == area.chart.area,
        let ids = record.ids
      {
        let wanted = Set(ids)
        stations = index.subset(record.bounds).filter { wanted.contains($0.id) }
        retrieved = index.retrieved
        if stations.count < ids.count {
          message = "\(stations.count) retained · Some station records unavailable"
        } else {
          message =
            stations.isEmpty
            ? "No qualified stations in reach" : "\(stations.count) saved · Station coverage only"
        }
      } else {
        message = "Tides unavailable · Missing or unverified records"
      }
      layers[area.id] = TideLayer(
        stations: stations, retrieved: retrieved, message: message,
        attempted: attempted, bytes: record?.bytes ?? 0, requests: record?.requests ?? 0)
    }
    return layers
  }

  private func purgeTides() {
    tideIndex = nil
    try? FileManager.default.removeItem(at: tideDirectory)
  }

  func cleanTides() {
    guard tidesEnabled else { return }
    let files = FileManager.default
    guard allowsTide(.retain) else {
      purgeTides()
      return
    }
    let saved = Set(areas.map(\.id))
    for url in (try? files.contentsOfDirectory(at: tideDirectory, includingPropertiesForKeys: nil))
      ?? []
    {
      if let id = UUID(uuidString: url.lastPathComponent), !saved.contains(id) {
        try? files.removeItem(at: url)
      }
    }
    guard
      jobs.contains(where: { $0.tide != nil })
        || saved.contains(where: { files.fileExists(atPath: receipt($0).url.path) })
    else {
      purgeTides()
      return
    }
  }

  func loadTides() {
    cleanTides()
    guard canUseTides else { return }
    do {
      let size = try tideFile.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size > 0, size <= Ticon.bytes * 2, let archive = try tideFile.read() else { return }
      let stations = try TideIndex.verified(archive.data)
      tideIndex = TideIndex(stations: stations, retrieved: archive.retrieved, fileBytes: size)
    } catch {
      tideIndex = nil
    }
  }

  func associateTides(_ job: Download, target: UUID) throws {
    guard let attempt = job.tide, canUseTides else { return }
    let file = receipt(target)
    let ids = tideIndex?.subset(job.bounds).map(\.id)
    guard ids != nil || !FileManager.default.fileExists(atPath: file.url.path) else { return }
    let record = TideReceipt(
      revision: Ticon.revision, area: target, bounds: job.bounds,
      ids: ids, bytes: attempt.bytes, requests: attempt.requests)
    try FileManager.default.createDirectory(at: tideDirectory, withIntermediateDirectories: true)
    try file.write(record)
  }

  func saveTides(_ data: Data, stations: [TideStation]) throws {
    guard canUseTides, allowsTide(.access) else { throw CoastError.unsupported }
    try FileManager.default.createDirectory(at: tideDirectory, withIntermediateDirectories: true)
    let archive = TideArchive(retrieved: now(), data: data)
    try tideFile.write(archive)
    let size = try tideFile.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    tideIndex = TideIndex(stations: stations, retrieved: archive.retrieved, fileBytes: size)
  }
}
