import Foundation
import Testing

@testable import Coast

struct HazardSweepTests {
  private let now = Date(timeIntervalSince1970: 1_783_674_000)
  private let origin = Point(11, 40)
  private let turn = Point(11, 40.01)

  private func chart(_ features: [Feature]) -> [SavedArea] {
    var map = Snapshot()
    map.area = Bounds(Point(10, 39), Point(12, 41))
    map.downloaded = now
    map.features =
      features + [
        Feature(id: "shore", kind: "coastline", paths: [[Point(10, 39), Point(10, 41)]])
      ]
    return [SavedArea(id: UUID(), name: "Exercise", chart: map)]
  }

  private func trip(_ fix: TripFix, path: [Point] = []) throws -> FreeTrip {
    var trip = try FreeTrip(
      id: UUID(), first: TripEntry(saved: now, event: .begin(now, fix, "UTC")))
    if !path.isEmpty {
      let route = try #require(FollowRoute(path: path)?.speed(10, zone: "UTC"))
      var board = WarningBoard()
      board.now = now
      let check = try FollowCheck(route: route, at: now, areas: chart([]), board: board)
      let accepted = try #require(check.accepted(reviewed: true))
      let section = GuidedSection(
        route: accepted, start: fix, estimates: [], originalEditions: [:], initialLeg: 0)
      try trip.apply(TripEntry(saved: now, event: .attach(section)))
    }
    return trip
  }

  private func notice(_ id: String, _ shape: NoticeShape, _ kind: NoticeKind = .closure) -> Notice {
    Notice(
      authority: "Exercise", series: "Test", identifier: id, issued: now, start: now,
      end: now + 3600, kind: kind, title: id, wording: "Simulated", scope: "Exercise",
      credit: "Exercise", shapes: [shape])
  }

  @Test func originalPointLineAndInteriorRing() throws {
    let mark = Point(11, 40.0001)
    let error = try #require(Geodesic(origin, mark)?.meters)
    let fix = TripFix(point: origin, time: now, error: error)
    let marks = [
      Feature(id: "touch", kind: "rock", paths: [[mark]]),
      Feature(id: "near", kind: "rock", paths: [[Point(11, 40.0002)]]),
      Feature(id: "pm/overview", kind: "danger", paths: [[origin]]),
      Feature(
        id: "line", kind: "pier", paths: [[Point(10, 40.00012), Point(12, 40.00012)]],
        tags: ["accuracy": "3"]),
    ]
    let ring = [Point(10, 39), Point(12, 39), Point(12, 41), Point(10, 41)]
    let hole = [Point(10.99, 39.99), Point(11.01, 39.99), Point(11.01, 40.01), Point(10.99, 40.01)]
    var board = WarningBoard()
    board.now = now
    let storm = notice("storm", .polygon([ring]), .marine)
    for event in [
      storm, notice("district", .point(origin), .regional),
      notice("harbor", .polygon([ring, hole])),
    ] {
      board.incidents[event.id] = event
    }
    let active = try trip(fix)
    let alerts = HazardSweep.evaluate(
      trip: active, fix: fix, areas: chart(marks), evidence: [], board: board, now: now,
      trusted: true)
    #expect(Set(alerts.map(\.id)) == Set(["touch", "line", storm.id]))
    #expect(alerts.allSatisfy { $0.contact })
    #expect(alerts.filter(\.certain).map(\.id) == [storm.id])
    #expect(alerts.filter(\.blocking).map(\.id) == ["line"])
    #expect(
      HazardSweep.evaluate(
        trip: active, fix: nil, areas: chart(marks), evidence: [], board: board, now: now + 11,
        trusted: false
      ).isEmpty)
  }

  @Test func reciprocalRemainsAndUntimedKeepsBan() throws {
    let first = TripFix(point: origin, time: now, error: 1)
    var active = try trip(first, path: [origin, turn, origin])
    let position = TripFix(point: Point(11, 40.005), time: now + 20, error: 1)
    try active.apply(TripEntry(saved: now + 20, event: .sample(position)))
    var board = WarningBoard()
    board.now = now + 20
    let closure = notice("gate", .point(Point(11, 40.002)))
    var future = notice("later", .point(Point(11, 40.008)), .navigation)
    future.start = now + 90
    board.incidents = [closure.id: closure, future.id: future]
    let current = HazardSweep.evaluate(
      trip: active, fix: position, areas: chart([]), evidence: [], board: board, now: now + 20,
      trusted: true)
    #expect(current.filter(\.blocking).map(\.leg) == [2])
    #expect(current.filter { $0.id == future.id }.allSatisfy { $0.entry != nil })
    let lost = HazardSweep.evaluate(
      trip: active, fix: nil, areas: chart([]), evidence: [], board: board, now: now + 31,
      trusted: false)
    #expect(lost.filter(\.blocking).map(\.leg) == [2])
    #expect(lost.allSatisfy { $0.entry == nil })
    #expect(lost.filter(\.quiet).count == 2)
  }

  @Test func inclusiveStartExclusiveEnd() throws {
    let first = TripFix(point: origin, time: now, error: 0)
    let active = try trip(first, path: [origin, turn])
    let closure = notice("gate", .line([Point(10.99, 40.004), Point(11.01, 40.004)]))
    func crossing(_ closure: Notice) -> TripAlarm? {
      var board = WarningBoard()
      board.now = now
      board.incidents[closure.id] = closure
      return HazardSweep.evaluate(
        trip: active, fix: first, areas: chart([]), evidence: [], board: board, now: now,
        trusted: true
      ).first
    }
    let instant = try #require(crossing(closure)?.entry)
    var gate = closure
    gate.start = instant
    #expect(crossing(gate)?.blocking == true)
    gate.start = instant + 0.001
    #expect(crossing(gate) == nil)
    gate.start = now
    gate.end = instant
    #expect(crossing(gate) == nil)
  }
}
extension HazardSweepTests {
  @Test func supplementAndMapShareIncident() throws {
    let fix = TripFix(point: origin, time: now, error: 2)
    let active = try trip(fix)
    var board = WarningBoard()
    board.now = now
    let gate = notice("gate", .point(origin))
    board.mandatory = [gate]
    let map = chart([
      Feature(id: "gate", kind: "restriction", paths: [[origin]], tags: ["navigation": "no"])
    ])
    let alerts = HazardSweep.contacts(
      trip: active, fix: fix, areas: map, evidence: [], board: board, now: now)
    #expect(Set(alerts.map(\.id)) == ["gate"])
    #expect(alerts.allSatisfy { $0.category == .hazard && $0.blocking })
    #expect(alerts.first?.notice?.wording == gate.wording)
  }

  @Test func estimateReviewAndWorsening() throws {
    let fix = TripFix(point: origin, time: now, error: 1)
    var active = try trip(fix)
    var book = Personal()
    try book.start("Exercise", points: [origin, turn])
    var edit = BoatReview(boat: TripBoat(), speed: "", width: PassageWidth(), proposed: nil)
    edit.edit(.loadedDraft, "1.8")
    book.plans[0].work?.draftBoat = edit.boat
    let edge = [
      Point(10.99, 40.004), Point(11.01, 40.004), Point(11.01, 40.006), Point(10.99, 40.006),
      Point(10.99, 40.004),
    ]
    func areas(_ depth: Double) -> [SavedArea] {
      chart([
        Feature(
          id: "sill", kind: "least_depth", paths: [edge], parts: [1],
          clearance: ClearanceRecord(
            kind: .depth, id: "sill", revision: "1", reference: "LAT", metres: depth,
            uncertainty: 0.2, adjustments: []))
      ])
    }
    var board = WarningBoard()
    board.now = now
    let original = areas(2)
    let review = try PassageResult(book, areas: original, board: board)
    try book.acknowledge(
      review, index: try #require(review.pendingEstimates.first), current: review)
    let accepted = try PassageResult(book, areas: original, board: board)
    try book.approve(accepted, current: accepted)
    let route = try #require(FollowRoute(book.plans[0], direction: .out))
    let check = try FollowCheck(route: route, at: now, areas: original, board: board)
    let section = GuidedSection(
      route: try #require(check.accepted(reviewed: true)), start: fix,
      estimates: check.active.issues.filter(\.isEstimate), originalEditions: [:], initialLeg: 0)
    try active.apply(TripEntry(saved: now, event: .attach(section)))
    func alerts(_ areas: [SavedArea], _ sample: TripFix) -> [TripAlarm] {
      HazardSweep.evaluate(
        trip: active, fix: sample, areas: areas, evidence: [], board: board, now: now, trusted: true
      )
    }
    #expect(alerts(original, fix).map(\.quiet) == [true])
    #expect(alerts(areas(1.8), fix).map(\.quiet) == [false])
    let onSill = TripFix(point: Point(11, 40.005), time: now, error: 1)
    #expect(alerts(original, onSill).first(where: \.contact)?.quiet == false)
  }
}
