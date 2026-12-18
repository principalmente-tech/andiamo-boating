import Foundation
import Testing

@testable import Coast

@Suite struct PMTests {
  @Test func directoryBoundaries() throws {
    // Root pointer and a tile run. Offsets include the one-byte bias.
    let data: [UInt8] = [2, 1, 3, 0, 2, 3, 4, 1, 1]
    let entries = try pmDirectory(data, ids: 1..<6, leaves: 20..<23, tiles: 30..<34)
    #expect(entries.map(\.ids) == [1..<4, 4..<6])
    #expect(entries.map(\.bytes) == [20..<23, 30..<34])
    #expect(entries.map(\.leaf) == [true, false])
    for (i, value) in [(0, 255), (1, 0), (2, 0), (3, 5), (4, 3), (5, 0), (6, 5), (7, 0), (8, 2)] {
      var invalid = data
      invalid[i] = UInt8(value)
      #expect(throws: CoastError.self) {
        try pmDirectory(invalid, ids: 1..<6, leaves: 20..<23, tiles: 30..<34)
      }
    }
    #expect(throws: CoastError.self) {
      try pmDirectory(
        [UInt8](repeating: 255, count: 10), ids: 1..<6, leaves: 20..<23, tiles: 30..<34)
    }
    #expect(throws: CoastError.self) {
      try pmDirectory(Array(data.dropLast()), ids: 1..<6, leaves: 20..<23, tiles: 30..<34)
    }
  }

  @Test func gzipMustFinishExactlyWithinBudget() throws {
    let gzip = Data([
      31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 75, 76, 28, 5, 163, 96, 20, 140, 84, 0, 0, 185, 151, 85,
      124, 0, 4, 0, 0,
    ])
    #expect(try pmExpand(gzip, limit: 1024) == [UInt8](repeating: 97, count: 1024))
    #expect(throws: CoastError.self) { try pmExpand(gzip, limit: 512) }
    #expect(throws: CoastError.self) { try pmExpand(gzip.dropLast(), limit: 1024) }
    #expect(throws: CoastError.self) { try pmExpand(gzip + gzip, limit: 2048) }
  }

  @Test func polygonOnly() throws {
    // MVT earth layer, extent 4096, triangle. Closes once, with no trailing commands.
    let bytes: [UInt8] = [
      26, 26, 10, 5, 101, 97, 114, 116, 104, 18, 15, 24, 3, 34, 11,
      9, 0, 0, 18, 128, 64, 0, 0, 128, 64, 15, 120, 2,
    ]
    let tile = PMTile(x: 2048, y: 2048)
    let land = try tile.polygons(bytes)
    #expect(land.first?.kind == "land")
    #expect(land.first?.paths.first?.count == 4)
    #expect(land.first?.paths.first?.first == Point(0, 0))
    #expect(land.first?.paths.first?.last == Point(0, 0))
    var label = bytes
    label[12] = 1
    #expect(try tile.polygons(label).isEmpty)
    var broken = bytes
    broken[25] = 9
    #expect(throws: CoastError.self) { try tile.polygons(broken) }
    #expect(throws: CoastError.self) { try tile.polygons(Array(bytes.dropLast())) }
  }
}

// Synthetic clustered archive. One leaf points every tile at the same triangle.
private actor PMFixture: RangeTransport {
  let file = Data(
    base64Encoded: """
      UE1UaWxlcwN/AAAAAAAAABkAAAAAAAAAmAAAAAAAAABmAAAAAAAAAP4AAAAAAAAAHQAAAAAAAAAbAQAAAAAAADAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQICAQAPAC62lIAHVs0A0klrgPipMgAAAAAAAAAAAB+LCAAAAAAAAv9jZGCQZQQAJ4IpcwUAAAAfiwgAAAAAAAL/q1bKS8xNVbJSCijKL8nPTSwoVnBKLE4FMpR0lMpSi4oz8/OAsiZ6hqZ6RmCh5JL8ovicxEqgnJJVdLVSZgpQPjWxqCRDqVYHyi1PLEktUqqNrQUAGpdE5V8AAAAfiwgAAAAAAAL/Y2S4uurqKlYDRgBB00d9CQAAAB+LCAAAAAAAAv+TkuJiTU0sKskQ4pdgVuLmZGAQanBgYGhw4K9gAgDwwoPOHAAAAA==
      """)!
  var requests = [String]()
  let drift: Bool
  init(drift: Bool = false) { self.drift = drift }

  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    let bounds = request.range.dropFirst(6)
    let start = try #require(Int(bounds.prefix { $0 != "-" }))
    let end = start + request.limit
    #expect(request.validator == (requests.isEmpty ? nil : "\"a\""))
    requests.append(request.range)
    return RangeReply(
      status: 206, media: "application/octet-stream", contentRange: "bytes \(bounds)/\(file.count)",
      length: request.limit, validator: drift && end == file.count ? "\"b\"" : "\"a\"",
      body: file.subdata(in: start..<end))
  }
}

extension PMTests {
  @Test func directoryToGeometry() async throws {
    let cells = Bounds(Point(8.90, 44.30), Point(9.10, 44.45)).cells
    let first = PMFixture()
    let second = PMFixture()
    let one = try await extractPM(cells, transport: first)
    let two = try await extractPM(cells.reversed(), transport: second)
    #expect(Set(one.covered) == Set(cells))
    #expect(one.features == two.features)
    #expect(one.features.count > 1)
    let requests = await first.requests
    #expect(await second.requests == requests)
    #expect(requests.count == 5)
    await #expect(throws: CoastError.mixed) {
      try await extractPM(cells, transport: PMFixture(drift: true))
    }
    var bad = first.file
    bad[63] = 255
    #expect(throws: CoastError.invalid) { try PMHeader(bad.prefix(127), size: bad.count) }
    bad[63] = 0
    bad[56] = 0
    bad[57] = 0
    #expect(throws: CoastError.invalid) { try PMHeader(bad.prefix(127), size: bad.count) }
  }

  @Test func malformedWorld() throws {
    var data = PMFixture().file
    for i in 110..<114 { data[i] = 0 }
    #expect(throws: CoastError.invalid) { try PMHeader(data.prefix(127), size: data.count) }
  }
  @Test func noPartialAliases() throws {
    let partial: [UInt8] = [2, 1, 3, 3, 2, 3, 3, 1, 3]
    #expect(throws: CoastError.invalid) {
      try pmDirectory(partial, ids: 1..<6, leaves: 0..<0, tiles: 30..<35)
    }
    let duplicate: [UInt8] = [2, 1, 3, 3, 2, 3, 3, 1, 1]
    #expect(try pmDirectory(duplicate, ids: 1..<6, leaves: 0..<0, tiles: 30..<35).count == 2)
  }
}
