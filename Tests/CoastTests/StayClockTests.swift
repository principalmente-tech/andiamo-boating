import Foundation
import Testing

@testable import Coast

private let four = Date(timeIntervalSince1970: 1_783_692_000)
private let start = Point(14.1, 40.05)
private let line = Geodesic(start, Point(15, 40.05))!
private let home = line.position(18 * 1852).point
private let middle = line.position(9 * 1852).point

private func comparison(
  _ now: Date, speed: Double? = 9, due: Date? = four + 14400, closure: Bool = true
) throws -> StayClock {
  var chart = Snapshot()
  chart.area = Bounds(Point(14, 40), Point(15, 41))
  chart.revisions = ["one", "two"]
  chart.downloaded = now
  chart.features = [
    Feature(id: "shore", kind: "coastline", paths: [[Point(14, 39), Point(14, 41)]])
  ]
  var board = WarningBoard()
  board.now = now
  if closure {
    board.mandatory = [
      Notice(
        authority: "Port", series: "Test", identifier: "mid", issued: four - 60, start: four + 4500,
        end: four + 18000, kind: .closure, title: "Channel shut", wording: "", scope: "",
        credit: "", shapes: [.line([Point(middle.lon, 40), Point(middle.lon, 41)])])
    ]
  }
  return try StayClock(
    path: [start, home],
    timing: TripTiming(
      homeZone: "Europe/Rome", departure: now, knots: speed, stay: 10800, deadline: due),
    planned: four, arrival: four - 10800 + 1500,
    areas: [SavedArea(id: UUID(), name: "Bay", chart: chart)], board: board, boat: TripBoat(),
    width: PassageWidth())
}

@Test func stayClockRollsBothCrossings() throws {
  let clock = try comparison(four)
  #expect(clock.adjusted?.departure == four + 1500)
  #expect(clock.planned?.departure == four)
  #expect(abs(try #require(clock.limit?.departure.timeIntervalSince(four)) - 7200) < 0.001)
  #expect(clock.now.blocked == false)
  #expect(clock.later.blocked && clock.limit?.blocked == true)
  #expect(clock.headline.contains("Stay 30 min"))
  #expect(abs(try #require(clock.now.margin) - 7200) < 0.001)
  #expect(abs(try #require(clock.later.margin) - 5400) < 0.001)
  let tick = try comparison(four + 720)
  #expect(tick.now.departure == four + 720 && tick.later.departure == four + 2520)
  #expect(try comparison(four + 901).now.blocked)
  #expect(try !comparison(four + 901, closure: false).now.blocked)
  #expect(try comparison(four, speed: nil).now.home == nil)
  #expect(try comparison(four, due: nil).later.home != nil)
  #expect(try comparison(four, due: nil).limit == nil)
  #expect(try comparison(four + 7201).now.margin.map(Schedule.marginText) == "<1 min late")
}
