import Foundation
import Testing

@testable import Coast

private let a = Point(11.1, 40.1)
private let b = Point(11.2, 40.1)
private let c = Point(11.3, 40.1)
private let key = UUID(uuidString: "32660770-ED5B-4CF8-A74A-878AA6FE8AFB")!
private func bay(_ walls: [Double] = [11.15, 11.25]) -> SavedArea {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = Date()
  chart.revisions = ["map", "coast"]
  chart.features =
    [Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])]
    + walls.map { x in
      Feature(id: String(x), kind: "pier", paths: [[Point(x, 40.09), Point(x, 40.12)]])
    }
  return SavedArea(id: key, name: "Bay", chart: chart)
}

@Test func suggestionLocalAndRequired() throws {
  var book = Personal()
  try book.start("Test", points: [a, b, c])
  let areas = [bay()]
  let board = WarningBoard()
  let edit = try Suggestion(book, .leg(1), areas: areas, board: board)
  #expect(edit.previous.active.path == book.path)
  #expect(!edit.proposal.active.canReview)
  #expect(edit.proposal.active.issues.filter(\.blocking).count == 1)
  #expect(edit.proposal.active.path.suffix(2) == [b, c])
  let repaired = try edit.applying(to: book, areas: areas, board: board)
  let all = try Suggestion(repaired, .whole, areas: areas, board: board)
  #expect(all.proposal.active.canReview)
  #expect(all.proposal.active.path.filter { [a, b, c].contains($0) } == [a, b, c])
  #expect(all.deltaNM > 0)
  var restored = repaired
  restored.undo()
  #expect(restored.path == book.path)
  #expect(throws: PlotError.stale) { try edit.applying(to: restored, areas: areas, board: board) }
  #expect(throws: PlotError.stale) { try edit.applying(to: book, areas: [], board: board) }
  var noticeBoard = board
  let closure = Notice(
    authority: "Port", series: "Local", identifier: "1", issued: board.now,
    start: board.now.addingTimeInterval(5000), end: nil, kind: .closure, title: "Closed",
    wording: "", scope: "", credit: "Test", shapes: [.point(b)], retainUntil: nil)
  noticeBoard.incidents[closure.id] = closure
  #expect(throws: PlotError.stale) { try edit.applying(to: book, areas: areas, board: noticeBoard) }
  #expect(throws: SuggestionFailure.self) {
    try Suggestion(book, .whole, areas: areas, board: noticeBoard)
  }
  #expect(book.path == [a, b, c])
}

private struct Offline: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Search attempted transport")
    throw CoastError.offline
  }
}

@Test func suggestionReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let dir = env["SUGGEST_REPLAY"], let mode = env["REPLAY_MODE"] else { return }
  let root = URL(fileURLWithPath: dir)
  if mode == "seed" {
    try LocalStore(directory: root).promote(bay().chart, id: key, name: "Bay", pinned: false)
  }
  let queue = Downloads(directory: root, transport: Offline(), link: { .offline })
  try await queue.open()
  var book = await queue.personal
  let areas = await queue.areas
  let board = await queue.warnings()
  switch mode {
  case "seed":
    try book.start("Draft", points: [a, b, c])
    try await queue.savePersonal(book)
    _ = try Suggestion(book, .whole, areas: areas, board: board)
  case "local":
    #expect(book.path == [a, b, c])
    book = try await queue.use(try Suggestion(book, .leg(1), areas: areas, board: board))
    #expect(book.path.count > 3)
  case "undo":
    book.undo()
    #expect(book.path == [a, b, c])
    try await queue.savePersonal(book)
    book = try await queue.use(try Suggestion(book, .whole, areas: areas, board: board))
    let i = try #require(book.current?.generated(.out).min())
    var moved = book.path
    moved[i] = Point(moved[i].lon, moved[i].lat + (moved[i].lat > 40.1 ? 0.001 : -0.001))
    try book.change(moved)
    try await queue.savePersonal(book)
  case "home":
    let required = book.path.enumerated().filter {
      !book.current!.generated(.out).contains($0.offset)
    }.map(\.element)
    #expect(required.count == 4)
    book = try await queue.use(try Suggestion(book, .whole, areas: areas, board: board))
    #expect(required.allSatisfy(book.path.contains))
    book = try await queue.use(try Suggestion(book, .newReturn, areas: areas, board: board))
    #expect(book.path.first == c && book.path.last == a)
  case "restart":
    #expect(book.direction == .home)
    #expect(book.current?.connected == true)
    book.undo()
    #expect(book.current?.path(.home).isEmpty == true)
    #expect(book.current?.path(.out).contains(b) == true)
  default: Issue.record("Unknown stage")
  }
}

@Test func suggestionWidthFields() throws {
  #expect(try PassageWidth(beamText: " ", extraText: "") == PassageWidth())
  #expect(try PassageWidth(beamText: "2,5", extraText: "0").radius == 1.25)
  for bad in ["NaN", "0", "infinity", "-1", "2..5", "2m"] {
    #expect(throws: PlotError.self) { try PassageWidth(beamText: bad, extraText: "") }
  }
}

@Test func suggestionCoastalReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let dir = env["SUGGEST_COAST"] else { return }
  let root = URL(fileURLWithPath: dir)
  if env["LIVE_LEG"] == "1" {
    var request = Snapshot()
    request.first = Point(12.5, 44)
    request.second = Point(12.6, 44.1)
    let traffic = CoastalTraffic()
    let chart = try await ChartEngine(directory: root, transport: traffic).download(request)
    print(
      Date(), "Rimini", Overview.credit, chart.revisions, await traffic.bytes, "bytes",
      await traffic.requests, "bounded ranges", chart.holes.count, "gaps", chart.messages)
    try LocalStore(directory: root).promote(chart, id: key, name: "Rimini", pinned: false)
    return
  }
  let queue = Downloads(directory: root, transport: Offline(), link: { .offline })
  try await queue.open()
  let areas = await queue.areas
  let chart = try #require(areas.first?.chart)
  let board = await queue.warnings()
  #expect(chart.holes.isEmpty)
  let structures = chart.features.filter { $0.kind == "pier" || $0.kind == "breakwater" }
  print(
    "Rimini reopened", chart.features.count, "features", structures.count, "piers or breakwaters")
  var book = Personal()
  try book.start("Offshore", points: [Point(12.575, 44.092), Point(12.594, 44.086)])
  try await queue.savePersonal(book)
  for request in [SuggestionRequest.whole, .newReturn] {
    let preview = try Suggestion(book, request, areas: areas, board: board)
    #expect(preview.proposal.active.canReview)
    book = try await queue.use(preview)
  }
  #expect(book.current?.connected == true)
  print("Both directions checked offline")
  // Cross the middle of mapped groyne 485581422 twice, with a stop inside.
  let outer = Point(12.561, 44.079)
  let inner = Point(12.561, 44.0775)
  let final = Point(12.5607, 44.079)
  try book.start("Groyne", points: [outer, inner, final])
  try book.setWidth(PassageWidth(beam: 2.5, extra: 1))
  try await queue.savePersonal(book)
  let fix = try Suggestion(book, .leg(1), areas: areas, board: board)
  #expect(!fix.proposal.active.canReview)
  book = try await queue.use(fix)
  let reopened = Downloads(directory: root, transport: Offline(), link: { .offline })
  try await reopened.open()
  book = await reopened.personal
  book.undo()
  #expect(book.path == [outer, inner, final])
  let full = try Suggestion(book, .whole, areas: areas, board: board)
  #expect(full.generated.count >= 2)
  book = try full.applying(to: book, areas: areas, board: board)
  let i = try #require(full.generated.min())
  var changed = book.path
  changed[i] = Point(changed[i].lon, changed[i].lat + 0.00002)
  try book.change(changed)
  let rerouted = try Suggestion(book, .whole, areas: areas, board: board)
  #expect(rerouted.proposal.active.path.contains(changed[i]))
  book = try rerouted.applying(to: book, areas: areas, board: board)
  let home = try Suggestion(book, .newReturn, areas: areas, board: board)
  #expect(home.proposal.active.canReview)
  print("Groyne repair, cold undo, recalculate and return passed")
}

@Test func suggestionDamageAndFailedWrite() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try LocalStore(directory: root).promote(bay().chart, id: key, name: "Test", pinned: false)
  let queue = Downloads(directory: root, transport: Offline(), link: { .offline })
  try await queue.open()
  var book = Personal()
  try book.start("Draft", points: [a, b])
  try await queue.savePersonal(book)
  let preview = try Suggestion(
    book, .whole, areas: await queue.areas, board: await queue.warnings())
  let file = root.appendingPathComponent("personal")
  let before = try Data(contentsOf: file)
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
  defer {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
  }
  await #expect(throws: (any Error).self) { try await queue.use(preview) }
  #expect(try Data(contentsOf: file) == before)
  #expect(await queue.personal.path == [a, b])
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
  try Database(root).execute("UPDATE blocks SET data=x'00' WHERE id IN (SELECT current FROM areas)")
  await #expect(throws: PlotError.stale) { try await queue.use(preview) }
  #expect(try Data(contentsOf: file) == before)
}

@Test func suggestionRaceAndComparison() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try LocalStore(directory: root).promote(bay().chart, id: key, name: "Test", pinned: false)
  let queue = Downloads(directory: root, transport: Offline(), link: { .offline })
  try await queue.open()
  var book = Personal()
  try book.start("Late result", points: [a, b])
  try await queue.savePersonal(book)
  let saved = await queue.areas
  let board = await queue.warnings()
  let snapshot = book
  let worker = Task.detached { try Suggestion(snapshot, .whole, areas: saved, board: board) }
  try book.setWidth(PassageWidth(beam: 3, extra: nil))
  try await queue.savePersonal(book)
  let late = try await worker.value
  #expect(await !queue.currentSuggestion(late))
  await #expect(throws: PlotError.stale) { try await queue.use(late) }
  let home = try Suggestion(book, .newReturn, areas: saved, board: board)
  #expect(await queue.currentSuggestion(home))
  for level in StripPosition.allCases {
    for span in [0.005, 0.2, 5] {
      let projection = ChartProjection(
        center: a, span: span, width: 390, height: 844 * level.chartFraction)
      let x = projection.x(b)
      let y = projection.y(b)
      let repeatHome = try Suggestion(book, .newReturn, areas: saved, board: board)
      #expect(repeatHome.proposal.active.path == home.proposal.active.path)
      #expect(repeatHome.deltaNM == home.deltaNM)
      #expect(projection.x(home.line(suggested: true).active.path.first!) == x)
      #expect(projection.y(home.line(suggested: false).active.path.last!) == y)
    }
  }
  try await queue.remove(key)
  #expect(await !queue.currentSuggestion(home))
  #expect(await queue.personal.path == [a, b])
}
