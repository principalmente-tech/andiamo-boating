import Coast
import Foundation

// Independent PyArrow WKB digests for the recorded v1 revision. Later
// snapshots can legitimately change and need fresh reference observations.
func comparePierSamples(_ chart: Snapshot, busy: Bool) throws {
  guard chart.revisions.contains(where: { $0.contains("af9df5f9608efe44bf3c5c96f3e9d29a-5570") })
  else {
    print("New raw revision. Historical WKB comparisons unverified.")
    return
  }
  let expected =
    busy
    ? [
      "osm/way/119395248": "32090b2e6cf263034f8f8776affcfa9b1cdb386a129c0b145cacaaa88084bc0b",
      "osm/way/300277617": "e47f9a32c34342caadc7774ac1d484622b419b6afe3a83f382cabae14600b90f",
    ] : ["osm/way/667369797": "17a2b0b516991f14302769c272a2ab5eec5c2f1797c6a58d91c96d170f99694c"]
  let surface = Set(chart.features.filter { $0.id.hasPrefix("pm/") }.flatMap { $0.paths.joined() })
  for (id, hash) in expected {
    let matches = chart.features.filter { $0.id == id && $0.kind == "pier" }
    guard matches.count == 1, let ring = matches[0].paths.first, matches[0].paths.count == 1 else {
      throw CoastError.invalid
    }
    var bytes = Data([1])
    func word(_ value: UInt32) {
      withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
    if ring.first == ring.last {
      word(3)
      word(1)
    } else {
      word(2)
    }
    word(UInt32(ring.count))
    for point in ring {
      for value in [point.lon, point.lat] {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
      }
    }
    let actual = Data(base64Encoded: digest(bytes))?.map { String(format: "%02x", $0) }.joined()
    guard actual == hash else { throw CoastError.invalid }
    print(
      "Independent pier WKB matches", id, "vertices", ring.count, "exact display vertices",
      ring.filter(surface.contains).count)
  }
}

// Public OSM source rows read independently using PyArrow, prior to
// geometry decoding. Only compare against the same immutable edition.
func comparePlaceSamples(_ chart: Snapshot) throws {
  let records = chart.features.filter { !$0.stopRoles.isEmpty }
  print(
    "Places", records.count,
    Dictionary(grouping: records.flatMap(\.stopRoles), by: { $0 }).mapValues(\.count),
    "listings incomplete", chart.listingsIncomplete, Overview.credit)
  guard !records.isEmpty, let bounds = chart.area else { throw CoastError.unsupported }
  let start = Date()
  let index = StopIndex(snapshot: chart, gems: [])
  let ready = Date()
  let hits = index.search(query: "restaurant", bounds: bounds)
  print(
    "Local index seconds", ready.timeIntervalSince(start), "restaurant query seconds",
    Date().timeIntervalSince(ready), "matches", hits.count, index.coverage(bounds))
  guard chart.revisions.contains(where: { $0.contains("af9df5f9608efe44bf3c5c96f3e9d29a-5570") })
  else {
    print("Changed archive · independent place samples unverified")
    return
  }
  let samples: [(String, String?, String)] =
    (chart.area?.west ?? 0) < 10
    ? [
      ("node/11394945693", "Uolli's BBQ", "Restaurant"),
      ("way/27925661", "Spiaggia di Portobello", "Beach"),
      ("node/4547516435", nil, "Fuel"),
      ("node/418883069", "Erg Casaccia", "Fuel"),
      ("node/4685223803", nil, "Anchorage"),
      ("node/2258131296", "Luise Yachting Riviera", "Marine service"),
      ("way/69000256", "Marina di Varazze", "Marina"),
    ]
    : [
      ("node/14174441001", "بو سويلم", "Restaurant"),
      ("way/772842685", "شاطئ الحمامة", "Beach"),
      ("node/9580601719", "محطةوقود", "Fuel"),
      ("way/788022105", nil, "Marina"),
    ]
  for (id, name, role) in samples {
    let matches = records.filter { $0.id == "osm/" + id }
    guard matches.count == 1, matches[0].name == name, matches[0].stopRoles.contains(role) else {
      print("Missing or changed source sample", id, role)
      throw CoastError.invalid
    }
    guard
      index.stops.contains(where: {
        $0.listingIDs.contains(matches[0].id) && $0.roles.contains(role)
      })
    else {
      throw CoastError.invalid
    }
    if id == "node/418883069" {
      guard matches[0].marineFuel, matches[0].tags["opening_hours"]?.hasPrefix("Apr-Oct") == true
      else {
        throw CoastError.invalid
      }
    }
    print("Independent place matches", id, name ?? "Unnamed", role)
  }
}
