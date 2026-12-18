import Foundation
import Testing

@testable import Coast

private let center = Point(7.53, 43.78)
private let west = Bounds(Point(7.49, 43.77), Point(7.55, 43.79))
private let east = Bounds(Point(7.52, 43.77), Point(7.61, 43.79))

private func listing(
  _ id: String, _ name: String?, _ tags: [String: String], _ point: Point = center
) -> Feature {
  Feature(id: id, kind: "place", name: name, paths: [[point]], tags: tags)
}

private let cafe = listing(
  "cafe", "L’Été",
  [
    "amenity": "restaurant", "name:el": "Σπίτι", "alt_name": "Café;Auberge",
    "opening_hours": "Mo-Fr 11:00-16:00", "seasonal": "summer", "access": "private",
  ])
private let other = Point(7.59, 43.78)
private func sheet(_ bounds: Bounds, _ places: [Feature], _ edition: String = "1") -> Snapshot {
  var chart = Snapshot()
  chart.area = bounds
  chart.downloaded = Date(timeIntervalSince1970: edition == "1" ? 1000 : 2000)
  chart.revisions = ["base", edition]
  chart.features = places
  return chart
}

@Test func stopIndexIdentity() throws {
  let duplicate = listing("second", "l’été", ["amenity": "restaurant", "alt_name": "Le Bleu"])
  let otherID = listing("second2", "l’été", ["amenity": "restaurant", "ref": "A"])
  let pier = Feature(
    id: "pier", kind: "pier", name: "L’Été", paths: [[center]], tags: ["amenity": "restaurant"])
  let neighbors = ["a", "b"].map {
    listing($0, "Buoy", ["seamark:type": "mooring", "seamark:mooring:category": "buoy"])
  }
  let beach = ["x", "y"].map { listing($0, nil, ["natural": "beach"]) }
  let chart = sheet(west, [cafe, duplicate, otherID, pier] + neighbors + beach)
  let index = StopIndex(snapshot: chart, gems: [])
  #expect(index.search(query: "Le Bleu", bounds: west).first?.id == cafe.id)
  #expect(index.search(query: "restaurant", bounds: west).count == 3)
  #expect(index.search(query: "mooring buoy", bounds: west).count == 2)
  #expect(index.search(query: "beach", bounds: west).count == 2)
  #expect(!cafe.restrictive)
  let dinner = try #require(index.stops.first { $0.id == "cafe" })
  #expect(dinner.waterCandidate == nil)
  #expect(dinner.details.contains { $0.contains("summer") })
  #expect(dinner.details.contains { $0.contains("11:00") })
  #expect(dinner.details.contains { $0.contains("private") })
  #expect(dinner.details.contains { $0.contains("Opening now unknown") })
}

@Test func stopIndexGems() throws {
  var book = Personal()
  var gem = Gem(name: "Secret", point: center, note: "fennel", listing: cafe, water: other)
  try book.saveGem(gem)
  try book.saveGem(Gem(name: "Secret", point: center))
  let chart = sheet(west, [cafe])
  let index = StopIndex(snapshot: chart, gems: book.gems)
  #expect(index.search(query: "gem", bounds: west).count == 2)
  let hit = try #require(index.search(query: "fennel", bounds: west).first)
  #expect(hit.reason == "Matches private note")
  #expect(hit.stop.name == cafe.name)
  #expect(!hit.stop.details.joined().contains("fennel"))
  #expect(hit.stop.waterCandidate == nil)
  #expect(hit.stop.gem?.water == other)
  let moved = listing("cafe", "L’Été", cafe.tags, other)
  let changed = StopIndex(snapshot: sheet(east, [moved]), gems: book.gems)
  #expect(changed.search(query: "fennel", bounds: west).first?.stop.feature == nil)
  gem.point = other
  try book.saveGem(gem)
  #expect(book.gems.first?.water == nil)
  book.deleteGem(gem.id)
  #expect(book.gems.count == 1)
}

private struct NoStopTransport: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Transport during local search")
    throw CoastError.offline
  }
}

private let hidden = "SaffronBeforeDusk"
private let chosen = "Myrtle Steps"

private func seedStops(_ store: LocalStore) throws {
  let places = (0..<26).map { n in
    listing(
      "b\(n)", "Port", ["leisure": "marina", "ref": "\(n)"],
      Point(7.505 + Double(n) * 0.0001, 43.78))
  }
  let first =
    places + [
      cafe,
      listing("a", "Παραλία", ["natural": "beach"], Point(7.5, 43.78)),
      listing("b", "Portside", ["shop": "chandler"], Point(7.52, 43.78)),
      listing("c", nil, ["seamark:mooring:category": "buoy"], Point(7.51, 43.78)),
      listing("d", "مرسى", ["seamark:type": "anchorage"], Point(7.51, 43.78)),
      listing("road", "Road", ["amenity": "fuel", "verified": "yes"], Point(7.51, 43.78)),
    ]
  let second = [
    cafe,
    listing("e", "Port", ["amenity": "boat_fuel"], other),
    Feature(id: "bay", kind: "reference", name: "Baie", paths: [[other]], tags: ["natural": "bay"]),
  ]
  try store.writeLegacy(sheet(west, first))
  try store.promote(
    sheet(east, second, "2" + listingRevision), id: UUID(), name: "East", pinned: false)
  var view = Snapshot()
  view.center = center
  view.selectedID = cafe.id
  try store.updateView(view)
}

private func exercise(_ index: StopIndex) throws {
  func find(_ query: String) -> [StopHit] { index.search(query: query, bounds: west) }
  let all = find("")
  #expect(all.count > 20)
  #expect(all.map(\.nm) == all.map(\.nm).sorted())
  #expect(Set(all.flatMap(\.stop.roles)).count == 8)
  #expect(index.coverage(west).contains("Partial"))
  let places = find("port").filter { !$0.stop.overview }
  try #require(places.count == 28)
  #expect(places[25].stop.name == "Port")
  #expect(places[26].stop.name == "Portside")
  #expect(places[27].section == "Elsewhere on this phone")
  #expect(places[27].stop.summary == "Marine fuel mapped")
  #expect(find("Road").first?.stop.summary == "Fuel mapped · boat access unknown")
  #expect(find("Road").first?.stop.details.joined().contains("Verified") == false)
  #expect(find("Baie").first?.stop.reference == true)
  #expect(find("Baie").first?.stop.waterCandidate == nil)
  #expect(find("mooring buoy").first?.stop.name == "Unnamed mooring buoy")
  #expect(find("PARALIA").first?.reason == "Approximate spelling")
  #expect(find("παραλια").first?.stop.name == "Παραλία")
  #expect(find("مرسى").first?.stop.name == "مرسى")
  let overview = try #require(Overview.features.first { $0.kind == "port" }?.name)
  #expect(find(overview).last?.section == "Overview only")
  for term in ["CAFÉ", "cafe", "cafe\u{301}", "ΣΠΙΤΙ", "Aube", chosen, hidden] {
    let hit = try #require(find(term).first)
    #expect(hit.stop.name == cafe.name)
    #expect(hit.stop.gem?.name == chosen)
    #expect(hit.stop.gem?.water == other)
    #expect(!hit.stop.details.joined().contains(hidden))
  }
  #expect(find(hidden).first?.reason == "Matches private note")
  #expect(find("Auberge").count == 1)
}

@Test func stopIndexReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let directory = env["STOP_REPLAY"], let mode = env["REPLAY_MODE"] else { return }
  #expect(env["ANDIAMO_DENY_NETWORK"] == "1")
  let root = URL(fileURLWithPath: directory)
  let store = LocalStore(directory: root)
  if mode == "seed" { try seedStops(store) }
  let queue = Downloads(directory: root, transport: NoStopTransport())
  try await queue.open()
  var book = await queue.personal
  let chart = await queue.chart(try store.view())
  let index = StopIndex(snapshot: chart, gems: book.gems)
  let areas = await queue.areas
  switch mode {
  case "seed":
    try book.start("Sail", points: [center, other])
    try book.saveGem(Gem(name: chosen, point: center, note: hidden, listing: cafe, water: other))
    try await queue.savePersonal(book)
  case "replace":
    try exercise(index)
    #expect(chart.selected == cafe)
    let target = try #require(areas.first { $0.name == "East" })
    let replacement = sheet(
      east, [listing("cafe", "Rebuilt", ["amenity": "restaurant"], other)], "3" + listingRevision)
    try store.promote(replacement, id: target.id, name: "East", pinned: false)
  case "updated":
    #expect(index.search(query: "Auberge", bounds: west).isEmpty)
    #expect(index.search(query: "Rebuilt", bounds: west).first?.stop.point == other)
    #expect(index.search(query: hidden, bounds: west).first?.stop.feature == nil)
  case "recover":
    try exercise(index)
    #expect(chart.selected == cafe)
    let target = try #require(areas.first { $0.name == "East" })
    try await queue.remove(target.id)
  case "remaining":
    #expect(index.search(query: hidden, bounds: west).first?.stop.feature == cafe)
    let last = try #require(areas.first)
    try await queue.remove(last.id)
  case "empty":
    #expect(areas.isEmpty)
    #expect(index.search(query: "Auberge", bounds: west).isEmpty)
    #expect(index.search(query: hidden, bounds: west).first?.stop.feature == nil)
    #expect(book.path == [center, other])
    let record = try #require(book.gems.first)
    book.deleteGem(record.id)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
    }
    await #expect(throws: (any Error).self) { try await queue.savePersonal(book) }
    #expect(await queue.personal.gems == [record])
  case "failed":
    #expect(book.gems.first?.name == chosen)
    #expect(book.path == [center, other])
  default: Issue.record("Unexpected step")
  }
}

@Test func stopIndexService() {
  let listing = listing("fuel", "Fuel", ["amenity": "boat_fuel"])
  let valid = DateInterval(start: Date(timeIntervalSince1970: 10), duration: 30)
  let confirmation = ServiceConfirmation(listing: listing, service: "Fuel", valid: valid)
  func verified(_ item: Feature, _ date: Date) -> Bool {
    Stop(item, point: center, downloaded: date, confirmations: [confirmation], now: date).details
      .contains("Verified marine service · Fuel")
  }
  #expect(verified(listing, valid.start))
  #expect(!verified(cafe, valid.start))
  #expect(!verified(listing, valid.end))
}

@Test func stopIndexConflictsAndExpiry() throws {
  let now = Date(timeIntervalSince1970: 5000)
  let restricted = listing(
    cafe.id, cafe.name, ["amenity": "restaurant", "navigation": "no", "alt_name": "Anse"])
  let earlier = SavedArea(id: UUID(), name: "Earlier", chart: sheet(west, [restricted]))
  var current = sheet(east, [cafe])
  current.downloaded = now
  current.expires = now.addingTimeInterval(1)
  let newer = SavedArea(id: UUID(), name: "Newer", chart: current)
  var chart = Snapshot()
  chart.combine([earlier, newer], now: now)
  let joined = StopIndex(snapshot: chart, gems: [], now: now)
  let match = try #require(joined.search(query: "Anse", bounds: west).first)
  #expect(match.stop.details.contains("Navigation prohibited"))
  #expect(match.stop.details.contains { $0.contains("Unresolved") })
  #expect(joined.search(query: "Restaurant", bounds: west).count == 1)
  let expired = StopIndex(snapshot: chart, gems: [], now: now.addingTimeInterval(2))
  #expect(expired.search(query: "Auberge", bounds: west).isEmpty)
  chart.combine([earlier, newer], now: now.addingTimeInterval(2))
  let fallback = StopIndex(snapshot: chart, gems: [], now: now.addingTimeInterval(2))
  #expect(fallback.search(query: "Anse", bounds: west).first?.stop.feature == restricted)
  #expect(
    StopIndex(snapshot: current, gems: [], now: now.addingTimeInterval(2)).coverage(east).contains(
      "unavailable"))
  #expect(StopIndex(snapshot: Snapshot(), gems: []).coverage(east).contains("No detail"))
}

@Test func stopIndexManualWater() throws {
  let at = Feature(id: "a", kind: "anchorage", paths: [[center]])
  let shape = Feature(id: "b", kind: "anchorage", paths: [[center, other]])
  let danger = Feature(id: "c", kind: "rock", paths: [[center]], tags: ["anchorage": "yes"])
  let index = StopIndex(snapshot: sheet(west, [at, shape, danger]), gems: [])
  let found = index.search(query: "anchorages", bounds: west)
  #expect(found.count == 3)
  #expect(found.compactMap(\.stop.waterCandidate) == [center])
  #expect(found.map(\.id) == ["a", "b", "c"])
}

@Test func stopAlternatives() throws {
  let chart = sheet(
    east,
    [
      cafe, listing("e", nil, ["amenity": "boat_fuel"], other),
      listing("a", nil, ["mooring": "buoy", "seamark:type": "anchorage"]),
      Feature(id: "bay", kind: "reference", name: "Bay", paths: [[center]]),
    ])
  let index = StopIndex(snapshot: chart, gems: [])
  var scope = BayScope(bounds: west, opening: "e")
  #expect(scope.search(index).map(\.id) == ["a", "cafe", "e"])
  scope.roles = ["Mooring buoy", "Anchorage"]
  #expect(scope.search(index).map(\.id) == ["a"])
  scope.capture(west)
  scope.roles = []
  #expect(scope.search(index).map(\.id) == ["a", "cafe"])
  scope.all = true
  #expect(scope.search(index).count == 3)
  scope.maximum = 45
  #expect(scope.group(nm: 6, knots: 8) == .matches)
  #expect(scope.group(nm: 6.01, knots: 8) == .outside)
  #expect(scope.group(nm: 6, knots: nil) == .unknown)
  #expect(scope.group(nm: nil, knots: 8) == .unknown)
}
