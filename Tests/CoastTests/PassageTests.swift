import Foundation
import Testing

@testable import Coast

private let start = Point(11.1, 40.1)
private let stop = Point(11.2, 40.1)
private let changed = Point(11.3, 40.1)
private let water = Bounds(Point(11, 40), Point(12, 41))
private let shore = Feature(
  id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
private func maps(_ extras: [Feature] = [], _ edition: String = "1") -> [SavedArea] {
  var chart = Snapshot()
  chart.area = water
  chart.features = [shore] + extras
  chart.revisions = [edition]
  return [SavedArea(id: UUID(), name: "Bay", chart: chart)]
}

private func result(_ book: Personal, areas: [SavedArea] = maps()) throws -> PassageResult {
  try PassageResult(book, areas: areas, board: WarningBoard())
}

@Test func passageReviewAndPair() throws {
  var local = Personal()
  try local.start("Bay", points: [start, stop])
  let first = try result(local)
  #expect(first.active.canReview)
  try local.approve(first, current: first)
  #expect(local.current?.outbound == [start, stop])
  try local.addReturn(reverse: true)
  let second = try result(local)
  #expect(!second.reviewed)
  try local.approve(second, current: second)
  try local.change([changed, start], shared: .both)
  let inward = try result(local)
  try local.approve(inward, current: inward)
  #expect(local.current?.home == [stop, start])
  local = try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(local))
  local.openPassage(local.passageID, .out)
  let both = try result(local)
  #expect(both.readyToReplace)
  let blocked = try result(
    local, areas: maps([Feature(id: "wall", kind: "pier", paths: [[changed]])]))
  #expect(throws: PlotError.self) { try local.approve(both, current: blocked) }
  #expect(local.current?.outbound == [start, stop])
  try local.approve(both, current: both)
  #expect(local.current?.outbound == [start, changed])
  #expect(local.current?.home == [changed, start])
  #expect(!local.current!.canUndo(.out))
  #expect(try result(local, areas: maps([], "new")).reviewed)
  #expect(try !result(local, areas: []).reviewed)
  try local.change([start, stop, changed])
  #expect(throws: PlotError.self) { try local.approve(both, current: both) }
  local.undo()
  #expect(try result(local).reviewed)
}

@Test func passageIssueWalk() throws {
  var book = Personal()
  try book.start("West", points: [start, stop])
  let barriers = [11.12, 11.15].map { lon in
    Feature(id: String(lon), kind: "pier", paths: [[Point(lon, 40), Point(lon, 41)]])
  }
  let review = try result(book, areas: maps(barriers))
  let stops = review.active.issues.indices.filter { review.active.issues[$0].blocking }
  #expect(stops.count == 2)
  let i = try #require(stops.first)
  let j = try #require(review.step(from: i, by: 1))
  #expect(review.step(from: j, by: -1) == i)
  #expect(review.active.issues[i].leg == review.active.issues[j].leg)
  for level in StripPosition.allCases {
    let p = ChartProjection(
      center: start, span: 22, width: 390, height: 844 * level.chartFraction - 108)
    let frame = try #require(review.frame(i, in: p))
    #expect(!frame.viewport.contains(start))
    #expect(!frame.viewport.contains(stop))
    #expect(frame.viewport.contains(review.active.issues[i].start))
  }
}

private struct Denied: RangeTransport {
  func fetch(_ request: RangeQuery) async throws -> RangeReply {
    Issue.record("Unexpected transport during passage replay")
    throw CoastError.offline
  }
}

private struct OldRecords: Codable, Sendable {
  let plans: [Voyage]
  let waypoints: [Feature]
  let notes: [UUID: String]
  var recordings = [UUID: [Point]]()
  var incidents = [UUID: Data]()
}

@Test func passageReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let directory = env["PASSAGE_REPLAY"], let mode = env["REPLAY_MODE"] else { return }
  let root = URL(fileURLWithPath: directory)
  let queue = Downloads(directory: root, transport: Denied(), link: { .offline })
  let key = UUID(uuidString: "DADE00DA-FE00-4DA1-ACCE-000000000001")!
  let file = root.appendingPathComponent("personal")
  let store = LocalStore(directory: root)
  if mode == "legacy" {
    let legacy = OldRecords(
      plans: [Voyage(id: key, name: "Old", outbound: [start, stop], home: [])],
      waypoints: [Feature(id: "anchor", kind: "waypoint", name: "Λιμάνι", paths: [[start]])],
      notes: [key: "Note"])
    try RecordFile<OldRecords>(url: file).write(legacy)
    var chart = maps()[0].chart
    chart.downloaded = Date()
    chart.revisions = ["map", "shore"]
    try store.promote(chart, id: key, name: "Bay", pinned: false)
    try store.promote(chart, id: UUID(), name: "Overlap", pinned: false)
    return
  }
  try await queue.open()
  var book = await queue.personal
  let areas = await queue.areas
  #expect(book.notes[key] == "Note")
  #expect(book.plans.first?.id == key)
  #expect(book.waypoints.first?.id == "anchor")
  switch mode {
  case "convert":
    book.openPassage(key)
    #expect(try !result(book, areas: areas).reviewed)
    var ruler = Ruler()
    ruler.add(start)
    ruler.add(stop)
    try book.start("Rade", points: ruler.points)
    ruler.clear()
    var camera = Snapshot()
    camera.center = changed
    camera.span = 0.05
    try await queue.saveView(camera)
  case "edit":
    #expect(book.path == [start, stop])
    try book.change([start, changed])
    try book.mark(id: "anchor", name: "Άγκυρα", position: changed)
  case "undo":
    #expect(book.path == [start, changed])
    #expect(try await queue.view().center == changed)
    book.undo()
    #expect(book.path == [start, stop])
    try await queue.savePersonal(book)
    book = try await queue.approvePassage(result(book, areas: areas))
    try book.change([changed, start])
    book.discard()
    #expect(book.path == [start, stop])
    try book.addReturn(reverse: true)
    try await queue.savePersonal(book)
    book = try await queue.approvePassage(result(book, areas: areas))
    book.openPassage(book.passageID, .out)
    try book.change([start, changed], shared: .both)
    try await queue.savePersonal(book)
    book = try await queue.approvePassage(result(book, areas: areas))
    book.openPassage(book.passageID, .home)
    try await queue.remove(key)
    var chart = areas[0].chart
    chart.features.append(
      Feature(
        id: "limit", kind: "restriction", paths: [[Point(11.25, 40.08), Point(11.25, 40.12)]],
        tags: ["navigation": "no", "bearing:from": "240", "bearing:to": "300"]))
    let id = try #require(areas.first { $0.id != key }?.id)
    try store.promote(chart, id: id, name: "New", pinned: false)
  case "repair":
    #expect(book.direction == .home)
    #expect(book.current?.outbound == [start, stop])
    #expect(book.current?.home == [stop, start])
    #expect(try !result(book, areas: areas).active.canReview)
    try book.change([changed, Point(11.24, 40.2), start])
    let repaired = try result(book, areas: areas)
    #expect(repaired.readyToReplace)
    try await queue.savePersonal(book)
    book = try await queue.approvePassage(repaired)
    #expect(book.current?.outbound == [start, changed])
    #expect(book.current?.home.count == 3)
    try await queue.remove(areas[0].id)
  case "loss":
    #expect(areas.isEmpty)
    #expect(book.current?.home.count == 3)
    #expect(book.waypoints.first?.position == changed)
    #expect(try !result(book, areas: areas).reviewed)
    book.removePassage()
    #expect(book.waypoints.count == 1)
  default: Issue.record("Unknown replay step")
  }
  try await queue.savePersonal(book)
}

@Test func passageWriteFailure() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let queue = Downloads(directory: root, transport: Denied())
  try await queue.open()
  var book = Personal()
  try book.start("Old", points: [start, stop])
  try await queue.savePersonal(book)
  let url = root.appendingPathComponent("personal")
  let durable = try Data(contentsOf: url)
  try book.change([start, changed])
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
  defer {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
  }
  await #expect(throws: (any Error).self) { try await queue.savePersonal(book) }
  #expect(try Data(contentsOf: url) == durable)
  #expect(await queue.personal.path == [start, stop])
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
  try Data(durable.dropLast()).write(to: url)
  let reopen = Downloads(directory: root, transport: Denied())
  await #expect(throws: CoastError.self) { try await reopen.open() }
  await #expect(throws: CoastError.self) { try await reopen.savePersonal(Personal()) }
}

@Test func passageStaleAfterUndo() throws {
  var book = Personal()
  try book.start("Test", points: [start, stop])
  let pending = try result(book)
  try book.change([start, changed])
  book.undo()
  let fresh = try result(book)
  #expect(throws: PlotError.self) { try book.approve(pending, current: fresh) }
}

@Test func passageProtectedLayers() {
  let limit = Feature(
    id: "aid", kind: "beacon_special_purpose", paths: [[start]], tags: ["navigation": "no"])
  #expect(limit.visible(hiding: Set(ChartLayer.allCases)))
}

@Test func passageKeepsProvenanceWithoutCopyingNoticeText() throws {
  var book = Personal()
  try book.start("Local", points: [start, stop])
  var board = WarningBoard()
  let notice = Notice(
    authority: "Port", series: "Test", identifier: "n001", issued: board.now, start: board.now,
    end: nil, kind: .navigation, title: "Temporary notice text", wording: "", scope: "",
    credit: "Test", shapes: [.point(start)], retainUntil: nil)
  board.incidents[notice.id] = notice
  let check = try PassageResult(book, areas: maps([], "edition-12"), board: board)
  #expect(check.active.issues.contains { $0.reason.contains(notice.title) })
  try book.approve(check, current: check)
  let data = try JSONEncoder().encode(book)
  let saved = String(decoding: data, as: UTF8.self)
  #expect(!saved.contains(notice.title))
  #expect(saved.contains("edition-12"))
  let reopened = try JSONDecoder().decode(Personal.self, from: data)
  #expect(try PassageResult(reopened, areas: maps(), board: board).reviewed)
}
