import Foundation
import Testing

@testable import Coast

private final class FaultJournal: TripStorage, @unchecked Sendable {
  var data: Data?
  var rows = [UUID: [Data]]()
  var trackFull = false, full = false, ambiguous = false
  var unreadableTrack = false
  func readTrips() throws -> [UUID: [Data]] {
    if unreadableTrack { throw CoastError.storage }
    return rows
  }
  func append(_ data: Data, to id: UUID, expectedCount: Int, finished: Bool) throws {
    if trackFull { throw CoastError.storage }
    rows[id, default: []].append(data)
  }
  func deleteTrip(_ id: UUID, expectedCount: Int) throws { rows[id] = nil }
  func readMOB() throws -> Data? { data }
  func saveMOB(_ value: Data, replacing: Data?) throws {
    guard !full, replacing == data else { throw CoastError.storage }
    data = value
    if ambiguous { throw CoastError.storage }
  }
}

struct MOBTests {
  private let db = FaultJournal()
  let zero = Date(timeIntervalSince1970: 1_800_000_000)
  func fix(_ t: Double, _ x: Double = 14, error: Double = 6) -> TripFix {
    TripFix(point: Point(x, 40), time: zero + t, error: error)
  }
  @Test func evidenceAndConfirmations() throws {
    let c = FreeTripCoordinator(storage: db)
    func send(_ input: TripInput, _ t: Double = 0) -> TripView { c.send(input, at: zero + t) }
    #expect(!send(.tick).canMOB)
    let start = send(.start(.precise))
    #expect(start.canMOB)
    _ = send(.fix(start.ticket, fix(0, error: 30)))
    _ = send(.mark)
    _ = send(.proposeFinish)
    _ = send(.fix(start.ticket, fix(0, 14.1)))
    _ = send(.fix(start.ticket, fix(1, 16)), 1)
    let a = UUID()
    let b = UUID()
    let first = send(.mob(a, "Europe/Rome"), 10)
    #expect(first.confirmation == nil && first.mobExpanded)
    #expect(first.selectedMOB?.fix == fix(0, error: 30))
    #expect(first.selectedMOB?.reliable == true)
    #expect(first.mobAnnouncement != nil)
    #expect(send(.tick, 10).mobAnnouncement == nil)
    _ = send(.proposeClear(a), 10)
    _ = send(.mob(b, "UTC"), 10)
    #expect(send(.confirmMOB(a), 10).openMarks.map(\.id) == [a, b])
    #expect(send(.proposeFinish, 10).confirmation == nil)
    let stale = send(.mob(UUID(), "UTC"), 10.01)
    #expect(stale.marks.last?.quality == "Last known")
    #expect(stale.selectedMOB?.id == a)
    #expect(stale.active?.openStop != nil)
    _ = send(.selectMOB(b), 11)
    _ = send(.proposeClear(b), 11)
    _ = send(.collapseMOB, 11)
    #expect(send(.confirmMOB(b), 11).openMarks.count == 3)
    _ = send(.openMOB, 11)
    _ = send(.proposeClear(b), 11)
    db.full = true
    #expect(send(.confirmMOB(b), 11).selectedMOB?.id == b)
    db.full = false
    _ = send(.proposeClear(b), 12)
    #expect(send(.confirmMOB(b), 12).selectedMOB?.id == a)
    #expect(ReadingPriority.mob > ReadingPriority.leg)
  }

  @Test func retriesAcrossStartAndTrackPause() throws {
    let c = FreeTripCoordinator(storage: db)
    func send(_ input: TripInput, _ t: Double = 0) -> TripView { c.send(input, at: zero + t) }
    let start = send(.start(.precise))
    db.full = true
    let a = UUID()
    let b = UUID()
    let failed = send(.mob(a, "UTC"))
    #expect(!failed.mobExpanded && failed.marks.isEmpty && failed.unsavedMOB.count == 1)
    let home = send(.fix(start.ticket, fix(1)), 1)
    #expect(home.active?.id == failed.unsavedMOB.first?.owner)
    #expect(send(.proposeFinish, 1).confirmation == nil)
    db.trackFull = true
    _ = send(.fix(start.ticket, fix(2, 14.0001)), 2)
    #expect(send(.mob(b, "UTC"), 2).unsavedMOB.count == 2)
    db.full = false
    db.ambiguous = true
    let retry = send(.retryMOB, 3)
    #expect(retry.marks.map(\.id) == [a, b])
    #expect(retry.marks.first?.fix == nil && retry.marks.last?.fix == fix(2, 14.0001))
    #expect(retry.status == .paused && retry.active?.last == fix(1))
    #expect(send(.retryMOB, 4).marks.count == 2)
    _ = send(.suspend, 5)
    #expect(send(.mob(UUID(), "UTC"), 5).marks.count == 2)
    let check = send(.foreground(.precise), 30)
    _ = send(.fix(check.ticket, fix(30)), 30)
    let paused = send(.mob(UUID(), "UTC"), 30)
    #expect(paused.interrupted && paused.marks.last?.fix == fix(30))
    #expect(paused.active?.segments.count == 1)
  }
}

extension MOBTests {
  @Test func abandonedAttemptAndAutomaticRetry() throws {
    let c = FreeTripCoordinator(storage: db)
    func send(_ input: TripInput, _ t: Double = 0) -> TripView { c.send(input, at: zero + t) }
    let start = send(.start(.precise))
    db.full = true
    let first = send(.mob(UUID(), "UTC"))
    _ = send(.cancel)
    db.full = false
    #expect(send(.tick, 4).marks.isEmpty)
    #expect(send(.tick, 5).marks == first.unsavedMOB)
    let again = send(.mob(UUID(), "UTC"), 6)
    #expect(!again.listening && again.marks.first?.owner == again.marks.last?.owner)
    let fresh = send(.start(.precise), 7)
    #expect(send(.fix(start.ticket, fix(7)), 7).active == nil)
    _ = send(.mob(UUID(), "UTC"), 7)
    db.trackFull = true
    let failed = send(.fix(fresh.ticket, fix(8)), 8)
    #expect(failed.active == nil && failed.neverStarted)
    #expect(failed.marks.last?.owner != failed.marks.first?.owner)
    #expect(send(.mob(UUID(), "UTC"), 9).marks.last?.fix == nil)
  }

  @Test func boundaryAndPrecision() {
    let c = FreeTripCoordinator(storage: db)
    let s = c.send(.start(.precise), at: zero)
    _ = c.send(.fix(s.ticket, fix(0)), at: zero)
    var chart = Snapshot()
    chart.area = .basin
    chart.features = [Feature(id: "quay", kind: "pier", paths: [[fix(0).point]])]
    _ = c.send(.evidence([chart]), at: zero)
    let stale = c.send(.mob(UUID(), "UTC"), at: zero)
    #expect(stale.selectedMOB?.quality == "Last known")
    _ = c.send(.evidence([]), at: zero)
    _ = c.send(.fix(s.ticket, fix(1)), at: zero + 1)
    _ = c.send(.permission(.reduced), at: zero + 1)
    let reduced = c.send(.mob(UUID(), "UTC"), at: zero + 1)
    #expect(reduced.marks.last?.fix == fix(1) && reduced.marks.last?.reliable == false)
  }

  @Test func identicalTrack() {
    func run(_ marks: Bool) -> FreeTrip? {
      let c = FreeTripCoordinator(storage: FaultJournal())
      let s = c.send(.start(.precise), at: zero)
      for i in [0.0, 4, 8, 12, 40, 44] {
        _ = c.send(.fix(s.ticket, fix(i, 14 + i / 10000)), at: zero + i)
        if marks { _ = c.send(.mob(UUID(), "UTC"), at: zero + i + 1) }
      }
      return c.send(.tick, at: zero + 45).active
    }
    let a = run(false)
    let b = run(true)
    #expect(a?.meters == b?.meters && a?.moving == b?.moving)
    #expect(a?.lastActivity == b?.lastActivity && a?.segments.count == b?.segments.count)
    #expect(a?.missing(at: zero + 45) == b?.missing(at: zero + 45))
  }
}

extension MOBTests {
  @Test func priorityOnReturnAndLostAccess() {
    let c = FreeTripCoordinator(storage: db)
    let ticket = c.send(.start(.precise), at: zero).ticket
    _ = c.send(.fix(ticket, fix(0)), at: zero)
    let id = UUID()
    let stale = c.send(.mob(id, "UTC"), at: zero + 11)
    #expect(stale.currentBoat == nil && stale.active?.openGap == nil)
    _ = c.send(.collapseMOB, at: zero + 12)
    _ = c.send(.suspend, at: zero + 13)
    _ = c.send(.check(false), at: zero + 14)
    let restored = c.send(.foreground(.precise), at: zero + 50)
    #expect(restored.mobExpanded && restored.interrupted && restored.listening)
    _ = c.send(.fix(restored.ticket, fix(50)), at: zero + 50)
    _ = c.send(.proposeClear(id), at: zero + 50)
    _ = c.send(.permission(.denied), at: zero + 51)
    #expect(c.send(.confirmMOB(id), at: zero + 52).selectedMOB?.id == id)
  }
}

extension MOBTests {
  @Test func incidentSurvivesUnavailableTrackHistory() {
    let c = FreeTripCoordinator(storage: db)
    _ = c.send(.start(.precise), at: zero)
    let id = UUID()
    _ = c.send(.mob(id, "UTC"), at: zero)
    db.unreadableTrack = true
    let cold = FreeTripCoordinator(storage: db)
    let visible = cold.send(.foreground(.denied), at: zero + 100)
    #expect(visible.status == .unavailable && visible.selectedMOB?.id == id)
    #expect(visible.mobExpanded && !visible.listening)
    db.unreadableTrack = false
    #expect(cold.send(.retry, at: zero + 101).selectedMOB?.id == id)
  }
}

extension MOBTests {
  @Test func newerCheckIsLastKnownAfterColdReturn() {
    let c = FreeTripCoordinator(storage: db)
    let ticket = c.send(.start(.precise), at: zero).ticket
    _ = c.send(.fix(ticket, fix(0)), at: zero)
    _ = c.send(.suspend, at: zero + 1)
    let check = c.send(.foreground(.precise), at: zero + 60)
    let boat = fix(60, 14.001)
    _ = c.send(.fix(check.ticket, boat), at: zero + 60)
    _ = c.send(.mob(UUID(), "UTC"), at: zero + 60)
    let cold = FreeTripCoordinator(storage: db)
    _ = cold.send(.foreground(.precise), at: zero + 70)
    let next = cold.send(.mob(UUID(), "UTC"), at: zero + 70)
    #expect(next.marks.last?.fix == boat)
    #expect(next.marks.last?.quality == "Last known")
    #expect(next.currentBoat == nil && next.active?.last == fix(0))
  }
}
