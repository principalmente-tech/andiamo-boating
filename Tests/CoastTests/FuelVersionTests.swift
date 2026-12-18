import Foundation
import Testing

@testable import Coast

@MainActor @Test func fuelVersionIsolation() async throws {
  let scene = try RefreshExercise()
  let areas = [scene.second]
  let panel = try DeparturePanel(scene.book, areas: areas, board: scene.board)
  await panel.wait()
  panel.fuel = FuelInputs(rate: "24", reserve: "40", price: "2", currency: "EUR")
  let save = try panel.fuelCorrection()
  let next = try save.applying(to: scene.book, areas: areas, board: scene.board)
  let history = try #require(next.current?.revisions)
  #expect(history.count == 2)
  #expect(history.first?.estimate?.total.litres == nil)
  #expect(abs((history.last?.estimate?.total.litres ?? 0) - 96) < 0.001)
  #expect(history.last?.archive?.series == history.first?.archive?.series)
  #expect(throws: PlotError.stale) { try save.applying(to: next, areas: areas, board: scene.board) }
  panel.adopt(next)
  await panel.wait()
  panel.speed = "9"
  panel.fuel.rate = "12"
  await panel.wait()
  #expect(!panel.canCorrectFuel)
  let draft = try #require(panel.current).applying(to: next, areas: areas, board: scene.board)
  let reopened = try DeparturePanel(draft, areas: areas, board: scene.board)
  await reopened.wait()
  #expect(reopened.speed == "9.0" && reopened.fuel.rate == "12")
  reopened.fuel.rate = "13"
  reopened.switchToSelected(true)
  await reopened.wait()
  #expect(reopened.fuel.rate == "24")
  reopened.fuel.reserve = "0"
  let correction = try reopened.fuelCorrection()
  var corrected = try correction.applying(to: draft, areas: areas, board: scene.board)
  #expect(PassageVersion(corrected.current!).boat.fuel.rate == "12")
  reopened.switchToSelected(false)
  await reopened.wait()
  #expect(reopened.fuel.rate == "13")
  corrected.undo()
  #expect(PassageVersion(corrected.current!).boat.fuel.reserve == "0")
}

@MainActor @Test func fuelDetourAndHistory() async throws {
  let scene = try RefreshExercise()
  let panel = try DeparturePanel(scene.book, areas: [scene.first], board: scene.board)
  await panel.wait()
  panel.rate = "24"
  panel.search(.out)
  await panel.wait()
  try #require(panel.showingDetour)
  #expect(panel.current?.version.boat.fuel.rate == "24")
  panel.rate = "36"
  panel.speed = "3"
  await panel.wait()
  panel.showSuggestion(false)
  await panel.wait()
  #expect(panel.rate == "24" && panel.timing.knots == scene.book.current?.selectedTime?.knots)
  panel.showSuggestion(true)
  await panel.wait()
  #expect(panel.rate == "36" && panel.speed == "3")
  panel.cancelSearch()
  await panel.wait()
  #expect(panel.rate == "24" && !panel.showingDetour)
  panel.switchToHistory(scene.book.current!.revisions[0])
  await panel.wait()
  #expect(panel.rate.isEmpty)
  panel.rate = "42"
  panel.switchToSelected(true)
  await panel.wait()
  #expect(panel.rate == "24")
  panel.switchToHistory(scene.book.current!.revisions[0])
  await panel.wait()
  #expect(panel.rate == "42" && !panel.canCorrectFuel)
}

@MainActor @Test func fuelCommitGuards() async throws {
  let scene = try RefreshExercise()
  let areas = [scene.second]
  let panel = try DeparturePanel(scene.book, areas: areas, board: scene.board)
  await panel.wait()
  panel.rate = "23"
  let offer = try panel.fuelCorrection()
  panel.rate = "25"
  #expect(!panel.stillMatches(offer))
  let latest = try panel.comparisonSave().applying(to: scene.book, areas: areas, board: scene.board)
  #expect(latest.current?.revisions.last?.estimate?.inputs.rate == "25")
  #expect(
    latest.current?.revisions.last?.archive?.series
      != scene.book.current?.revisions.last?.archive?.series)
  var pinned = scene.book
  pinned.plans[0].activeAreas.insert(scene.first.id)
  #expect(throws: PlotError.stale) {
    try offer.applying(to: pinned, areas: areas, board: scene.board)
  }
  var closed = scene.board
  let key = try #require(closed.incidents.keys.first)
  closed.incidents[key]?.start = closed.now
  #expect(throws: PlotError.stale) {
    try offer.applying(to: scene.book, areas: areas, board: closed)
  }
  panel.reload(areas, board: closed)
  await panel.wait()
  #expect(!panel.canCorrectFuel)
}

@Test func fuelSceneOrder() throws {
  #expect(StripPosition.collapsed.departureSections == [.conditions, .inspect])
  for position in [StripPosition.inspection, .list] {
    #expect(position.departureSections == [.conditions, .fuel, .details, .actions])
  }
  for minute in [0, 30] {
    let scene = try DepartureExercise(minute: minute, fuel: true)
    let result = try PassageResult(scene.book, areas: [scene.area], board: scene.board)
    let row = try #require(result.preview)
    #expect(row.estimate.blocked == (minute == 30))
    #expect(row.estimate.rows.map(\.title) == ["Outward", "Return", "Round trip"])
    #expect(
      row.estimate.rows.allSatisfy { $0.spoken.hasPrefix($0.title) && $0.spoken.contains("litres") }
    )
    #expect(scene.book.boats.count == 2)
    #expect(row.version.boat.inheritedRate)
    #expect(row.estimate.headline.contains("bring") == (minute == 0))
  }
}

@Test func fuelManualReturnUndo() throws {
  let home = Point(0, 0)
  let stop = Point(18 * 1852 / 6_378_137.0 * 180 / .pi, 0)
  var book = Personal()
  try book.start("Crossing", points: [home, stop])
  try book.addReturn(reverse: true)
  let timing = TripTiming(homeZone: nil, departure: nil, knots: 9, stay: 10800)
  var version = PassageVersion(book.current!)
  version.width = try PassageWidth(beam: 3, extra: 1)
  version.boat.profile = BoatProfile(beam: 3, speed: 9, rate: 24, engineCount: 2)
  version.boat.fuel = FuelInputs(rate: "24", reserve: "40", price: "2", currency: "EUR")
  let board = WarningBoard()
  let preview = try DeparturePreview(
    book, version: version, timing: timing, areas: [], board: board)
  book = try preview.applying(to: book, areas: [], board: board)
  func estimate(_ state: Personal) -> FuelEstimate {
    let trip = state.current!
    return FuelEstimate(trip.schedule, inputs: PassageVersion(trip).boat.fuel)
  }
  let before = estimate(book)
  var changed = book
  try changed.change([stop, Point(stop.lon * 1.25, 0), home])
  #expect(estimate(book) == before)
  #expect(abs((estimate(changed).bring ?? 0) - 160) < 1e-7)
  #expect(abs((estimate(changed).total.cost ?? 0) - 240) < 1e-7)
  changed.undo()
  #expect(estimate(changed) == before)
  try changed.setWidth(version.width, beamEdited: true)
  #expect(!PassageVersion(changed.current!).boat.inheritedBeam)
  changed.undo()
  #expect(PassageVersion(changed.current!).boat.inheritedBeam)
}
