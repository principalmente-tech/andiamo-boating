import Foundation
import Testing

@testable import Coast

private let clock = Date(timeIntervalSince1970: 1_700_000_000)
private let start = clock + 3600
private let a = Point(11.1, 40.1)
private let b = Point(11.2, 40.1)
private let c = Point(11.3, 40.1)
private let speed = 3600.0 / 1852  // One metre per second

private func area(_ obstacles: [Feature] = []) -> SavedArea {
  var chart = Snapshot()
  chart.area = Bounds(Point(11, 40), Point(12, 41))
  chart.downloaded = clock
  chart.features =
    [Feature(id: "shore", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])] + obstacles
  return SavedArea(id: UUID(), name: "Bay", chart: chart)
}

private func closure(_ shape: NoticeShape, from: Double, until: Double) -> Notice {
  Notice(
    authority: "Port", series: "Local", identifier: "1", issued: clock, start: start + from,
    end: start + until, kind: .closure, title: "Channel closed", wording: "", scope: "",
    credit: "Port", shapes: [shape])
}

@Test func timedWaterRouterPrefixAndExpiry() throws {
  let line = NoticeShape.line([Point(11.25, 40.09), Point(11.25, 40.11)])
  let notice = closure(line, from: 12000, until: 15000)
  let saved = [area()]
  let width = try PassageWidth(beam: 2, extra: 1)
  func search(_ offset: Double, _ speed: Double?) throws -> [Point] {
    try WaterRouter(
      areas: saved, notices: [notice], now: clock, width: width, departure: start, knots: speed
    ).route(b, c, offsetMetres: offset)
  }
  let prefix = Geodesic(a, b)!.meters
  #expect(try search(0, speed) == [b, c])
  let timed = try search(prefix, speed)
  #expect(timed.count > 2)
  #expect(try search(prefix, speed) == timed)
  #expect(try search(15000, speed) == [b, c])
  #expect(try search(15000, nil).count > 2)
  #expect(try search(15000, 0).count > 2)
}

@Test func timedWaterRouterAlternativeArrivalAtRequiredPoint() throws {
  let before = Geodesic(a, b)!.meters
  let after = Geodesic(b, c)!.meters
  let notice = closure(.point(c), from: 0, until: before + after + 120)
  let pier = Feature(
    id: "pier", kind: "pier", paths: [[Point(11.15, 40.095), Point(11.15, 40.115)]])
  let saved = [area([pier])]
  let router = WaterRouter(
    areas: saved, notices: [notice], now: clock, width: PassageWidth(), departure: start,
    knots: speed)
  let path = try router.route(through: [a, b, c], offsetMetres: 0)
  #expect(path.suffix(2) == [b, c])
  #expect(path.contains { $0.lat > 40.1149 })
  #expect(
    try LegCheck(
      path: path, areas: saved, notices: [notice], now: clock, departure: start, knots: speed
    ).canReview)
}

private func book(stay: Double? = 3600) throws -> Personal {
  var result = Personal()
  try result.start("Local", points: [a, b, c])
  result.plans[0].work?.draftTime = TripTiming(
    homeZone: "Europe/Rome", departure: start, knots: speed, stay: stay, origin: a, stop: c)
  return result
}

private func board(from: Double, until: Double) -> WarningBoard {
  let line = NoticeShape.line([Point(11.25, 40.09), Point(11.25, 40.11)])
  let notice = closure(line, from: from, until: until)
  var result = WarningBoard()
  result.now = clock
  result.incidents[notice.id] = notice
  return result
}

@Test func timedSuggestionLocalRepairMovesLaterCrossing() throws {
  let draft = try book()
  let pier = Feature(
    id: "pier", kind: "pier", paths: [[Point(11.15, 40.09), Point(11.15, 40.115)]])
  let saved = [area([pier])]
  let evidence = board(from: 12900, until: 13400)
  let local = try Suggestion(draft, .leg(1), areas: saved, board: evidence)
  #expect(!local.previous.active.issues.contains { $0.blocking && $0.leg == 2 })
  #expect(
    local.proposal.active.issues.contains {
      $0.blocking && $0.leg == local.proposal.active.path.count - 1
    })
  let edited = try local.applying(to: draft, areas: saved, board: evidence)
  let final = try Suggestion(edited, .leg(edited.path.count - 1), areas: saved, board: evidence)
  #expect(final.proposal.active.canReview && final.generated.count > local.generated.count)
  let whole = try Suggestion(draft, .whole, areas: saved, board: evidence)
  #expect(whole.proposal.active.canReview)
  #expect(whole.proposal.active.path.filter { [a, b, c].contains($0) } == [a, b, c])
  #expect(draft.path == [a, b, c])
}

@Test func timedSuggestionReturnAndObsoleteTime() throws {
  let saved = [area()]
  let evidence = board(from: 24000, until: 26000)
  var draft = try book()
  let home = try Suggestion(draft, .newReturn, areas: saved, board: evidence)
  #expect(home.proposal.active.path.count > 2)
  draft.plans[0].work?.draftTime = try book(stay: 14400).current?.timing
  #expect(throws: PlotError.stale) { try home.applying(to: draft, areas: saved, board: evidence) }
  let later = try Suggestion(draft, .newReturn, areas: saved, board: evidence)
  #expect(later.proposal.active.path == [c, a])
  let back = try later.applying(to: draft, areas: saved, board: evidence)
  #expect(
    try Suggestion(back, .whole, areas: saved, board: evidence).proposal.active.path == [c, a])
  #expect(
    try Suggestion(book(stay: nil), .newReturn, areas: saved, board: evidence).proposal.active.path
      .count > 2)
}

@Test func timedSuggestionOutwardRepairShiftsReturnWithoutMovingLimit() throws {
  let pier = Feature(
    id: "pier", kind: "pier", paths: [[Point(11.15, 40.09), Point(11.15, 40.115)]])
  let saved = [area([pier])]
  let gate = Point(11.2, 40.15)
  var draft = Personal()
  try draft.start("Offshore", points: [a, c])
  try draft.addReturn(reverse: false)
  try draft.change([c, gate, a])
  let version = PassageVersion(try #require(draft.current))
  let timing = TripTiming(
    homeZone: "Europe/Rome", departure: start, knots: speed, stay: 3600, deadline: start + 55000,
    origin: a, stop: c)
  let contact = Geodesic(a, c)!.meters + 3600 + Geodesic(c, gate)!.meters
  let notice = closure(.point(gate), from: contact + 100, until: contact + 900)
  var evidence = WarningBoard()
  evidence.now = clock
  evidence.incidents[notice.id] = notice
  let original = try DeparturePreview(
    draft, version: version, timing: timing, areas: saved, board: evidence)
  #expect(!original.out.canReview && original.back.canReview)
  let preview = try DeparturePreview(
    draft, version: version, timing: timing, areas: saved, board: evidence, suggesting: .out)
  #expect(preview.out.canReview && !preview.back.canReview)
  #expect(preview.headline?.hasPrefix("Return blocked") == true)
  #expect(preview.schedule.limit == original.schedule.limit)
  #expect(preview.version.back == version.back)
  #expect(preview.timing == timing)
  #expect(throws: PlotError.stale) { try preview.applying(to: draft, areas: [], board: evidence) }
  var applied = try preview.applying(to: draft, areas: saved, board: evidence)
  #expect(applied.path == preview.version.out)
  #expect(applied.current?.timing == timing)
  applied.undo()
  #expect(applied.current?.path(.out) == version.out)
  #expect(applied.current?.path(.home) == version.back)
  #expect(applied.current?.timing == nil)
}
