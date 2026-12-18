import Foundation

private struct PMMetadata: Decodable {
  struct VectorLayer: Decodable { let id: String }
  let name: String
  let version: String
  let vectorLayers: [VectorLayer]
}

// A run may reuse another run's bytes. Exact aliases are fetched once,
// adjacent blocks together, and partial overlaps are invalid.
private func pmGroups(_ ranges: Set<Range<Int>>) throws -> [[Range<Int>]] {
  var result = [[Range<Int>]]()
  var group = [Range<Int>]()
  for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
    if let first = group.first, let last = group.last {
      guard last.upperBound <= range.lowerBound else { throw CoastError.invalid }
      if last.upperBound != range.lowerBound || range.upperBound - first.lowerBound > 16 << 20 {
        result.append(group)
        group.removeAll(keepingCapacity: true)
      }
    }
    group.append(range)
  }
  if !group.isEmpty { result.append(group) }
  return result
}

extension RangeArchive {
  fileprivate func pmRead(_ block: Range<Int>) async throws -> Data {
    try await read(offset: block.lowerBound, length: block.count)
  }

  fileprivate func pmVersion(_ metadata: Range<Int>) async throws -> String {
    let bytes = try pmExpand(await pmRead(metadata), limit: 1 << 20)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let info = try? decoder.decode(PMMetadata.self, from: Data(bytes)),
      info.name == "Protomaps Basemap", info.version.hasPrefix("4."), info.version.count <= 24,
      Set(info.vectorLayers.map(\.id)).isSuperset(of: ["water", "earth"])
    else {
      throw CoastError.unsupported
    }
    return info.version
  }

  fileprivate func pmBlocks(_ header: PMHeader, desired: Set<Int>) async throws -> [Range<Int>:
    [Int]]
  {
    let root = try pmDirectory(
      pmExpand(await pmRead(header.root), limit: 2 << 20),
      ids: header.ids, leaves: header.leaves, tiles: header.tiles)
    var blocks = [Range<Int>: [Int]]()
    var index = 0
    let ordered = desired.sorted()
    for entry in root {
      while index < ordered.count && ordered[index] < entry.ids.lowerBound { index += 1 }
      guard index < ordered.count, entry.ids.contains(ordered[index]) else { continue }
      let entries: [PMEntry]
      if entry.leaf {
        let data = try pmExpand(await pmRead(entry.bytes), limit: 4 << 20)
        entries = try pmDirectory(data, ids: entry.ids, leaves: 0..<0, tiles: header.tiles)
      } else {
        entries = [entry]
      }
      for tile in entries {
        while index < ordered.count && ordered[index] < tile.ids.lowerBound { index += 1 }
        while index < ordered.count && tile.ids.contains(ordered[index]) {
          blocks[tile.bytes, default: []].append(ordered[index])
          index += 1
        }
        if index == ordered.count { break }
      }
    }
    return blocks
  }
}

public func extractPM(_ cells: [Bounds], transport: any RangeTransport, date: Date = Date())
  async throws -> Layer
{
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.timeZone = TimeZone(secondsFromGMT: 0)
  formatter.dateFormat = "yyyyMMdd"
  let build = formatter.string(from: date.addingTimeInterval(-2 * 86400))
  guard !cells.isEmpty, let url = URL(string: "https://build.protomaps.com/\(build).pmtiles") else {
    throw CoastError.unsupported
  }
  let archive = RangeArchive(
    url: url, transport: transport, media: ["application/octet-stream", "application/vnd.pmtiles"])
  let mask = try cells.map { try PMTile.covering($0) }
  var tiles = [Int: PMTile]()
  for group in mask {
    for tile in group { tiles[tile.id] = tile }
  }
  let data = try await archive.read(offset: 0, length: 127)
  guard let size = await archive.size, let tag = await archive.validator else {
    throw CoastError.invalid
  }
  let header = try PMHeader(data, size: size)
  let version = try await archive.pmVersion(header.metadata)
  let blocks = try await archive.pmBlocks(header, desired: Set(tiles.keys))
  var features = [Feature]()
  var loaded = Set<PMTile>()
  var gaps = [String]()
  let groups = try pmGroups(Set(blocks.keys))
  if let pieces = transport as? Pieces {
    let payload = blocks.keys.reduce(0) { $0 + $1.count }
    await pieces.project(
      bytes: payload + 16_000_000 + cells.count * 2_100_000,
      requests: groups.count + 3 + cells.count / 2)
  }
  for group in groups {
    try Task.checkCancellation()
    guard let start = group.first?.lowerBound, let end = group.last?.upperBound else {
      throw CoastError.invalid
    }
    let response: Data
    do {
      response = try await archive.pmRead(start..<end)
    } catch let error as CoastError
      where (error == .offline || error == .rateLimited) && !loaded.isEmpty
    {
      gaps.append(error == .offline ? "Offline" : "Rate limited")
      break
    }
    for block in group {
      try Task.checkCancellation()
      let offset = response.startIndex + (block.lowerBound - start)
      let bytes = response.subdata(in: offset..<(offset + block.count))
      let payload = try pmExpand(bytes, limit: 16 << 20)
      for id in blocks[block] ?? [] {
        guard let tile = tiles[id] else { throw CoastError.invalid }
        let polygons = try tile.polygons(payload)
        if !polygons.isEmpty {
          loaded.insert(tile)
          features.append(contentsOf: polygons)
        }
      }
    }
  }
  let covered = zip(cells, mask).compactMap { cell, required in
    !required.isEmpty && loaded.isSuperset(of: required) ? cell : nil
  }
  if covered.count < cells.count { gaps.append("Display detail incomplete") }
  return Layer(
    revision: "pm/\(version)/\(build)/z12/\(tag)", features: features, covered: covered, gaps: gaps)
}
