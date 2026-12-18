import Foundation
import Testing

@testable import Coast

private let coastBox = Bounds(Point(6, 42), Point(7, 43))
private let beacon = Point(6.5, 42.5)
private let shore = Feature(
  id: "osm/way/1", kind: "coastline", paths: [[Point(6, 42), Point(6, 43)]])

private func edition(_ features: [Feature], _ stamp: Double, bounds: Bounds = coastBox) -> SavedArea
{
  var chart = Snapshot()
  chart.area = bounds
  chart.features = features
  chart.downloaded = Date(timeIntervalSince1970: stamp)
  chart.revisions = ["test", "\(stamp)"]
  return SavedArea(id: UUID(), name: "chart", chart: chart)
}

@Test func evidenceRealBaseOnly() {
  let map = Feature(id: "pm/land", kind: "land", paths: [[beacon]])
  #expect(ChartEvidence(areas: [edition([map], 1)], now: .now).patches.isEmpty)
  #expect(ChartEvidence(areas: [edition([], 2)], now: .now).patches.isEmpty)
  #expect(ChartEvidence(areas: [edition([shore], 1)], now: .now).patches.count == 1)
}

@Test func evidenceRetainsRestrictions() {
  let blocked = Feature(
    id: "limit", kind: "restricted_area", paths: [[beacon]],
    tags: ["navigation": "no", "uncertainty:m": "3", "bearing:from": "300", "bearing:to": "30"])
  let changed = Feature(id: "limit", kind: "light", paths: [[beacon]], tags: ["access": "no"])
  let early = edition([shore, blocked], 1)
  let late = edition([shore, changed], 2, bounds: Bounds(Point(6, 42.1), Point(6.8, 42.9)))
  let evidence = ChartEvidence(areas: [early, late], now: .now)
  let patch = evidence.patches.first(where: { $0.regions.contains(where: { $0.contains(beacon) }) })
  #expect(evidence.patches.contains { $0.supplemental && $0.features.contains(blocked) })
  #expect(patch?.conflict == true)
  #expect(blocked.prohibited && !changed.prohibited)
  #expect(blocked.direction == 300...390)
  #expect(blocked.uncertaintyMetres == 3)
}

@Test func evidenceReferences() {
  let unknown = Feature(
    id: "x", kind: "sounding", paths: [[beacon]], tags: ["seamark:sounding:depth": "9.3"])
  #expect(unknown.chartFacts.contains("Depth reference unknown"))
  #expect(!unknown.chartFacts.joined().contains("9.3"))
  let drying = Feature(
    id: "y", kind: "sounding", paths: [[beacon]],
    tags: ["seamark:sounding:depth": "-0.8", "seamark:vertical_datum": "LAT"])
  #expect(drying.chartFacts.contains("Drying height · 0.8 m above LAT"))
}

@Test func evidenceMultipart() throws {
  let ring = [Point(6, 42), Point(6.8, 42), Point(6, 43), Point(6, 42)]
  let bytes = Data([1, 6, 0, 0, 0, 2, 0, 0, 0])
  let polygon =
    Data([1, 3, 0, 0, 0, 1, 0, 0, 0, 4, 0, 0, 0])
    + ring.flatMap { [$0.lon, $0.lat] }.reduce(into: Data()) { data, value in
      data.append(contentsOf: withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) })
    }
  let reader = RawCursor(bytes + polygon + polygon)
  let item = try Feature(id: "land", kind: "land", paths: reader.paths(), parts: reader.parts)
  #expect(item.polygons == [[ring], [ring]])
  #expect(item.distance(to: Point(6.1, 42.1)) == 0)
}

@Test func evidencePartialCannotApprove() {
  let invalid = Feature(id: "coast", kind: "coastline", paths: [[beacon]])
  let open = Feature(id: "land", kind: "land", paths: [[beacon, Point(6, 42)]])
  let pier = Feature(id: "pier", kind: "pier", paths: [[beacon]])
  let partial = ChartEvidence(areas: [edition([invalid, open, pier], 1)], now: .now)
  #expect(partial.patches.allSatisfy { $0.supplemental })
  #expect(partial.patches.flatMap(\.features).contains(pier))
}

@Test func evidenceCorrections() {
  func layer(
    _ change: Int, _ reference: String, _ extra: [Feature] = [], accuracy: Double = 2,
    horizontal: String = "CRS84"
  ) -> SavedArea {
    var chart = edition([shore] + extra, Double(10 - change)).chart
    var profile = EditionProfile()
    profile.lineage = "coast"
    profile.correction = change
    profile.horizontal = horizontal
    profile.vertical = reference
    profile.epoch = 2000
    profile.accuracyMetres = accuracy
    chart.editionProfile = profile
    return SavedArea(id: UUID(), name: "Edition", chart: chart)
  }
  let limit = Feature(
    id: "limit", kind: "restriction", paths: [[beacon]], tags: ["navigation": "no"])
  let old = layer(1, "LAT", [limit])
  let new = layer(2, "LAT")
  let mixed = layer(2, "MSL")
  let uncertain = layer(2, "LAT", accuracy: 5)
  let unknown = layer(2, "LAT", horizontal: "Untransformed")
  let current = ChartEvidence(areas: [old, new], now: .now)
  #expect(current.patches.map(\.id) == [new.id])
  var chart = Snapshot()
  chart.combine([old, new])
  #expect(chart.disagreements(at: beacon, tolerance: 0.01).isEmpty)
  chart.combine([old, mixed])
  #expect(!chart.disagreements(at: beacon, tolerance: 0.01).isEmpty)
  #expect(
    ChartEvidence(areas: [old, mixed], now: .now).patches.flatMap(\.features).contains(limit))
  #expect(ChartEvidence(areas: [old, uncertain], now: .now).patches.first?.id == old.id)
  #expect(ChartEvidence(areas: [unknown], now: .now).patches.isEmpty)
}

@Test func evidencePersistentRestriction() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let store = LocalStore(directory: dir)
  let limit = Feature(
    id: "osm/relation/99", kind: "restricted_area", paths: [[beacon]], tags: ["navigation": "no"])
  let a = edition([shore, limit], 1)
  let b = edition([shore], 2)
  try store.promote(a.chart, id: a.id, name: "Box", pinned: false)
  try store.promote(b.chart, id: a.id, name: "Box", pinned: false)
  let records = try LocalStore(directory: dir).library(now: .now, permitted: true)
  #expect(
    ChartEvidence(areas: records, now: .now).patches.flatMap(\.features).contains { $0.prohibited })
}

@Test func evidenceLightReferenceAndSectors() {
  let mixed = Feature(
    id: "light", kind: "light", paths: [[beacon]],
    tags: [
      "seamark:light:height": "10", "depth:datum": "LAT", "depth": "5",
      "seamark:light:1:colour": "green", "seamark:light:1:sector_end": "180",
      "seamark:light:2:range": "4", "seamark:light:2:period": "5",
    ])
  let facts = mixed.chartFacts
  #expect(facts.contains("Height reference unknown"))
  #expect(facts.contains("Depth · 5.0 m below LAT"))
  #expect(facts.contains("Light 1 · Colour · green"))
  #expect(facts.contains("Light 1 · Sector ends · 180° true"))
  #expect(facts.contains("Light 2 · Nominal range · 4 NM"))
  #expect(facts.contains("Light 2 · Period · 5 s"))
}
