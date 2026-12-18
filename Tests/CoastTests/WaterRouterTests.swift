import Foundation
import Testing

@testable import Coast

private let now = Date(timeIntervalSince1970: 1_700_000_000)
private let west = Point(8.78, 40)
private let east = Point(9.22, 40)

private func sea(
  _ features: [Feature], holes: [Bounds] = [], bounds: Bounds = Bounds(Point(8, 39), Point(10, 41))
) -> SavedArea {
  var snapshot = Snapshot()
  snapshot.area = bounds
  snapshot.features =
    [
      Feature(
        id: "shore", kind: "coastline", paths: [[Point(bounds.west, 39), Point(bounds.west, 41)]])
    ] + features
  snapshot.holes = holes
  return SavedArea(id: UUID(), name: "Exercise", chart: snapshot)
}

private func wall(_ south: Double, _ north: Double, x: Double = 9) -> Feature {
  Feature(id: "thin", kind: "pier", paths: [[Point(x, south), Point(x, north)]])
}

private func length(_ points: [Point]) -> Double {
  zip(points, points.dropFirst()).reduce(0) { $0 + Geodesic($1.0, $1.1)!.meters }
}

@Test func testWaterRouterThinPierAndEndpoint() throws {
  let areas = [sea([wall(39.98, 40.02)])]
  let router = WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth())
  let clock = ContinuousClock()
  let begin = clock.now
  let route = try router.route(west, east)
  print("20 NM with thin pier", begin.duration(to: clock.now))
  #expect(route.count >= 3)
  #expect(route.first == west && route.last == east)
  for (a, b) in zip(route, route.dropFirst()) {
    let edge = Geodesic(a, b)!
    for distance in edge.roots(origin: Point(9, 0), x: 1, y: 0) {
      #expect(abs(edge.point(at: distance).lat - 40) > 0.02)
    }
  }
  #expect(throws: WaterFailure.end) { try router.route(west, Point(9, 40)) }
  #expect(throws: WaterFailure.start) { try router.route(Point(9, 40), east) }
}

@Test func testWaterRouterReference() throws {
  let areas = [sea([wall(39.98, 40.02)])]
  let context = LegContext(areas: areas, notices: [], now: now)
  let direct = Geodesic(west, east)!
  let candidates = try CoastalCells(context: context, closures: []).turns(
    on: direct, resolution: 32)
  let all = [west] + candidates + [east]
  // Independent all-pairs relaxation on this small graph. Longitude
  // bisection against the actual pier supplies the visibility oracle.
  var distances = all.map { a in
    all.map { b -> Double in
      guard let line = Geodesic(a, b) else { return 0 }
      if min(a.lon, b.lon) <= 9 && max(a.lon, b.lon) >= 9 {
        var low = 0.0
        var high = line.meters
        for _ in 0..<55 {
          let middle = (low + high) / 2
          if (line.point(at: middle).lon < 9) == (a.lon < 9) {
            low = middle
          } else {
            high = middle
          }
        }
        if abs(line.point(at: high).lat - 40) <= 0.02 { return .infinity }
      }
      return line.meters
    }
  }
  for k in all.indices {
    for i in all.indices {
      for j in all.indices {
        distances[i][j] = min(distances[i][j], distances[i][k] + distances[k][j])
      }
    }
  }
  let path = try WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth()).route(
    west, east)
  #expect(abs(length(path) - distances[0][all.count - 1]) < 0.0001)
  // Independent WGS84 inverse, GeographicLib.
  #expect(abs(direct.meters - 37573.25891442915) < 0.01)
}

@Test func testWaterRouterChannel() throws {
  let width = try PassageWidth(beam: 4, extra: 1)
  for halfGap in [2.99, 3.0, 3.01] {
    let gate = 40.001
    let delta = halfGap / scale(at: gate).y
    let a = sea([wall(39, gate - delta), wall(gate + delta, 41)])
    let router = WaterRouter(areas: [a], notices: [], now: now, width: width)
    if halfGap <= 3 {
      #expect(throws: WaterFailure.width) { try router.route(west, east) }
    } else {
      let path = try router.route(west, east)
      #expect(path.count >= 3)
      #expect(try LegCheck(path: path, areas: [a], notices: [], now: now, width: width).canReview)
    }
  }
}

private func ring(_ delta: Double) -> [Point] {
  let sw = Point(9 - delta, 40 - delta)
  return [
    sw, Point(9 + delta, 40 - delta), Point(9 + delta, 40 + delta), Point(9 - delta, 40 + delta),
    sw,
  ]
}

@Test func testWaterRouterIsland() throws {
  let island = Feature(id: "island", kind: "land", paths: [ring(0.02), ring(0.01)])
  let other = wall(39.99, 40.003, x: 9.08)
  let adjoining = sea([], bounds: Bounds(Point(7, 39), Point(8, 41)))
  var previous = [Point]()
  for i in 0..<4 {
    let base = sea(i % 2 == 0 ? [island, other] : [other, island])
    let areas = i < 2 ? [base, adjoining] : [adjoining, base]
    let router = WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth())
    let path = try router.route(west, east)
    if i == 0 {
      previous = path
      #expect(throws: WaterFailure.disconnected) { try router.route(west, Point(9, 40)) }
      let lagoon = [Point(9, 40), Point(9.005, 40)]
      #expect(try router.route(lagoon[0], lagoon[1]) == lagoon)
    }
    #expect(previous == path)
    for (a, b) in zip(path, path.dropFirst()) {
      let edge = Geodesic(a, b)!
      for lon in [8.98, 9, 9.02] {
        for s in edge.roots(origin: Point(lon, 0), x: 1, y: 0) {
          #expect(abs(edge.point(at: s).lat - 40) > 0.02)
        }
      }
    }
  }
}

@Test func testWaterRouterOneWay() throws {
  let north = Point(9, 40.15)
  let south = Point(9, 39.85)
  for extent in [0.04, 1] {
    let rule = Feature(
      id: "one", kind: "restriction", paths: [[Point(9 - extent, 40), Point(9 + extent, 40)]],
      tags: [
        "bearing:from": "270", "bearing:to": "90", "navigation": "no", "opening_hours": "unknown",
      ])
    let areas = [sea([rule])]
    let router = WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth())
    let out = try router.route(north, south)
    #expect(out == [north, south])
    var book = Personal()
    try book.start("Strait", points: out)
    var board = WarningBoard()
    board.now = now
    if extent == 1 {
      #expect(throws: SuggestionFailure.self) {
        try Suggestion(book, .newReturn, areas: areas, board: board)
      }
      #expect(book.path == out && book.current?.path(.home) == [])
      #expect(throws: WaterFailure.prohibition) { try router.route(south, north) }
    } else {
      let home = try router.route(south, north)
      #expect(length(home) > length(out))
      let independent = try Suggestion(book, .newReturn, areas: areas, board: board)
      #expect(independent.proposal.active.path == home)
      try book.addReturn(reverse: true)
      let copy = book.path
      let repair = try Suggestion(book, .leg(1), areas: areas, board: board)
      #expect(!repair.previous.active.canReview && repair.proposal.active.path == home)
      book = try repair.applying(to: book, areas: areas, board: board)
      #expect(book.current?.path(.out) == out)
      book.undo()
      #expect(book.path == copy)
      #expect(try !PassageResult(book, areas: areas, board: board).active.canReview)
      #expect(try LegCheck(path: home, areas: areas, notices: [], now: now).canReview)
      #expect(try !LegCheck(path: out.reversed(), areas: areas, notices: [], now: now).canReview)
    }
  }
}

@Test func testWaterRouterClosure() throws {
  var message = Notice(
    authority: "Port", series: "Test", identifier: "123", issued: now, start: now + 5000,
    end: now + 6000, kind: .closure, title: "Closed", wording: "", scope: "", credit: "",
    shapes: [.line([Point(9, 39.99), Point(9, 40.01)])])
  let areas = [sea([])]
  func route() throws -> [Point] {
    try WaterRouter(areas: areas, notices: [message], now: now, width: PassageWidth()).route(
      west, east)
  }
  #expect(try route().count >= 3)
  message.shapes = []
  #expect(try route() == [west, east])
}

@Test func testWaterRouterCoverage() throws {
  let hole = Bounds(Point(8.99, 39.99), Point(9.01, 40.01))
  let left = sea([], holes: [hole])
  let right = sea([])
  func route(_ areas: [SavedArea]) throws -> [Point] {
    try WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth()).route(west, east)
  }
  #expect(try route([left]).count > 2)
  #expect(try route([left, right]) == [west, east])
  #expect(throws: WaterFailure.detail) { try route([]) }
  let cut = Geodesic(west, east)!
  let apex = cut.point(at: cut.meters / 2)
  let sw = sea([], bounds: Bounds(Point(8, 39), apex))
  let ne = sea([], bounds: Bounds(apex, Point(10, 41)))
  let end = Point(9.25, 40.2)
  let router = WaterRouter(areas: [sw, ne], notices: [], now: now, width: PassageWidth())
  #expect(throws: WaterFailure.detail) { try router.route(Point(8.9, 39.9), end) }
}

@Test func testWaterRouterEqualDetour() throws {
  let island = Feature(id: "island", kind: "land", paths: [ring(0.03)])
  let router = WaterRouter(areas: [sea([island])], notices: [], now: now, width: PassageWidth())
  let north = Point(9, 40.1)
  let south = Point(9, 39.9)
  let first = try router.route(north, south)
  let mirrored = first.map { Point(18 - $0.lon, $0.lat) }
  #expect(abs(length(first) - length(mirrored)) < 0.00001)
  for _ in 0..<4 {
    #expect(try router.route(north, south) == first)
  }
}

private func denseShore(_ count: Int) -> Feature {
  var samples = [Point]()
  for i in 0...count {
    let fraction = Double(i) / Double(count)
    samples.append(Point(9.8 - fraction * 1.6, 39.2 + sin(fraction * 200) * 0.01))
  }
  return Feature(id: "coast", kind: "coastline", paths: [samples])
}

@Test func testWaterRouterLocalRefinement() throws {
  let gate = 40.001
  let delta = 3.01 / scale(at: gate).y
  let a = sea([wall(39.5, gate - delta), wall(gate + delta, 40.5), denseShore(1024)])
  let width = try PassageWidth(beam: 4, extra: 1)
  let router = WaterRouter(areas: [a], notices: [], now: now, width: width)
  let begin = ContinuousClock.now
  let path = try router.route(west, east)
  print("20 NM with detailed coast", begin.duration(to: .now))
  #expect(length(path) < 38_000)
}

@Test func testWaterRouterCancel() async throws {
  let areas = [sea([wall(39, 41), denseShore(16384)])]
  let router = WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth())
  for (nm, start, end) in [(20, west, east), (83, Point(8.1, 40), Point(9.9, 40))] {
    let task = Task.detached { try router.route(start, end) }
    try await Task.sleep(for: .milliseconds(5))
    let cancelled = ContinuousClock.now
    task.cancel()
    do {
      _ = try await task.value
      Issue.record("Cancelled search returned a line")
    } catch is CancellationError {
      print(nm, "NM cancellation", cancelled.duration(to: .now))
    }
  }
}

@Test func testWaterRouterLargeSearch() throws {
  let areas = [sea([wall(39.98, 40.02), denseShore(4096)])]
  let start = Point(8.1, 40)
  let end = Point(9.9, 40)
  let begin = ContinuousClock.now
  let router = WaterRouter(areas: areas, notices: [], now: now, width: PassageWidth())
  let path = try router.route(start, end)
  print("83 NM with detailed coast", begin.duration(to: .now))
  #expect(path.count >= 3)
  #expect(try LegCheck(path: path, areas: areas, notices: [], now: now).canReview)
}
