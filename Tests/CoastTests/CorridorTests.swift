import Foundation
import Testing

@testable import Coast

struct CorridorTests {
  private let path = [Point(9, 39.999), Point(9, 40.001)]
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private let bounds = Bounds(Point(8.8, 39.9), Point(9.2, 40.1))

  private func harbor(
    _ box: Bounds, _ features: [Feature] = [], holes: [Bounds] = [], accuracy: Double? = nil
  ) -> SavedArea {
    var chart = Snapshot()
    chart.area = box
    chart.holes = holes
    chart.editionProfile = EditionProfile()
    chart.editionProfile?.accuracyMetres = accuracy
    let corner = Point(box.west, box.south)
    let land = [
      corner, Point(box.west + 0.000001, box.south), Point(box.west, box.south + 0.000001), corner,
    ]
    chart.features = [Feature(id: "land", kind: "land", paths: [land])] + features
    return SavedArea(id: UUID(), name: "Harbor", chart: chart)
  }

  @Test func inputsAndProof() throws {
    for value in [Double.nan, .infinity, -.infinity, -1] {
      #expect(throws: PlotError.self) { try PassageWidth(beam: value, extra: nil) }
      #expect(throws: PlotError.self) { try PassageWidth(beam: nil, extra: value) }
    }
    #expect(throws: PlotError.self) { try PassageWidth(beam: 0, extra: nil) }
    let beam = try PassageWidth(beam: 6, extra: nil)
    let room = try PassageWidth(beam: nil, extra: 3)
    #expect(beam.radius == 3 && room.radius == 3)
    let areas = [harbor(bounds)]
    func result(_ width: PassageWidth) throws -> LegCheck {
      try LegCheck(path: path, areas: areas, notices: [], now: now, width: width)
    }
    let blank = try result(PassageWidth())
    #expect(blank.issues.contains { $0.reason.contains("Width unchecked") })
    let a = try result(beam)
    let b = try result(room)
    let proof = try ReviewProof(a)
    #expect(a.canReview && b.canReview && !a.equivalent(to: b))
    #expect(!proof.equivalent(to: b))
    #expect(proof.equivalent(to: a))
    let changed = try result(PassageWidth(beam: 4, extra: 1))
    #expect(changed.issues == a.issues)
    #expect(!proof.equivalent(to: changed))
  }

  @Test func channelAndAccuracy() throws {
    let width = try PassageWidth(beam: 4, extra: 1)
    let offset = 4 / scale(at: 40).x
    func check(_ factor: Double, accuracy: Double = 1) throws -> LegCheck {
      let walls = [-1.0, 1.0].map { sign in
        Feature(
          id: "wall\(sign)", kind: "pier",
          paths: [[Point(9 + sign * factor * offset, 40), Point(9 + sign * 0.01, 40)]],
          tags: ["uncertainty:m": "0.5"])
      }
      return try LegCheck(
        path: path, areas: [harbor(bounds, walls, accuracy: accuracy)], notices: [], now: now,
        width: width)
    }
    #expect(try check(1.001).canReview)
    #expect(try !check(1).canReview)
    #expect(try !check(0.999).canReview)
    #expect(try check(1, accuracy: 0.5).canReview)
  }

  @Test func longWallsUseTheLocalMetric() throws {
    let width = try PassageWidth(beam: 8, extra: nil)
    let offset = 4.001 / scale(at: 40).x
    let walls = [-1.0, 1.0].map { sign in
      let x = 9 + sign * offset
      return Feature(id: "wall\(sign)", kind: "seawall", paths: [[Point(x, 39.9), Point(x, 40.1)]])
    }
    let result = try LegCheck(
      path: path, areas: [harbor(bounds, walls)], notices: [], now: now, width: width)
    #expect(result.canReview)
  }

  @Test func seamAndOffLineGap() throws {
    let width = try PassageWidth(beam: nil, extra: 5)
    let edge = 9.00002
    let left = harbor(Bounds(Point(8.8, 39.9), Point(edge, 40.1)))
    let right = Bounds(Point(edge, 39.9), Point(9.2, 40.1))
    let hole = Bounds(Point(9.00003, 40), Point(9.00004, 40.00001))
    func check(_ areas: [SavedArea]) throws -> LegCheck {
      try LegCheck(path: path, areas: areas, notices: [], now: now, width: width)
    }
    let whole = harbor(right)
    let damaged = harbor(right, holes: [hole])
    #expect(try check([left, whole]).canReview)
    #expect(try check([left, damaged, whole]).canReview)
    #expect(try !check([left]).canReview)
    let gap = try #require(check([left, damaged]).issues.first { $0.kind == .gap })
    #expect(gap.lower > 100 && gap.upper < 120)
    let pier = Feature(id: "pier", kind: "pier", paths: [[hole.center]])
    let stopped = try check([left, harbor(right, [pier])])
    #expect(stopped.issues.contains { $0.kind == .stop && $0.source == "pier" })
  }

  @Test func uncertaintyAndProhibitionsAcrossASeam() throws {
    let edge = 9.00004
    let left = harbor(Bounds(Point(8.8, 39.9), Point(edge, 40.1)))
    let right = Bounds(Point(edge, 39.9), Point(9.2, 40.1))
    let feature = Feature(
      id: "limit", kind: "restriction", paths: [[Point(9.00005, 40)]],
      tags: [
        "navigation": "no", "uncertainty:m": "3", "bearing:from": "350", "bearing:to": "10",
        "opening_hours": "by appointment",
      ])
    let areas = [left, harbor(right, [feature])]
    let width = try PassageWidth(beam: 4, extra: nil)
    let blocked = try LegCheck(path: path, areas: areas, notices: [], now: now, width: width)
    let reversed = try LegCheck(
      path: Array(path.reversed()), areas: areas, notices: [], now: now, width: width)
    #expect(blocked.issues.contains { $0.kind == .stop && $0.reason.contains("by appointment") })
    #expect(reversed.canReview)
    let closure = Notice(
      authority: "Harbor", series: "Exercise", identifier: "1", issued: now, start: now + 600,
      end: now + 1200, kind: .closure, title: "Regatta", wording: "", scope: "", credit: "",
      shapes: [.point(Point(9.00001, 40))], action: .issue, references: [])
    let affected = try LegCheck(
      path: Array(path.reversed()), areas: areas, notices: [closure], now: now, width: width)
    #expect(
      affected.issues.contains { $0.kind == .stop && $0.reason.contains(closure.start.chartTime) })
  }

  @Test func cornersAndTurnCaps() throws {
    let center = Point(9, 40)
    let turn = [path[0], center, Point(9.001, 40)]
    let pier = Feature(id: "pier", kind: "pier", paths: [[Point(8.99999, 40.00001)]])
    let width = try PassageWidth(beam: 4, extra: nil)
    let hit = try LegCheck(
      path: turn, areas: [harbor(bounds, [pier])], notices: [], now: now, width: width)
    #expect(hit.issues.filter(\.blocking).map(\.leg) == [1, 2])
    let upper = harbor(Bounds(Point(8.8, 40), Point(9, 40.1)))
    let lower = harbor(Bounds(Point(9, 39.9), Point(9.2, 40)))
    let blocked = try LegCheck(
      path: [Point(8.999, 40.001), center, Point(9.001, 39.999)], areas: [lower, upper],
      notices: [], now: now)
    #expect(blocked.issues.contains { $0.kind == .gap })
  }
}
