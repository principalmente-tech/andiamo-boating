import Foundation
import Testing

@testable import Coast

private let origin = Point(11.1, 40.1)
private let harbor = Point(11.2, 40.1)
private let alternate = Point(11.22, 40.1)
private let pier = Point(11.15, 40.1)
private let shore = Point(11.21, 40.1)
private let key = UUID(uuidString: "7D7E5922-C647-4B50-AECB-562EEAA54531")!

private func listing(_ water: Point) -> StopLink {
  StopLink(id: "trattoria", label: "Al molo", place: shore, water: water)
}
private func saved(_ extra: [Feature] = [], holes: [Bounds] = []) -> SavedArea {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.holes = holes
  chart.downloaded = Date()
  chart.revisions = ["coast", "places"]
  chart.features =
    [
      Feature(id: "shore", kind: "coastline", paths: [[Point(11.05, 39), Point(11.05, 42)]]),
      Feature(
        id: "trattoria", kind: "restaurant", name: "Al molo", paths: [[shore]],
        tags: ["amenity": "restaurant"]),
      Feature(id: "wall", kind: "breakwater", paths: [[Point(11.15, 40.09), Point(11.15, 40.12)]]),
      Feature(
        id: "pier", kind: "pier", paths: [[Point(11.23, 40.09), Point(11.23, 40.12)]],
        tags: ["accuracy": "4"]),
      Feature(
        id: "ban", kind: "restriction", paths: [[Point(11.3, 40.1)]], tags: ["navigation": "no"]),
    ] + extra
  return SavedArea(id: key, name: "Bay", chart: chart)
}

@Test func testStopPassagePointAndWidth() throws {
  var book = Personal()
  let board = WarningBoard()
  let areas = [saved(holes: [Bounds(Point(11.39, 40.09), Point(11.41, 40.11))])]
  func check(_ point: Point) throws -> StopConfirmation {
    try StopConfirmation(listing(point), book: book, areas: areas, board: board)
  }
  for point in [
    Point(11.01, 40.1), pier, Point(11.3, 40.1), Point(11.4, 40.1), Point(11.23004, 40.1),
  ] {
    #expect(throws: StopError.self) { try check(point) }
  }
  try book.start("From here", points: [origin])
  let before = try check(Point(11.23006, 40.1))
  try book.setWidth(PassageWidth(beam: 4, extra: nil))
  #expect(throws: StopError.self) { try check(before.stop.water) }
  #expect(throws: PlotError.stale) {
    try before.applying(.append, to: book, areas: areas, board: board)
  }
  let offer = try check(harbor)
  let next = try offer.applying(.append, to: book, areas: areas, board: board)
  #expect(next.path == [origin, harbor])
  #expect(book.path == [origin])
  #expect(try !PassageResult(next, areas: areas, board: board).active.canReview)
  let obstruction = Feature(id: "new", kind: "obstruction", paths: [[harbor]])
  let changed = [saved([obstruction])]
  #expect(throws: PlotError.stale) {
    try offer.applying(.append, to: book, areas: changed, board: board)
  }
  #expect(throws: StopError.self) {
    try StopConfirmation(offer.stop, book: book, areas: changed, board: board)
  }
}

@Test func testStopPassageEdits() throws {
  let areas = [saved()]
  let board = WarningBoard()
  var book = Personal()
  func offer(_ point: Point) throws -> StopConfirmation {
    try StopConfirmation(listing(point), book: book, areas: areas, board: board)
  }
  book = try offer(harbor).applying(
    .new(name: "Lunch", start: origin), to: book, areas: areas, board: board)
  try book.useSuggestion([origin, Point(11.15, 40.08), harbor], generated: [1])
  let path = book.path
  let choice = try offer(alternate)
  let appended = try choice.applying(.append, to: book, areas: areas, board: board)
  #expect(appended.path == path + [alternate])
  #expect(appended.current?.generated(.out) == [1])
  book = try choice.applying(.replace, to: book, areas: areas, board: board)
  #expect(book.path == Array(path.dropLast()) + [alternate])
  #expect(book.current?.stop == listing(alternate))
  #expect(book.current?.generated(.out) == [1])
  book.undo()
  #expect(book.path == path)
  #expect(book.current?.stop == listing(harbor))
  try book.change(Array(path.dropLast()))
  #expect(book.current?.stop == nil)
  book.undo()
  try book.addReturn(reverse: true)
  let moved = [alternate] + book.path.dropFirst()
  let manual = try StopMove(book, points: Array(moved), shared: .both, areas: areas, board: board)
  let detached = try manual.applying(keep: false, to: book, areas: areas, board: board)
  #expect(detached.current?.stop == nil)
  book = try manual.applying(keep: true, to: book, areas: areas, board: board)
  #expect(book.current?.stop == listing(alternate))
  book.undo()
  #expect(book.current?.stop == listing(harbor))
}

private struct Denied: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Unexpected transport during stop replay")
    throw CoastError.offline
  }
}

@Test func stopPassageReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let dir = env["STOP_PASSAGE_ROOT"], let mode = env["REPLAY_MODE"] else { return }
  let root = URL(fileURLWithPath: dir)
  if mode == "seed" {
    func ring(_ d: Double) -> [Point] {
      let sw = Point(11.35 - d, 40.1 - d)
      return [
        sw, Point(11.35 + d, sw.lat), Point(11.35 + d, 40.1 + d), Point(sw.lon, 40.1 + d), sw,
      ]
    }
    let island = Feature(id: "island", kind: "land", paths: [ring(0.01), ring(0.005)])
    try LocalStore(directory: root).promote(
      saved([island]).chart, id: key, name: "Bay", pinned: false)
  }
  let queue = Downloads(directory: root, transport: Denied(), link: { .offline })
  try await queue.open()
  var book = await queue.personal
  let areas = await queue.areas
  let board = await queue.warnings()
  func choice(_ point: Point) throws -> StopConfirmation {
    try StopConfirmation(listing(point), book: book, areas: areas, board: board)
  }
  switch mode {
  case "seed":
    #expect(throws: StopError.self) { try choice(pier) }
    #expect(throws: StopError.self) { try choice(Point(11.3, 40.1)) }
    #expect(throws: StopError.self) { try choice(Point(13, 40.1)) }
    let lagoon = Point(11.35, 40.1)
    let disconnected = try choice(lagoon).applying(
      .new(name: "Lagoon", start: origin), to: book, areas: areas, board: board)
    #expect(throws: SuggestionFailure.self) {
      try Suggestion(disconnected, .whole, areas: areas, board: board)
    }
    #expect(disconnected.path == [origin, lagoon])
    #expect(await queue.personal.plans.isEmpty)
    var gem = Gem(
      name: "Lunch", point: shore,
      listing: areas.first?.chart.features.first { $0.id == "trattoria" })
    gem.water = try choice(harbor).stop.water
    try book.saveGem(gem)
    try await queue.savePersonal(book)
    book = try await queue.applyStop(choice(harbor), edit: .new(name: "Lunch", start: origin))
    #expect(book.path == [origin, harbor])
    #expect(book.waypoints.isEmpty)
  case "suggest":
    #expect(book.current?.stop == listing(harbor))
    let route = try Suggestion(book, .whole, areas: areas, board: board)
    book = try await queue.use(route)
    #expect(book.path.last == harbor)
    #expect(book.current?.outbound.isEmpty == true)
    book = try await queue.approvePassage(PassageResult(book, areas: areas, board: board))
    #expect(book.current?.selectedStop == listing(harbor))
    let back = try Suggestion(book, .newReturn, areas: areas, board: board)
    book = try await queue.use(back)
    #expect(book.path.first == harbor)
    book = try await queue.approvePassage(PassageResult(book, areas: areas, board: board))
  case "pair":
    #expect(book.current?.revisions.last?.version.stop == listing(harbor))
    let change = try choice(alternate)
    await #expect(throws: PlotError.shared) { try await queue.applyStop(change, edit: .append) }
    let disconnected = try change.applying(
      .replace, shared: .disconnect, to: book, areas: areas, board: board)
    #expect(disconnected.current?.connected == false)
    book = try await queue.applyStop(change, edit: .append, shared: .both)
    #expect(book.current?.connected == true)
    #expect(book.current?.stop == listing(alternate))
    #expect(book.current?.selectedStop == listing(harbor))
  case "undo":
    #expect(book.path.suffix(2) == [harbor, alternate])
    book.undo()
    #expect(book.current?.stop == listing(harbor))
    #expect(book.current?.path(.home).first == harbor)
    try await queue.savePersonal(book)
    let replacement = try choice(alternate)
    book = try await queue.applyStop(replacement, edit: .replace, shared: .both)
    book = try await queue.approvePassage(PassageResult(book, areas: areas, board: board))
    #expect(book.current?.selectedStop == listing(harbor))
    book.openPassage(book.passageID, .home)
    try await queue.savePersonal(book)
  case "replace":
    let preview = try PassageResult(book, areas: areas, board: board)
    #expect(preview.readyToReplace)
    #expect(book.current?.selectedStop == listing(harbor))
    book = try await queue.approvePassage(preview)
    #expect(book.current?.selectedStop == listing(alternate))
    #expect(book.current?.revisions.last?.version.stop == listing(alternate))
    let original = try #require(book.gems.first?.water)
    #expect(try choice(original).stop == listing(harbor))
    var chart = areas[0].chart
    chart.features.append(Feature(id: "new-pier", kind: "pier", paths: [[original]]))
    try LocalStore(directory: root).promote(chart, id: key, name: "Bay", pinned: false)
  case "changed":
    let remembered = try #require(book.gems.first?.water)
    #expect(remembered == harbor)
    #expect(throws: StopError.self) { try choice(remembered) }
    #expect(book.current?.selectedStop == listing(alternate))
    try await queue.remove(key)
  case "loss":
    #expect(areas.isEmpty)
    #expect(book.gems.first?.water == harbor)
    #expect(book.current?.stop == listing(alternate))
    #expect(book.current?.selectedStop == listing(alternate))
    #expect(throws: StopError.self) { try choice(harbor) }
  default: Issue.record("Unexpected stop replay mode")
  }
}

@Test func testStopPassageFailedSave() async throws {
  let files = FileManager.default
  let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? files.removeItem(at: root) }
  try LocalStore(directory: root).promote(saved().chart, id: key, name: "Bay", pinned: false)
  let queue = Downloads(directory: root, transport: Denied(), link: { .offline })
  try await queue.open()
  var book = Personal()
  try book.start("Lunch", points: [origin])
  try await queue.savePersonal(book)
  let offer = try StopConfirmation(
    listing(harbor), book: book, areas: await queue.areas, board: await queue.warnings())
  let file = root.appendingPathComponent("personal")
  let before = try Data(contentsOf: file)
  try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
  defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
  await #expect(throws: (any Error).self) { try await queue.applyStop(offer, edit: .append) }
  #expect(try Data(contentsOf: file) == before)
  #expect(await queue.personal.path == [origin])
  #expect(await queue.personal.current?.stop == nil)
}

@Test func testStopPassageRejectsOverviewOnly() throws {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  let corner = Point(10, 39)
  let ring = [corner, Point(13, 39), Point(13, 42), Point(10, 42), corner]
  chart.features = [Feature(id: "pm/land", kind: "land", paths: [ring])]
  let inland = SavedArea(id: key, name: "Inland", chart: chart)
  do {
    _ = try StopConfirmation(
      listing(harbor), book: Personal(), areas: [inland], board: WarningBoard())
    Issue.record("Display geometry alone cannot establish navigable water.")
  } catch let failure as StopError {
    #expect(failure.missing)
  }
  chart.features.append(Feature(id: "original", kind: "land", paths: [ring]))
  let surveyed = SavedArea(id: key, name: "Inland", chart: chart)
  #expect(throws: StopError.self) {
    try StopConfirmation(
      listing(harbor), book: Personal(), areas: [surveyed], board: WarningBoard())
  }
}
