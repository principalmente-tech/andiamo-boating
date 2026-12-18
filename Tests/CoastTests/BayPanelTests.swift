import Foundation
import Testing

@testable import Coast

private let start = Point(11.1, 40.1)
private let point = Point(11.12, 40.11)
private let home = Point(11.14, 40.1)
private let now = Date(timeIntervalSince1970: 1_735_729_200)
@Test func stopBaySetup() throws {
  var book = Personal()
  try book.start("Draft", points: [start, point])
  try book.addReturn(reverse: false)
  try book.change([point, home])
  var setup = BaySetup(book.current, selected: false, now: now)
  #expect(setup.home == nil)
  setup.chooseHome(start)
  setup.clock.zone = "Europe/Rome"
  setup.depart(now)
  setup.speed = "8"
  setup.stay = "180"
  #expect(setup.timing.departure == now)
  #expect(setup.timing.stay == 10800)
  setup.moveStart(point)
  #expect(setup.home == start && setup.fresh && setup.timing.departure == nil)
  #expect(!setup.standard)
  setup.depart(now + 60)
  #expect(setup.timing.departure == now + 60)
  #expect(book.current?.path(.home) == [point, home])
}

@MainActor @Test func stopBaySession() async throws {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = now
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]]),
    Feature(id: "a", kind: "anchorage", paths: [[point]]),
    Feature(id: "b", kind: "mooring_buoy", paths: [[home]]),
    Feature(id: "wall", kind: "breakwater", paths: [[home]]),
  ]
  var board = WarningBoard()
  board.now = now
  let areas = [SavedArea(id: UUID(), name: "East", chart: chart)]
  let book = Personal()
  let panel = BayPanel(
    book: book, chart: chart, areas: areas, board: board, scope: BayScope(bounds: chart.area!))
  await panel.settled()
  #expect(panel.checked.isEmpty && panel.rows(.unknown).count == 2)
  panel.setup.moveStart(start)
  panel.setup.speed = "9"
  panel.checked = ["b", "a"]
  panel.confirmChecked()
  await panel.settled()
  #expect(panel.rows(.matches).map(\.id) == ["a"])
  #expect(panel.rows(.unknown).map(\.id) == ["b"])
  #expect(panel.failures["b"] != nil)
  panel.confirm("b", at: Point(11.15, 40.11))
  panel.scope.roles = ["Anchorage"]
  panel.scope.roles = []
  await panel.settled()
  #expect(panel.rows(.matches).count == 2)
  panel.scope.maximum = 1
  await panel.settled()
  #expect(panel.rows(.matches).isEmpty)
  panel.scope.maximum = nil
  await panel.settled()
  let edit = try panel.offer("a")
  let created = try edit.applying(
    to: book, name: "Next", allowMissing: false, areas: areas, board: board)
  #expect(created.current?.stop?.water == point)
  #expect(created.current?.path(.home).last == start)
  #expect(book.plans.isEmpty)
  #expect(throws: PlotError.self) {
    try edit.applying(to: created, name: "Stale", allowMissing: false, areas: areas, board: board)
  }
  panel.setup.speed = ""
  await panel.settled()
  #expect(panel.rows(.unknown).count == 2)
  panel.reload(book: book, chart: chart, areas: [], board: board)
  await panel.settled()
  #expect(panel.routes.isEmpty)
  panel.close()
}

@Test func stopBayOmittedReturn() throws {
  var trip = Voyage(name: "Home", outbound: [start, home], home: [home, start])
  trip.work = PassageWork(repairReturn: true, drafts: [.out: [start, point], .home: []])
  trip.work?.draftTime = TripTiming(homeZone: "UTC", departure: now + 3600, knots: 8)
  var book = Personal()
  book.plans = [trip]
  book.openPassage(trip.id)
  var board = WarningBoard()
  board.now = now
  let preview = try PassageResult(book, areas: [], board: board)
  #expect(preview.hold == "Repair the return before replacing the selected pair")
}

private struct DeniedBay: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Transport during bay comparison")
    throw CoastError.offline
  }
}

@MainActor @Test func stopIndexReplayBays() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let path = env["STOP_REPLAY"], let mode = env["REPLAY_MODE"] else { return }
  try #require(env["ANDIAMO_DENY_NETWORK"] == "1")
  let root = URL(fileURLWithPath: path).appendingPathComponent("bays")
  let store = LocalStore(directory: root)
  if mode == "seed" {
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 40), Point(12, 41))
    chart.downloaded = now - 60
    chart.revisions = ["legacy", "first"]
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]]),
      Feature(id: "a", kind: "anchorage", paths: [[point]]),
      Feature(id: "b", kind: "mooring_buoy", paths: [[Point(11.15, 40.11)]]),
      Feature(id: "c", kind: "mooring_buoy", paths: [[Point(11.16, 40.11)]]),
      Feature(id: "wall", kind: "breakwater", paths: [[Point(11.16, 40.11), Point(11.16, 40.12)]]),
    ]
    try store.promote(chart, id: UUID(), name: "Local", pinned: false)
  }
  let queue = Downloads(directory: root, transport: DeniedBay(), now: { now }, link: { .offline })
  try await queue.open()
  var book = await queue.personal
  let areas = await queue.areas
  let chart = await queue.chart(Snapshot())
  let board = await queue.warnings()
  let scope = BayScope(bounds: Bounds(start, home), opening: "a")
  let panel = BayPanel(book: book, chart: chart, areas: areas, board: board, scope: scope)
  defer { panel.close() }
  await panel.settled()
  #expect(panel.checked.isEmpty && panel.water.isEmpty)
  if mode == "seed" {
    #expect(panel.hits.map(\.id) == ["a"])
    #expect(panel.setup.original == nil && panel.coverage.contains("Partial"))
    try book.start("Sail", points: [start, home])
    try book.addReturn(reverse: true)
    let time = TripTiming(
      homeZone: "UTC", departure: now + 3600, knots: 8, stay: 3600, deadline: now + 18000,
      origin: start, stop: home)
    try book.stage(PassageVersion(book.current!), time)
    for direction in [Course.home, .out] {
      book.openPassage(book.passageID, direction)
      let result = try PassageResult(book, areas: areas, board: board)
      try book.approve(result, current: result)
    }
    try #require(book.current?.revisions.count == 1)
    try await queue.savePersonal(book)
    return
  }
  let original = try #require(book.current)
  #expect(original.home == [home, start] && original.outbound == [start, home])
  #expect(original.revisions.count == 1)
  if mode == "replace" {
    #expect(panel.reference?.version.out == original.outbound)
    panel.scope.capture(Bounds(start, Point(11.2, 40.2)))
    panel.scope.roles = ["Anchorage", "Mooring buoy"]
    await panel.settled()
    #expect(panel.hits.count == 3)
    panel.checked = ["a", "b", "c"]
    panel.confirmChecked()
    await panel.settled()
    #expect(panel.rows(.matches).count == 2 && panel.failures["c"] != nil)
    panel.confirm("b", at: Point(11.151, 40.11))
    panel.scope.roles = ["Anchorage"]
    panel.scope.roles = []
    var change = BoatReview(original, proposed: nil)
    change.edit(.length, "11")
    panel.setup.apply(change.boat, speed: "8", width: original.width)
    await panel.settled()
    let offer = try panel.offer("b")
    let selected = PassageVersion(original, selected: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    await #expect(throws: (any Error).self) {
      try await queue.useBay(offer, name: "No partial", allowMissing: false)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    #expect(await queue.personal.plans.count == 1)
    var edited = try await queue.useBay(offer, name: nil, allowMissing: false)
    #expect(edited.current?.stop?.water == Point(11.151, 40.11))
    #expect(PassageVersion(edited.current!).boat.value(.length) == 11)
    #expect(PassageVersion(edited.current!, selected: true) == selected)
    edited.undo()
    #expect(PassageVersion(edited.current!) == PassageVersion(original))
    edited.openPassage(edited.passageID, .home)
    try edited.change([home, Point(12.1, 40.4), start])
    try await queue.savePersonal(edited)
    panel.reload(book: edited, chart: chart, areas: areas, board: board)
    await panel.settled()
    #expect(panel.routes["b"]?.back.path.isEmpty == true)
    let incomplete = try panel.offer("b")
    await #expect(throws: PlotError.self) {
      try await queue.useBay(incomplete, name: nil, allowMissing: false)
    }
    let staged = try await queue.useBay(incomplete, name: nil, allowMissing: true)
    #expect(staged.current?.path(.home) == [])
    #expect(staged.current?.revisions.last?.id == original.revisions.last?.id)
  } else {
    #expect(original.path(.home).isEmpty && original.stop?.id == "b")
    #expect(
      try PassageResult(book, areas: areas, board: board).hold
        == "Repair the return before replacing the selected pair")
    panel.switchSource()
    await panel.settled()
    #expect(panel.reference?.version.back == original.home)
    panel.confirm("a", at: point)
    panel.close()
    await panel.settled()
    #expect(panel.routes.isEmpty)
  }
}

@Test func stopBayExactDiversion() throws {
  var book = Personal()
  try book.start("Port", points: [start, point])
  let timing = TripTiming(
    homeZone: "Europe/Rome", departure: now, knots: 9, stay: 3600,
    deadline: now + 14400, origin: start, stop: point)
  try book.stage(PassageVersion(book.current!), timing)
  var setup = BaySetup(book.current, selected: false, now: now)
  setup.moveStart(point)
  let instant = try #require(setup.plannedLeave)
  setup.depart(instant)
  #expect(setup.timing.departure == instant)
  #expect(setup.timing.deadline == timing.deadline)
  setup.clock.departure += 60
  #expect(setup.timing.departure != instant)
}
