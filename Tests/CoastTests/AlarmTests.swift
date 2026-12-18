import Foundation
import Testing

@testable import Coast

@Test func alarmGroupingAndContactReentry() {
  var watch = AlarmWatch()
  let now = Date(timeIntervalSince1970: 10000)
  let rock = TripAlarm(id: "r", category: .hazard, title: "Rock", material: "r", contact: true)
  let wind = TripAlarm(id: "w", category: .weather, title: "Storm", material: "w", leg: 2)
  let closed = TripAlarm(
    id: "c", category: .navigation, title: "Closed", material: "c", leg: 1, blocking: true)
  func send(_ facts: [TripAlarm], _ t: Double, mob: Bool = false) -> AlarmUpdate {
    watch.update(
      facts, leg: 1, now: now + t, observation: now + t, muted: [.hazard], mob: mob, complete: true)
  }
  let group = send([wind, closed, rock, wind], 0)
  #expect(group.live.map(\.id) == ["r", "c", "w"])
  #expect(group.cue == "Current leg · Closed · 1 more")
  #expect(send([wind, closed, rock], 1).cue == nil)
  let contact = TripAlarm(id: "w", category: .weather, title: "Storm", material: "w", contact: true)
  #expect(send([contact], 2, mob: true).cue == nil)
  #expect(send([contact], 3).cue == "At boat · Storm")
  _ = send([], 4)
  _ = send([], 13.99)
  #expect(send([contact], 14).cue == nil)
  _ = send([], 15)
  _ = send([], 20)
  _ = send([], 25)
  #expect(send([contact], 26).cue != nil)
}

@Test func alarmMutedClosureAndContinue() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: folder))
  let live = try c.helmExercise(hold: false)
  let now = live.now
  var board = WarningBoard()
  let notice = Notice(
    authority: "A", series: "X", identifier: "c", issued: now, start: now, end: now + 180,
    kind: .closure, title: "Fairway closed", wording: "No transit", scope: "Port",
    credit: "Training", shapes: [.line([Point(8.923, 44.405), Point(8.923, 44.407)])])
  board.incidents[notice.id] = notice
  _ = c.send(.muteAlarm(.navigation, true), at: now)
  let hold = c.send(.navigation(Personal(), [FreeTripCoordinator.detourArea], board), at: now)
  #expect(hold.alarms.first?.blocking == true && hold.alarmCue == nil)
  #expect(hold.helm?.remainingNM == nil && hold.canDetour)
  #expect(c.send(.muteAlarm(.navigation, false), at: now).alarmCue == nil)
  #expect(!c.send(.continueLeg, at: now).canContinueLeg)
  let released = c.send(
    .navigation(Personal(), [FreeTripCoordinator.detourArea], WarningBoard()), at: now + 1)
  #expect(released.canContinueLeg && released.alarms.isEmpty && released.guidanceHold != nil)
  let accepted = c.send(.continueLeg, at: now + 2)
  #expect(accepted.guidanceHold == nil && !accepted.canContinueLeg)
  #expect(accepted.active?.id == live.active?.id && accepted.status == .recording)
  #expect(accepted.active?.alarmEvents.first?.muted == true)
}

@Test func alarmOfflineReplay() throws {
  let env = ProcessInfo.processInfo.environment
  let folder =
    env["ALARM_REPLAY"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { if env["ALARM_REPLAY"] == nil { try? FileManager.default.removeItem(at: folder) } }
  let journal = TripJournal(directory: folder)
  let epoch = Date(timeIntervalSince1970: 1_800_000_000)
  let boat = Point(14.123456, 40)
  for mode in env["REPLAY_MODE"].map({ [$0] }) ?? ["start", "return", "delete"] {
    let c = FreeTripCoordinator(storage: journal)
    func send(_ input: TripInput, _ t: Double) -> TripView { c.send(input, at: epoch + t) }
    func fix(_ ticket: Int, _ t: Double) -> TripView {
      send(.fix(ticket, TripFix(point: boat, time: epoch + t, error: 3)), t)
    }
    var notice = Notice(
      authority: "Test", series: "Test", identifier: "private123", issued: epoch, start: epoch,
      end: epoch + 3600, kind: .marine, title: "Marine storm", wording: "No bulletin copies",
      scope: "Offshore", credit: "Test only", shapes: [.point(boat)])
    func inject(_ t: Double) -> TripView {
      var board = WarningBoard()
      board.incidents[notice.id] = notice
      return send(.navigation(Personal(), [], board), t)
    }
    if mode == "start" {
      #expect(inject(0).alarms.isEmpty)
      let start = send(.start(.precise), 0)
      #expect(start.alarms.isEmpty)
      let active = fix(start.ticket, 1)
      #expect(active.alarmCue == "At boat · Marine storm")
      #expect(send(.mark, 2).alarmCue == nil)
      #expect(send(.tick, 12).alarms.first?.category == .loss)
      #expect(fix(start.ticket, 13).alarmCue == nil)
      _ = send(.suspend, 14)
    } else if mode == "return" {
      let opened = send(.foreground(.precise), 60)
      #expect(opened.interrupted && opened.alarmCue == nil)
      _ = inject(60)
      #expect(fix(opened.ticket, 61).alarmCue == nil)
      notice.issued = epoch + 61
      notice.wording = "No    bulletin copies"
      #expect(inject(61).alarmCue == nil)
      let live = send(.resume(.precise), 62)
      #expect(live.alarmCue == nil && live.alarms.count == 1)
      notice.wording = "Seek shelter immediately"
      #expect(inject(63).alarmCue != nil)
      #expect(inject(64).alarmCue == nil)
      _ = send(.leave, 65)
      _ = send(.proposeFinish, 66)
      let closed = send(.confirm, 67)
      #expect(closed.history.first?.alarmEvents.count == 4)
      for row in try journal.readTrips().values.flatMap({ $0 }) {
        let text = String(decoding: row, as: UTF8.self)
        #expect(
          !text.contains("private123") && !text.contains("bulletin copies")
            && !text.contains("Seek shelter"))
      }
    } else {
      let closed = try #require(send(.foreground(.precise), 75).history.first)
      #expect(closed.alarmEvents.last?.change == "Changed")
      _ = send(.proposeDelete(closed.id), 76)
      #expect(send(.confirm, 77).history.isEmpty)
      #expect(try journal.readTrips().isEmpty)
    }
  }
}

@Test func alarmRecoveryWhileClosed() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let active = try c.helmExercise(hold: false)
  let now = active.now
  var board = WarningBoard()
  let gate = Notice(
    authority: "Test", series: "Test", identifier: "gate", issued: now, start: now, end: now + 3600,
    kind: .closure, title: "Closed", wording: "Closed", scope: "Port", credit: "Exercise",
    shapes: [.line([Point(8.923, 44.405), Point(8.923, 44.407)])])
  board.incidents[gate.id] = gate
  _ = c.send(.navigation(Personal(), [FreeTripCoordinator.detourArea], board), at: now)
  let lost = c.send(.tick, at: now + 11)
  #expect(lost.alarms.count == 2 && lost.alarmCue?.contains("GPS") == true)
  var next = lost
  for t in [12.0, 13, 14] {
    next = c.send(
      .fix(active.ticket, TripFix(point: Point(8.9223, 44.406), time: now + t, error: 3)),
      at: now + t)
    #expect(next.canDetour == (t == 14))
  }
  #expect(next.guidanceHold != nil && next.alarmCue == nil)
}

@Test func alarmClassControlsAndMaterialChanges() {
  let date = Date(timeIntervalSince1970: 1_800_000_000)
  for category in AlarmClass.allCases {
    var monitor = AlarmWatch()
    let item = TripAlarm(id: "a", category: category, title: "Exercise", material: "first")
    func report(_ facts: [TripAlarm], muted: Set<AlarmClass> = [], mob: Bool = false) -> AlarmUpdate
    {
      monitor.update(
        facts, leg: 1, now: date, observation: date, muted: muted, mob: mob, complete: true)
    }
    let quiet = report([item], muted: [category])
    #expect(quiet.live.count == 1 && quiet.cue == nil)
    #expect(report([item]).cue == nil)
    var closed = item
    closed.blocking = true
    #expect(report([closed], mob: true).cue == nil)
    #expect(report([closed]).cue != nil)
    #expect(report([closed]).cue == nil)
    _ = report([])
    _ = report([closed], mob: true)
    #expect(report([]).cue == nil)
    let enabled = report([item], muted: Set(AlarmClass.allCases).subtracting([category]))
    #expect(enabled.cue != nil)
  }
}

@Test func alarmStopAndContactMonitoring() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let active = try c.helmExercise(hold: false)
  let now = active.now
  _ = c.send(.mark, at: now)
  var board = WarningBoard()
  let ahead = Notice(
    authority: "Test", series: "Test", identifier: "line", issued: now, start: now, end: now + 3600,
    kind: .navigation, title: "Exercise", wording: "Avoid", scope: "Port", credit: "Exercise",
    shapes: [.line([Point(8.923, 44.405), Point(8.923, 44.407)])])
  board.incidents[ahead.id] = ahead
  func update() -> TripView {
    c.send(.navigation(Personal(), [FreeTripCoordinator.detourArea], board), at: now)
  }
  #expect(update().alarmCue == nil)
  var storm = ahead
  storm.identifier = "storm"
  storm.kind = .marine
  storm.shapes = [.point(try #require(active.currentBoat?.point))]
  board.incidents[storm.id] = storm
  #expect(update().alarmCue == "At boat · Exercise")
  let left = c.send(.leave, at: now)
  #expect(left.alarmCue == "Current leg · Exercise")
  _ = c.send(.stopFollowing, at: now)
  let free = c.send(.confirm, at: now)
  #expect(free.active?.guidance == nil && free.alarms.map(\.id) == [storm.id])
  #expect(free.alarmCue == nil)
}

@Test func alarmPassedClosureDoesNotHold() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let active = try c.helmExercise(hold: false)
  let now = active.now
  var board = WarningBoard()
  let gate = Notice(
    authority: "Test", series: "Test", identifier: "gate", issued: now, start: now, end: now + 3600,
    kind: .closure, title: "Closed", wording: "Closed", scope: "Port", credit: "Exercise",
    shapes: [.line([Point(8.9221, 44.405), Point(8.9221, 44.407)])])
  board.incidents[gate.id] = gate
  let state = c.send(.navigation(Personal(), [FreeTripCoordinator.detourArea], board), at: now)
  #expect(state.alarms.isEmpty && state.guidanceHold == nil)
}

@Test func alarmHelmScenes() throws {
  for home in [false, true] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
    let view = try c.alarmExercise(home: home)
    #expect(view.active?.guidance?.route.direction == (home ? .home : .out))
    #expect(view.alarms.first?.contact == true)
    #expect(view.alarms.contains { $0.blocking && $0.leg == 1 })
    #expect(view.alarms.contains { $0.category == .weather && $0.leg == 2 })
    #expect(view.alarms.allSatisfy { $0.notice?.kind != .regional })
    #expect(view.guidanceHold != nil && view.status == .recording)
    for position in StripPosition.allCases {
      let p = ChartProjection(
        center: try #require(view.currentBoat?.point), span: 0.012, width: 390,
        height: 844 * position.chartFraction - 108)
      #expect(p.scalePoints > 0 && p.scaleNM > 0)
      let lead = try #require(view.alarms.first)
      #expect(lead.location(view.alarmLeg) == "At boat")
    }
  }
}

@Test func alarmRepeatCannotDowngradeBan() throws {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let closed = Notice(
    authority: "Test", series: "1", identifier: "A", issued: now, start: now, end: now + 100,
    kind: .closure, title: "Closed", wording: "No entry", scope: "Channel", credit: "Exercise",
    shapes: [.point(Point(10, 40))])
  var repeatIssue = closed
  repeatIssue.issued = now + 5
  repeatIssue.kind = .navigation
  var log = WarningLog()
  log.events = [repeatIssue, closed]
  let held = try #require(log.resolve(at: now + 6)[closed.id])
  #expect(held.kind == .closure && held.review)
  var trusted = repeatIssue
  trusted.action = .cancel
  trusted.start = now + 9
  trusted.references = ["A"]
  trusted.identifier = "B"
  trusted.issued = now + 8
  log.events.append(trusted)
  #expect(log.resolve(at: now + 8)[closed.id]?.kind == .closure)
  #expect(log.resolve(at: now + 9)[closed.id]?.action == .cancel)
}

@Test func alarmInterruptedWithAccessDeniedIsQuiet() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let live = try c.helmExercise(hold: false)
  _ = c.send(.suspend, at: live.now + 1)
  let background = c.send(.foreground(.denied), at: live.now + 30)
  #expect(background.interrupted && background.alarmCue == nil)
  let changed = c.send(
    .navigation(
      Personal(), [FreeTripCoordinator.detourArea], FreeTripCoordinator.alarmBoard(home: false)),
    at: live.now + 30)
  #expect(changed.alarms.contains { $0.blocking })
  #expect(changed.alarmCue == nil)
}

@Test func alarmUncertainPassageDoesNotRearm() {
  var monitor = AlarmWatch()
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let alert = TripAlarm(
    id: "works", category: .navigation, title: "Diving", material: "A", leg: 1, start: now + 60,
    end: now + 300)
  var pending = alert
  pending.quiet = true
  func update(_ fact: TripAlarm, _ t: Double) -> AlarmUpdate {
    monitor.update(
      [fact], leg: 1, now: now + t, observation: fact.quiet ? nil : now + t, muted: [], mob: false,
      complete: !fact.quiet)
  }
  #expect(update(alert, 0).cue != nil)
  #expect(update(pending, 11).cue == nil)
  #expect(update(alert, 15).cue == nil)
}

@Test func alarmTrustedCancellationClearsJournalImmediately() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let c = FreeTripCoordinator(storage: TripJournal(directory: dir))
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let point = Point(10, 40)
  let first = Notice(
    authority: "Test", series: "1", identifier: "A", issued: now, start: now, end: now + 100,
    kind: .closure, title: "Closed", wording: "No entry", scope: "Channel", credit: "Exercise",
    shapes: [.point(point)])
  var cancel = first
  cancel.action = .cancel
  cancel.identifier = "B"
  cancel.issued = now + 1
  cancel.start = now + 3
  cancel.references = ["A"]
  var log = WarningLog()
  log.events = [first]
  let ticket = c.send(.start(.precise), at: now).ticket
  _ = c.send(.fix(ticket, TripFix(point: point, time: now, error: 2)), at: now)
  func publish(_ t: Double) -> TripView {
    c.send(.navigation(Personal(), [], log.board([:], windows: [:], now: now + t)), at: now + t)
  }
  #expect(publish(0).alarms.count == 1)
  log.events.append(cancel)
  let scheduled = publish(1)
  #expect(scheduled.alarms.count == 1 && scheduled.alarmCue == nil)
  let end = c.send(.tick, at: now + 3)
  #expect(end.alarms.isEmpty && end.alarmCue == nil)
  #expect(end.active?.alarmEvents.last?.change == "Cleared")
  #expect(end.active?.alarmEvents.count == 2)
}
