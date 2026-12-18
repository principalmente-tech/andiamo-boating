import Foundation
import Testing

@testable import Coast

private let now = Date(timeIntervalSince1970: 1_700_000_000)
private let path = [Point(8, 40), Point(9, 40), Point(10, 40)]
private func area(
  _ adjustment: [ClearanceAdjustment] = [], revision: String = "a", depth: Double = 2,
  opening: Double = 4
) -> SavedArea {
  var chart = Snapshot()
  chart.area = Bounds(Point(7.9, 39), Point(10.1, 41))
  let patch = [
    Point(8.9, 39.99), Point(9.1, 39.99), Point(9.1, 40.01), Point(8.9, 40.01), Point(8.9, 39.99),
  ]
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(7.9, 39), Point(7.9, 41)]]),
    Feature(
      id: "sill", kind: "least_depth", paths: [patch], parts: [1],
      clearance: ClearanceRecord(
        kind: .depth, id: "sill", revision: "a", reference: "LAT", metres: depth, uncertainty: 0.3,
        adjustments: adjustment)),
    Feature(
      id: "span", kind: "opening", paths: [patch], parts: [1],
      clearance: ClearanceRecord(
        kind: .overhead, id: "span", revision: revision, reference: "LAT", metres: opening,
        uncertainty: 0,
        adjustments: adjustment.map {
          var x = $0
          x.constraint = "span"
          return x
        })),
  ]
  return SavedArea(id: UUID(), name: "Exercise", chart: chart)
}
private func boat(_ draft: Double = 0.8, margin: String = "0.4") -> TripBoat {
  var edit = BoatReview(boat: TripBoat(), speed: "", width: PassageWidth(), proposed: nil)
  edit.edit(.loadedDraft, String(draft))
  edit.edit(.keelMargin, margin)
  edit.edit(.airDraft, "3.2")
  edit.edit(.overheadMargin, "0.5")
  return edit.boat
}

@Test func clearanceReferenceAndTimedTurn() throws {
  let rise = ClearanceAdjustment(
    start: now, end: now + 50000, rise: 0.3, uncertainty: 0, revision: "r", reference: "LAT",
    constraint: "sill")
  let chart = area([rise])
  func check(_ time: Date?, _ vessel: TripBoat = boat()) throws -> LegCheck {
    try LegCheck(
      path: path, areas: [chart, chart], notices: [], now: now, departure: time, knots: 10,
      boat: vessel)
  }
  let base = try check(nil)
  #expect(base.encounters.count == 2)
  #expect(base.encounters.map(\.remaining).sorted() == [0.3, 0.5])
  #expect(base.issues.contains { $0.reason.contains("Depth unchecked") && $0.end.lon < 9 })
  let timed = try check(now)
  #expect(timed.conflicts.count == 1)
  #expect(timed.conflicts.first?.remaining == 0)
  #expect(timed.conflicts.first?.indices.count == 2)
  #expect(try check(nil, boat(1.7, margin: "")).conflicts.count == 1)
  #expect(try check(nil, boat(1.699999999, margin: "0")).conflicts.isEmpty)
  #expect(try check(nil, TripBoat()).encounters.isEmpty)
}

@Test func clearanceIndividualReviewAndReopen() throws {
  var book = Personal()
  try book.start("Turn", points: path)
  book.plans[0].work?.draftBoat = boat(1.5)
  let chart = area(opening: 3.4)
  func result(_ evidence: SavedArea) throws -> PassageResult {
    try PassageResult(book, areas: [evidence], board: WarningBoard())
  }
  let initial = try result(chart)
  #expect(initial.pendingEstimates.count == 2)
  #expect(throws: PlotError.self) { try book.approve(initial, current: initial) }
  for _ in 0..<2 {
    let current = try result(chart)
    try book.acknowledge(
      current, index: try #require(current.pendingEstimates.first), current: current)
  }
  book = try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(book))
  let ready = try result(chart)
  #expect(ready.pendingEstimates.isEmpty)
  let revised = try result(area(revision: "b", opening: 3.4))
  #expect(revised.pendingEstimates.count == 1)
  #expect(revised.changes.contains { $0.contains("revision") })
  #expect(throws: PlotError.self) { try book.approve(ready, current: revised) }
  try book.approve(ready, current: ready)
  #expect(try result(chart).reviewed)
  var change = BoatReview(book.plans[0], proposed: nil)
  change.edit(.loadedDraft, "1.50001")
  try book.applyBoat(change)
  #expect(try result(chart).pendingEstimates.count == 1)
  book.undo()
  #expect(try result(chart).pendingEstimates.isEmpty)
  try book.addReturn(reverse: true)
  #expect(try result(chart).pendingEstimates.count == 2)
}

@Test func clearanceDetourAndFallback() throws {
  var book = Personal()
  try book.start("Avoid", points: [path[0], path[2]])
  book.plans[0].work?.draftBoat = boat(1.6)
  let chart = area()
  let proposal = try Suggestion(book, .whole, areas: [chart], board: WarningBoard())
  #expect(!proposal.previous.active.conflicts.isEmpty)
  #expect(proposal.proposal.active.conflicts.isEmpty)
  #expect(proposal.deltaNM > 0)
  #expect(book.path.count == 2)
  try book.change(path)
  let unavoidable = try Suggestion(book, .whole, areas: [chart], board: WarningBoard())
  #expect(unavoidable.proposal.active.path == path)
  #expect(unavoidable.proposal.pendingEstimates.count == 1)
}

@Test func clearanceRenewalAndSaveGuards() throws {
  let exercise = try ClearanceExercise(.out)
  var book = exercise.book
  var board = exercise.board
  func result(_ area: SavedArea) throws -> PassageResult {
    try PassageResult(book, areas: [area], board: board)
  }
  for side in Course.allCases {
    book.openPassage(book.passageID, side)
    for _ in 0..<2 {
      let current = try result(exercise.area)
      let index = try #require(current.pendingEstimates.first)
      try book.acknowledge(current, index: index, current: current)
      #expect(throws: PlotError.self) {
        try book.acknowledge(current, index: index, current: current)
      }
    }
    let checked = try result(exercise.area)
    if side == .home {
      let closure = Notice(
        authority: "Training", series: "Test", identifier: "2", issued: board.now, start: board.now,
        end: nil, kind: .closure, title: "Closed", wording: "", scope: "", credit: "Exercise",
        shapes: [.point(book.path[1])])
      board.incidents[closure.id] = closure
      let blocked = try result(exercise.area)
      #expect(!blocked.active.canReview)
      #expect(throws: PlotError.self) { try book.approve(checked, current: blocked) }
      #expect(book.plans[0].revisions.isEmpty)
      board = exercise.board
    }
    try book.approve(checked, current: checked)
  }
  let saved = try result(exercise.area)
  #expect(saved.reviewed)
  var row = try #require(saved.preview)
  row.version.boat.fuel.rate = "25"
  row.version.boat.overrideRate()
  let correction = try ComparisonSave(
    trip: book.plans[0], row: row, areas: [exercise.area], board: board, landmark: nil,
    fuelOnly: true)
  var chart = exercise.area.chart
  chart.features.removeAll { $0.kind == "opening" }
  let changed = SavedArea(id: exercise.area.id, name: "Changed", chart: chart)
  let missing = try result(changed)
  #expect(!missing.reviewed && missing.renewal)
  #expect(missing.pendingEstimates.isEmpty)
  #expect(!missing.changes.isEmpty)
  #expect(throws: PlotError.self) {
    try correction.applying(to: book, areas: [changed], board: board)
  }
  try book.approve(missing, current: missing)
  #expect(
    book.plans[0].revisions.first?.savedEstimates(.home).contains {
      $0.clearance?.kind == .overhead
    } == true)
  #expect(try result(exercise.area).pendingEstimates.count == 1)
}

@Test func clearancePositiveMarginAndStableVisits() throws {
  var book = Personal()
  try book.start("Positive", points: path)
  try book.addReturn(reverse: true)
  book.plans[0].work?.draftBoat = boat()
  book.plans[0].work?.paired = true
  let water = area()
  func review() throws -> PassageResult {
    try PassageResult(book, areas: [water], board: WarningBoard())
  }
  for side in Course.allCases {
    book.openPassage(book.passageID, side)
    let check = try review()
    try book.approve(check, current: check)
  }
  var edit = BoatReview(book.plans[0], proposed: nil)
  edit.edit(.keelMargin, "0.42")
  try book.applyBoat(edit)
  let changed = try review()
  #expect(changed.confirmTime && changed.readyToReplace && !changed.changes.isEmpty)
  try book.approve(changed, current: changed)
  #expect(book.plans[0].revisions.count == 2)
  let adverse = ClearanceAdjustment(
    start: now, end: now + 50000, rise: 0.3, uncertainty: 0.000001, revision: "x", reference: "LAT",
    constraint: "sill")
  let affected = area([adverse])
  func check(_ points: [Point], _ clock: Date) throws -> LegCheck {
    try LegCheck(
      path: points, areas: [affected], notices: [], now: now, departure: clock, knots: 10,
      boat: boat())
  }
  let early = try check(path, now)
  let later = try check([Point(7.99, 40)] + path, now + 30)
  #expect(early.conflicts.first?.remaining == -0.000001)
  #expect(early.conflicts.map(\.key) == later.conflicts.map(\.key))
}
