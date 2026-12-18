import Foundation
import Testing

@testable import Coast

private let anchor = Date(timeIntervalSince1970: 1_800_000_000)
private let from = Point(14.05, 40.05)
private let bend = Point(14.06, 40.05)
private let east = Geodesic(from, bend)!
private let north = Geodesic(bend, Point(14.06, 40.06))!
private let start = east.point(at: east.meters - 250)
private let off = Point(start.lon, start.lat - 0.0012)

private final class Course {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let c: FreeTripCoordinator
  let area: SavedArea
  var ticket = 0

  init() throws {
    c = FreeTripCoordinator(storage: TripJournal(directory: directory))
    var chart = Snapshot()
    chart.area = Bounds(Point(14, 40), Point(14.2, 40.1))
    chart.downloaded = anchor
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(14, 39), Point(14, 41)]])
    ]
    area = SavedArea(id: UUID(), name: "Sea", chart: chart)
    _ = send(.navigation(Personal(), [area], WarningBoard()), 0)
    ticket = send(.start(.precise), 0).ticket
    _ = feed(0, start)
    let route = try #require(FollowRoute(path: [start, bend, north.end])?.speed(9, zone: "UTC"))
    let offer = try #require(send(.reviewBoat(route), 0).offer)
    let live = send(.acceptFollow(offer.id, [], false), 0)
    try #require(live.helm?.remainingNM != nil)
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  func send(_ input: TripInput, _ time: Double) -> TripView {
    c.send(input, at: anchor + time)
  }

  func feed(_ time: Double, _ point: Point) -> TripView {
    send(.fix(ticket, TripFix(point: point, time: anchor + time, error: 5)), time)
  }
}

@Test func testDeviationTurnDuringClear() throws {
  let course = try Course()
  #expect(course.feed(4, off).helm?.remainingNM == nil)
  #expect(course.feed(8, start).helm?.remainingNM != nil)
  _ = course.feed(12, off)
  #expect(course.feed(21.99, off).active?.offCourse == false)
  #expect(course.feed(22, off).active?.offCourse == true)
  #expect(course.feed(28, east.point(at: east.meters - 90)).helm?.remainingNM == nil)
  _ = course.feed(31, east.point(at: east.meters - 35))
  _ = course.feed(34, north.point(at: 20))
  let turn = course.feed(37, north.point(at: 50))
  #expect(turn.active?.guidance?.leg == 1)
  #expect(turn.active?.offCourse == true && turn.helm?.remainingNM == nil)
  let clear = course.feed(38, north.point(at: 65))
  #expect(clear.active?.offCourse == false && clear.helm?.remainingNM != nil)
}

@Test func testDeviationGaps() throws {
  let course = try Course()
  _ = course.feed(4, off)
  #expect(course.send(.tick, 14).active?.offCourse == false)
  _ = course.send(.tick, 15)
  #expect(course.feed(16, off).active?.segments.count == 2)
  #expect(!course.feed(17, off).canDetour)
  let ready = course.feed(18, off)
  #expect(ready.canDetour && ready.guidanceHold != nil && ready.active?.offCourse == false)
  #expect(course.feed(28, off).active?.offCourse == true)
  _ = course.feed(32, start)
  _ = course.send(.navigation(Personal(), [], WarningBoard()), 34)
  #expect(!course.feed(36, start).canDetour)
  _ = course.send(.navigation(Personal(), [course.area], WarningBoard()), 37)
  _ = course.feed(38, start)
  _ = course.feed(40, start)
  let restored = course.feed(42, start)
  #expect(restored.active?.offCourse == true && restored.active?.segments.count == 2)
  _ = course.send(.suspend, 44)
  course.ticket = course.send(.foreground(.precise), 55).ticket
  for second in [56.0, 57, 58] { _ = course.feed(second, start) }
  let resumed = course.send(.resume(.precise), 59)
  #expect(resumed.active?.offCourse == true)
  course.ticket = resumed.ticket
  #expect(course.feed(60, start).active?.offCourse == true)
  _ = course.send(.mark, 61)
  #expect(course.feed(70, start).active?.offCourse == true)
  _ = course.send(.leave, 71)
  #expect(course.feed(72, start).active?.offCourse == true)
  #expect(course.feed(82, start).active?.offCourse == false)
}

@Test func testDeviationWidthAndEpisodes() throws {
  let course = try Course()
  _ = course.feed(4, off)
  _ = course.send(.deviationNM(0.04), 10)
  #expect(!course.feed(14, off).deviationAlarm)
  #expect(!course.feed(23.99, off).deviationAlarm)
  #expect(course.feed(24, off).deviationAlarm)
  #expect(!course.feed(24, off).deviationAlarm)
  #expect(!course.send(.tick, 25).deviationAlarm)
  _ = course.send(.deviationNM(0.003), 26)
  let masked = course.feed(28, start)
  #expect(masked.recoveryMasked && masked.active?.deviationNM == 0.003)
  #expect(course.feed(38, start).active?.offCourse == true)
  #expect(course.send(.deviationNM(0.1), 39).active?.offCourse == true)
  #expect(course.feed(40, start).active?.offCourse == true)
  #expect(course.feed(50, start).active?.offCourse == false)
  _ = course.send(.deviationNM(0.05), 51)
  _ = course.feed(54, off)
  #expect(course.feed(64, off).deviationAlarm)
  _ = course.feed(68, start)
  _ = course.feed(78, start)
  _ = course.send(.muteDeviation(true), 79)
  _ = course.feed(82, off)
  let quiet = course.feed(92, off)
  #expect(!quiet.deviationAlarm && quiet.active?.offCourse == true && quiet.canDetour)
}

@Test func testDeviationFiniteEndpoint() throws {
  let course = try Course()
  let p = east.point(at: east.meters - 370)
  let first = course.feed(4, p)
  #expect(first.helm?.deviation.contains("Before start") == true)
  #expect(first.helm?.deviation.contains("Side uncertain") == true)
  #expect(abs((first.displacement ?? 0) - 120) < 0.001)
  #expect(course.feed(14, p).deviationAlarm)
  _ = course.feed(19, start)
  _ = course.feed(29, start)
  _ = course.feed(34, east.point(at: east.meters - 90))
  _ = course.feed(36, east.point(at: east.meters - 35))
  _ = course.feed(39, north.point(at: 20))
  _ = course.feed(42, north.point(at: 50))
  _ = course.feed(52, north.point(at: 500))
  _ = course.feed(62, north.point(at: 980))
  let after = north.point(at: north.meters + 120)
  let passed = course.feed(70, after)
  #expect(passed.helm?.eta == "Passed" && passed.helm?.range != "—")
  let episode = course.feed(80, after)
  #expect(episode.deviationAlarm && episode.active?.guidance?.leg == 1)
  #expect(episode.helm?.deviation.contains("Beyond end") == true)
  #expect(episode.status == .recording)
}

@Test func testDeviationClosureAllowsReplanning() throws {
  let course = try Course()
  var chart = course.area.chart
  chart.features.append(
    Feature(
      id: "pier", kind: "pier",
      paths: [[Point(14.059, 40.04), Point(14.059, 40.06)]]))
  let closed = SavedArea(id: course.area.id, name: "Closed", chart: chart)
  let blocked = course.send(.navigation(Personal(), [closed], WarningBoard()), 1)
  #expect(blocked.guidanceHold != nil && blocked.canDetour)
  _ = course.feed(4, off)
  let still = course.feed(14, off)
  #expect(still.deviationAlarm && still.guidanceHold == blocked.guidanceHold)
  _ = course.feed(18, start)
  let clear = course.feed(28, start)
  #expect(clear.active?.offCourse == false && clear.guidanceHold == blocked.guidanceHold)
  #expect(clear.helm?.remainingNM == nil)
}
