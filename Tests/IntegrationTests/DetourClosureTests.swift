import Foundation
import Testing

@testable import Coast

@Test func testDetourClosureBeforeAcceptance() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let journal = TripJournal(directory: dir)
  let coordinator = FreeTripCoordinator(storage: journal)
  let active = try coordinator.helmExercise(hold: false)
  let trip = try #require(active.active)
  let section = try #require(trip.guidance)
  let anchor = try #require(DetourAnchor(trip))
  let areas = [FreeTripCoordinator.detourArea]
  let time = active.now
  func send(_ input: TripInput) -> TripView { coordinator.send(input, at: time) }
  func closure(_ name: String, _ shape: NoticeShape) -> Notice {
    Notice(
      authority: "Test port", series: "Training", identifier: name, issued: time,
      start: time, end: time + 86400, kind: .closure, title: name, wording: "Closed",
      scope: "", credit: "Fixture", shapes: [shape])
  }
  let gate = closure("Gate", .line([Point(8.9235, 44.4057), Point(8.9235, 44.4062)]))
  var board = WarningBoard().forDetour(at: time)
  board.incidents[gate.id] = gate
  _ = send(.muteAlarm(.navigation, true))
  let held = send(.navigation(Personal(), areas, board))
  #expect(held.guidanceHold != nil && held.canDetour)
  #expect(held.alarmCue == nil && held.alarms.contains { $0.id == gate.id })
  let preview = try section.route.replan(from: trip.last, areas: areas, board: board)
  let lines = preview.comparison(to: section)
  #expect(lines.contains { $0.contains("Proposed") && $0.contains("min") })
  #expect(lines.contains { $0.contains("Omit point") })
  let cancelled = try #require(send(.detour(anchor, preview.route)).offer)
  let original = send(.cancelFollow)
  #expect(original.active?.sections.count == 1 && original.guidanceHold != nil)
  #expect(send(.acceptFollow(cancelled.id, [], false)).active?.sections.count == 1)
  let stale = try #require(send(.detour(anchor, preview.route)).offer)
  let destination = try #require(section.route.path.last)
  let second = closure("Harbor", .point(destination))
  var updated = board
  updated.incidents[second.id] = second
  let changed = send(.navigation(Personal(), areas, updated))
  #expect(changed.offer?.outdated == true && changed.alarmCue == nil)
  let rejected = send(.acceptFollow(stale.id, [], false))
  #expect(rejected.active?.sections.count == 1 && rejected.guidanceHold != nil)
  _ = send(.cancelFollow)
  _ = send(.navigation(Personal(), areas, board))
  let ready = try #require(send(.detour(anchor, preview.route)).offer)
  let replaced = send(.acceptFollow(ready.id, [], false))
  #expect(replaced.active?.id == trip.id && replaced.active?.sections.count == 2)
  #expect(replaced.active?.sections.first?.route.path == section.route.path)
  #expect(replaced.active?.guidance?.route.path == preview.route.path)
  #expect(replaced.guidanceHold == nil && replaced.status == .recording)
}

@Test func testAlarmMutedGateBeforeTurnAndIndependentRelease() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: folder), muted: [.navigation])
  let now = Date(timeIntervalSince1970: 1_797_552_000)
  let area = FreeTripCoordinator.detourArea
  let a = Point(8.921, 44.406)
  let path = [a, Point(8.924, 44.406), Point(8.924, 44.404), Point(8.928, 44.404)]
  let route = try #require(FollowRoute(path: path))
  func send(_ input: TripInput, _ t: Double = 0) -> TripView { c.send(input, at: now + t) }
  _ = send(.navigation(Personal(), [area], WarningBoard()))
  let ticket = send(.start(.precise)).ticket
  func feed(_ t: Double, _ p: Point) -> TripView {
    send(.fix(ticket, TripFix(point: p, time: now + t, error: 2)), t)
  }
  _ = feed(0, a)
  let offer = try #require(send(.reviewBoat(route)).offer)
  let attached = send(.acceptFollow(offer.id, [], false))
  #expect(attached.active?.guidance != nil)
  var log = WarningLog()
  let bounds = try #require(area.chart.area)
  func post(_ name: String, _ shape: NoticeShape, _ expiry: Double) {
    let gate = Notice(
      authority: "Exercise", series: "Port", identifier: name, issued: now, start: now,
      end: now + expiry, kind: .closure, title: name, wording: "Closed", scope: "Exercise",
      credit: "Test", shapes: [shape])
    log.apply(
      Bulletin(notices: [gate]), family: .navigation, area: area.id, bounds: bounds, at: now)
  }
  func update(_ t: Double) -> TripView {
    send(
      .navigation(Personal(), [area], log.board([area.id: bounds], windows: [:], now: now + t)), t)
  }
  post("Later", .line([Point(8.926, 44.403), Point(8.926, 44.405)]), 90)
  let later = update(1)
  #expect(later.alarms.isEmpty && later.laterAlarms.count == 1 && later.guidanceHold == nil)
  let ambiguous = feed(6, Point(8.924, 44.4057))
  #expect(ambiguous.turnQuestion && ambiguous.canConfirmTurn)
  post("Next", .line([Point(8.923, 44.4046), Point(8.925, 44.4046)]), 10)
  let changed = update(7)
  #expect(!changed.canConfirmTurn && changed.alarms.count == 1 && changed.alarmCue == nil)
  #expect(send(.confirmTurn, 8).active?.guidance?.leg == 0)
  let ended = send(.tick, 10)
  #expect(ended.canConfirmTurn && ended.alarms.isEmpty && ended.alarmCue == nil)
  let onward = send(.confirmTurn, 11)
  #expect(onward.active?.guidance?.leg == 1 && onward.alarms.first?.title == "Later")
  #expect(onward.alarmCue == nil && onward.active?.id == attached.active?.id)
}

@Test func testAlarmStorageFailureAndMOB() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: folder))
  let live = try c.helmExercise(hold: false)
  let now = live.now
  func send(_ action: TripInput) -> TripView { c.send(action, at: now) }
  let mark = UUID()
  _ = send(.mob(mark, "UTC"))
  let db = try Database(folder.appendingPathComponent("trips"))
  try db.execute(
    "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
  let blocked = send(
    .navigation(
      Personal(), [FreeTripCoordinator.detourArea], FreeTripCoordinator.alarmBoard(home: false)))
  #expect(blocked.status == .paused && blocked.alarmCue == nil && blocked.guidanceHold != nil)
  #expect(blocked.selectedMOB?.id == mark && blocked.mobExpanded)
  try db.execute("DROP TRIGGER full")
  let retry = send(.retry)
  #expect(retry.alarmCue == nil && retry.active?.alarmEvents.count == 3)
  let collapse = send(.collapseMOB)
  #expect(collapse.alarmCue == "At boat · Drifting net · 2 more")
  #expect(send(.collapseMOB).alarmCue == nil)
}
