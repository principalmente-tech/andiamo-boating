import Foundation

private func rawKind(_ tags: [String: String]) -> String? {
  if tags["natural"] == "coastline" { return "coastline" }
  if let structure = tags["man_made"],
    ["pier", "breakwater", "lighthouse", "groyne"].contains(structure)
  {
    return structure
  }
  if tags["natural"] == "rock" { return "rock" }
  if tags["historic"] == "wreck" { return "wreck" }
  if let mark = tags["seamark:type"], !["ferry_route", "cable_submarine"].contains(mark) {
    return mark
  }
  if tags["navigation"] == "no" || tags["seamark:restricted_area:restriction"] != nil {
    return "restricted_area"
  }
  if tags["leisure"] == "marina" { return "marina" }
  if tags["waterway"] == "dock" { return "dock" }
  return nil
}

private struct RawRecord {
  let optional: Bool
  let index: Int
  let id: String
  let tags: [String: String]
  let kind: String
  let bounds: Bounds
}

extension RawGroup {
  fileprivate func candidates(_ bytes: Data, regions: [Bounds]) throws -> [RawRecord] {
    func page(_ i: Int) throws -> RawPage {
      let c = columns[i]
      let start = bytes.startIndex + c.range.lowerBound - columns[0].range.lowerBound
      return try RawPage(bytes[start..<(start + c.range.count)], column: i, count: c.count)
    }
    let coords = try (4...7).map { try page($0).doubles() }
    let types = try page(0).strings()
    let ids = try page(1).identifiers()
    let keys = try page(2)
    let values = try page(3)
    guard keys.repetition == values.repetition, keys.repetition.first == 0 else {
      throw CoastError.invalid
    }
    let k = try keys.strings()
    let v = try values.strings()
    var result = [RawRecord]()
    var start = 0
    for i in 0..<count {
      guard start < k.count else { throw CoastError.invalid }
      let first = start
      start += 1
      while start < k.count, keys.repetition[start] == 1 { start += 1 }
      let box = Bounds(
        west: coords[0][i], south: coords[1][i], east: coords[2][i], north: coords[3][i])
      guard box.west <= box.east, box.south <= box.north,
        extent.contains(Point(box.west, box.south)),
        extent.contains(Point(box.east, box.north))
      else { throw CoastError.invalid }
      if !regions.contains(where: box.intersects) { continue }
      var tags = [String: String]()
      for j in first..<start {
        guard let key = String(data: k[j], encoding: .utf8),
          let value = String(data: v[j], encoding: .utf8), tags[key] == nil
        else { throw CoastError.invalid }
        tags[key] = value
      }
      let nautical = rawKind(tags)
      guard let kind = nautical ?? StopTags(tags).optionalKind else { continue }
      guard let type = String(data: types[i], encoding: .utf8),
        ["node", "way", "relation"].contains(type)
      else { throw CoastError.invalid }
      result.append(
        RawRecord(
          optional: nautical == nil, index: i, id: "osm/\(type)/\(ids[i])", tags: tags, kind: kind,
          bounds: box))
    }
    guard start == k.count else { throw CoastError.invalid }
    return result
  }

  fileprivate func distantRows(
    _ records: [RawRecord], archive: RangeArchive, regions: [Bounds]
  ) async throws -> Set<Int> {
    let column = columns[8].range
    let wide = records.filter { !$0.optional && $0.bounds.east - $0.bounds.west >= 180 }
    guard !wide.isEmpty, column.count <= GeometryStream.limit else { return [] }
    let shapes = try await GeometryStream.read(
      column: column, rows: count, selected: Set(wide.map(\.index))
    ) { offset, length in
      try await archive.read(offset: offset, length: length)
    }
    var distant = Set<Int>()
    for row in wide {
      guard let bytes = shapes[row.index] else { throw CoastError.invalid }
      let paths = try RawCursor(bytes).paths()
      guard paths.allSatisfy({ $0.allSatisfy(row.bounds.contains) }) else {
        throw CoastError.invalid
      }
      if GeometryStream.disjoint(paths, from: regions) { distant.insert(row.index) }
    }
    return distant
  }

  fileprivate func features(_ records: [RawRecord], bytes: Data, gap: inout Bool) throws
    -> [Feature]
  {
    let shapes = try RawPage(bytes, column: 8, count: count).strings()
    return try records.compactMap { row in
      do {
        let reader = RawCursor(shapes[row.index])
        let paths = try reader.paths()
        guard paths.allSatisfy({ $0.allSatisfy(row.bounds.contains) }) else {
          throw CoastError.invalid
        }
        return Feature(
          id: row.id, kind: row.kind, name: row.tags["name"], paths: paths, tags: row.tags,
          parts: reader.parts)
      } catch CoastError.invalid where row.optional {
        gap = true
        return nil
      }
    }
  }
}

private func rawRead(_ archive: RangeArchive, _ range: Range<Int>) async throws -> Data {
  var data = Data()
  while data.count < range.count {
    let length = min(16 << 20, range.count - data.count)
    data += try await archive.read(offset: range.lowerBound + data.count, length: length)
  }
  return data
}

public func extractRaw(_ cells: [Bounds], transport: any RangeTransport) async throws -> Layer {
  guard !cells.isEmpty else { throw CoastError.unsupported }
  // Split disjoint longitude strips before pruning. A dateline selection must
  // never become one near-global scan, even when cells arrive out of order.
  var regions = [Bounds]()
  for cell in cells.sorted(by: { $0.west < $1.west }) {
    guard cell.valid, cell.west < cell.east else { throw CoastError.unsupported }
    if let previous = regions.last, previous.east >= cell.west {
      regions[regions.count - 1] = Bounds(
        west: previous.west, south: min(previous.south, cell.south),
        east: max(previous.east, cell.east), north: max(previous.north, cell.north))
    } else {
      regions.append(cell)
    }
  }
  let url = URL(
    string: "https://download.openplanetdata.com/osm/planet/geoparquet/v1/planet-latest.osm.parquet"
  )!
  let archive = RangeArchive(
    url: url, transport: transport, media: ["application/vnd.apache.parquet"])
  let tail = try RawCursor(await archive.tail(length: 8))
  let length = try tail.word()
  guard try tail.take(4) == Data("PAR1".utf8), length > 0, length <= 16 << 20,
    let size = await archive.size, size >= 12 + length, let revision = await archive.validator,
    try await archive.read(offset: 0, length: 4) == Data("PAR1".utf8)
  else { throw CoastError.invalid }
  let end = size - 8 - length
  let groups = try RawGroup.select(
    await archive.read(offset: end, length: length), end: end, regions: regions)
  let pieces = transport as? Pieces
  func reads(_ size: Int) -> Int { (size + (16 << 20) - 1) / (16 << 20) }
  if let pieces {
    var bytes = 0
    var requests = 0
    for group in groups {
      let geometry = group.columns[8].range
      let index = geometry.lowerBound - group.columns[0].range.lowerBound
      guard index <= 16 << 20, group.count <= 200_000 else { continue }
      bytes += index
      requests += 1
      if geometry.count <= 40 << 20 {
        bytes += geometry.count
        requests += reads(geometry.count)
      }
    }
    await pieces.project(bytes: bytes, requests: requests)
  }
  var result = [String: Feature]()
  var holes = Set<Bounds>()
  var gap = false
  var optionalGroups = [(RawGroup, [RawRecord])]()
  var failure: CoastError?
  for group in groups {
    try Task.checkCancellation()
    let start = group.columns[0].range.lowerBound
    let geometry = group.columns[8].range
    let index = start..<geometry.lowerBound
    if failure == .rateLimited {
      holes.formUnion(cells.filter(group.extent.intersects))
      continue
    }
    guard index.count <= 16 << 20, group.count <= 200_000 else {
      holes.formUnion(cells.filter(group.extent.intersects))
      continue
    }
    do {
      let candidates = try group.candidates(await rawRead(archive, index), regions: regions)
      guard !candidates.isEmpty else {
        if geometry.count <= 40 << 20 {
          await pieces?.skip(bytes: geometry.count, requests: reads(geometry.count))
        }
        continue
      }
      guard geometry.count <= 40 << 20 else {
        let distant: Set<Int>
        do {
          distant = try await group.distantRows(candidates, archive: archive, regions: regions)
        } catch CoastError.unsupported {
          distant = []
        }
        for row in candidates where !distant.contains(row.index) {
          if row.optional {
            gap = true
          } else {
            holes.formUnion(cells.filter(row.bounds.intersects))
          }
        }
        continue
      }
      if candidates.allSatisfy(\.optional) {
        optionalGroups.append((group, candidates))
        continue
      }
      for feature in try group.features(
        candidates, bytes: await rawRead(archive, geometry), gap: &gap)
      {
        if let previous = result[feature.id], previous != feature { throw CoastError.invalid }
        result[feature.id] = feature
      }
    } catch let error as CoastError where error == .offline || error == .rateLimited {
      failure = error
      holes.formUnion(cells.filter(group.extent.intersects))
    }
  }
  // An exhaustive index and all intersecting columns establish absence of
  // mapped records. Display coverage is checked independently by ChartEngine.
  if cells.allSatisfy(holes.contains) { throw failure ?? CoastError.unsupported }
  // A listing-only page must never make the base unusable. Fetch these
  // last. Keep approval, cancellation and archive rollover errors fatal.
  for (group, candidates) in optionalGroups {
    try Task.checkCancellation()
    do {
      let bytes = try await rawRead(archive, group.columns[8].range)
      for feature in try group.features(candidates, bytes: bytes, gap: &gap) {
        if let previous = result[feature.id], previous != feature { throw CoastError.mixed }
        result[feature.id] = feature
      }
    } catch let error as CoastError
      where [.invalid, .unsupported, .offline, .rateLimited].contains(error)
    {
      gap = true
      break
    } catch let error as PieceError where error == .offline || error == .rateLimited {
      gap = true
      break
    }
  }
  let surveys = try SurveyCatalog.read(cells)
  // Every batch uses the same catalog, including rows outside its footprints.
  let revisionNote = " · Survey catalog 15816282/20379067"
  let facts = Array(result.values) + surveys
  var gaps = holes.isEmpty ? [] : [failure?.rawValue ?? "Some coastal detail unavailable."]
  if gap { gaps.append(listingGap) }
  gaps.append(
    surveys.isEmpty
      ? "Limited depth information · No local survey extract"
      : "Partial survey · Gaps between depths remain unchecked")
  return Layer(
    revision: "OpenPlanetData v1 " + revision + revisionNote + listingRevision,
    features: facts.sorted { $0.id < $1.id },
    covered: cells.filter { !holes.contains($0) },
    gaps: gaps)
}
