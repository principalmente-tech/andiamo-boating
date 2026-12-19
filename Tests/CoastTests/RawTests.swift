import Foundation
import Testing

@testable import Coast

@Test func rawGeometry() throws {
  func word(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
  }
  let ring = [Point(1, 2), Point(2, 1), Point(3, 3), Point(1, 2)]
  var bytes = Data([1]) + word(3) + word(2)
  for scale in [1.0, 0.5] {
    bytes += word(4)
    for p in ring {
      for v in [p.lon, p.lat] {
        bytes += withUnsafeBytes(of: (v * scale).bitPattern.littleEndian) { Data($0) }
      }
    }
  }
  #expect(try RawCursor(bytes).paths() == [ring, ring.map { Point($0.lon / 2, $0.lat / 2) }])
  #expect(throws: CoastError.self) { try RawCursor(bytes.dropLast()).paths() }
  #expect(throws: CoastError.self) { try RawCursor(bytes + Data([0])).paths() }
}

@Test func rawCompactAndDeltaBounds() throws {
  #expect(throws: CoastError.self) { try RawCursor(Data([0xff, 0xff])).fields() }
  #expect(throws: CoastError.self) {
    try RawCursor(
      Data([0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0])
    ).fields()
  }
  #expect(try RawCursor(Data([128, 1, 4, 3, 20, 4, 0, 0, 0, 0])).delta(3) == [10, 12, 14])
  #expect(throws: CoastError.self) {
    try RawCursor(Data([128, 1, 4, 3, 20, 4, 65, 0, 0, 0])).delta(3)
  }
  #expect(throws: CoastError.self) { try RawCursor(Data(repeating: 255, count: 15)).unsigned() }
}

@Test func rawDuckDBPadding() throws {
  let packed = Data([65, 3]) + Data(count: 31)
  #expect(try RawCursor(packed).hybrid(3, width: 1) == [1, 1, 0])
  #expect(throws: CoastError.self) { try RawCursor(packed.dropLast()).hybrid(3, width: 1) }
}

private actor RawFixture: RangeTransport {
  private(set) var requests = [String]()
  let bytes: Data
  init(_ file: String = "seam") throws {
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    bytes = try Data(contentsOf: base.appendingPathComponent("Scripts/raw/\(file).parquet"))
  }
  func fetch(_ query: RangeQuery) throws -> RangeReply {
    #expect(query.validator == (requests.isEmpty ? nil : "\"one\""))
    requests.append(query.range)
    let start =
      Int(query.range.dropFirst(6).prefix(while: { $0 != "-" })) ?? bytes.count - query.limit
    let end = start + query.limit
    return RangeReply(
      status: 206, media: "application/vnd.apache.parquet",
      contentRange: "bytes \(start)-\(end-1)/\(bytes.count)", length: query.limit,
      validator: "\"one\"", body: bytes.subdata(in: start..<end))
  }
}

@Test func rawSeamsAndPruning() async throws {
  let a = Bounds(west: 8.9, south: 44.2, east: 9, north: 44.4)
  let b = Bounds(west: 9, south: 44.2, east: 9.1, north: 44.4)
  let left = try await extractRaw([a], transport: RawFixture())
  let right = try await extractRaw([b], transport: RawFixture())
  let both = try await extractRaw([b, a], transport: RawFixture())
  #expect(left.features == right.features && left.features == both.features)
  #expect(both.features.count == 4)
  #expect(both.features.first?.name == "Píer")
  #expect(both.features.first?.paths == [[Point(8.99, 44.3), Point(9.01, 44.3)]])
  let dateline = Bounds(west: 179.9, south: 44.2, east: -179.9, north: 44.4).cells
  let reader = try RawFixture()
  let empty = try await extractRaw(dateline, transport: reader)
  #expect(empty.features.isEmpty)
  #expect(await reader.requests.count == 3)
}

@Test func rawCaptureOrder() async throws {
  for (a, b) in [
    (Point(8.94, 44.24), Point(9.03, 44.36)), (Point(179.95, 44.25), Point(-179.94, 44.32)),
  ] {
    let first = try RawFixture()
    let second = try RawFixture()
    _ = try await extractRaw(Bounds(a, b).cells, transport: first)
    _ = try await extractRaw(Bounds(b, a).cells.reversed(), transport: second)
    let expected = await first.requests
    #expect(await second.requests == expected)
  }
}

@Test func rawStops() async throws {
  let box = Bounds(west: 8.9, south: 44.2, east: 9, north: 44.4)
  let layer = try await extractRaw([box], transport: RawFixture("stops"))
  #expect(layer.covered == [box])
  #expect(
    layer.features.map(\.kind) == [
      "pier", "restaurant", "beach", "fuel", "buoy_lateral", "reference",
    ])
  #expect(layer.gaps.contains(where: { $0.contains("listings") }))
  #expect(layer.features.first?.tags["alt_name"] == "Molos")
  #expect(layer.features.first?.solid == true)
  #expect(layer.features.allSatisfy { !$0.prohibited })
}

@Test func rawStopRoles() {
  func feature(_ tags: [String: String]) -> Feature {
    Feature(id: "test", kind: "place", paths: [[Point(8, 44)]], tags: tags)
  }
  let mark = feature([
    "leisure": "marina", "amenity": "fuel", "boat": "yes",
    "seamark:small_craft_facility:category": "water_tap;pump_out;crane;slipway;repair;chandler",
  ])
  #expect(mark.stopRoles == ["Marina", "Fuel", "Marine service"])
  #expect(mark.marineFuel)
  #expect(mark.facilities.count == 6)
  #expect(!feature(["amenity": "fuel"]).marineFuel)
  #expect(feature(["seamark:type": "buoy_lateral"]).stopRoles.isEmpty)
  #expect(feature(["seamark:type": "mooring"]).stopRoles.isEmpty)
  #expect(
    feature(["seamark:type": "mooring", "seamark:mooring:category": "buoy"]).stopRoles == [
      "Mooring buoy"
    ])
  #expect(feature(["shop": "convenience", "drinking_water": "yes"]).stopRoles.isEmpty)
  #expect(feature(["shop": "chandler"]).stopRoles == ["Marine service"])
}

@Test func rawMoreFacilities() {
  let power = StopTags([
    "seamark:type": "small_craft_facility", "seamark:small_craft_facility:category": "electricity",
  ])
  #expect(power.roles == ["Marine service"])
  #expect(power.facilities == ["Shore power"])
  #expect(StopTags(["waterway": "fuel"]).marineFuel)
  #expect(StopTags(["waterway": "fuel"]).roles == ["Fuel"])
  #expect(StopTags(["amenity": "fuel", "motorboat": "yes"]).marineFuel)
}

@Test func rawListingGapInPatch() throws {
  var sheet = Snapshot()
  sheet.area = Bounds(Point(8.91, 44.33), Point(9.02, 44.36))
  sheet.downloaded = Date()
  sheet.revisions = ["first", "raw" + listingRevision]
  sheet.messages = [listingGap]
  var assembled = Snapshot()
  assembled.combine([SavedArea(id: UUID(), name: "A", chart: sheet)])
  #expect(assembled.detail?.first?.listingsIncomplete == true)
}

@Test func rawBatchRevision() async throws {
  // An area can straddle the edge of the bundled survey. Its archive
  // and catalog revisions must still match across the 128-cell split.
  let covered = Bounds(Point(12.56, 44.07), Point(12.59, 44.10))
  let neighbor = Bounds(Point(12.60, 44.07), Point(12.62, 44.10))
  let survey = try await extractRaw([covered], transport: RawFixture())
  let nearby = try await extractRaw([neighbor], transport: RawFixture())
  #expect(!survey.features.isEmpty)
  #expect(nearby.features.isEmpty)
  #expect(survey.revision == nearby.revision)
}

@Test func rawLargeColumnSelection() async throws {
  let bytes = try RawFixture().bytes.subdata(in: 479..<558)
  let shapes = try RawPage(bytes, column: 8, count: 4).strings()
  let reader = try GeometryStream(
    first: bytes.dropLast(12), size: bytes.count, rows: 4, selected: [0, 3])
  #expect(throws: CoastError.self) { try reader.finish() }
  try reader.consume(bytes.suffix(12))
  #expect(try reader.finish() == [0: shapes[0], 3: shapes[3]])
  #expect(throws: CoastError.self) { try reader.consume(Data([0])) }
  #expect(throws: CoastError.self) {
    try GeometryStream(first: bytes, size: bytes.count + 1, rows: 4, selected: [0])
  }
}

@Test func rawSeparatePaths() {
  let area = Bounds(Point(32, 31), Point(33, 32))
  let west = [Point(-180, 31), Point(-165, 32)]
  let east = [Point(175, 31), Point(180, 32)]
  #expect(GeometryStream.disjoint([west, east], from: [area]))
  #expect(!GeometryStream.disjoint([west + east], from: [area]))
  #expect(!GeometryStream.disjoint([west, [Point(31, 31), Point(34, 32)]], from: [area]))
  #expect(!GeometryStream.disjoint([[]], from: [area]))
}

@Test func rawMultiplePages() async throws {
  let first = try RawFixture().bytes.subdata(in: 479..<558)
  let last = try RawFixture("stops").bytes.subdata(in: 744..<835)
  let column = first + last
  let shapes = try RawPage(last, column: 8, count: 7).strings()
  let selected = try await GeometryStream.read(column: column.indices, rows: 11, selected: [5]) {
    offset, size in column.subdata(in: offset..<(offset + size))
  }
  #expect(selected == [5: shapes[1]])
  await #expect(throws: CoastError.self) {
    try await GeometryStream.read(column: column.indices, rows: 10, selected: [0]) {
      offset, size in column.subdata(in: offset..<(offset + size))
    }
  }
}
