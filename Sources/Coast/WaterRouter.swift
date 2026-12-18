import Foundation

enum WaterFailure: Error {
  case start, end, width, prohibition, disconnected, detail, incomplete
}

struct WaterRouter {
  private let areas: [SavedArea]
  private let notices: [Notice]
  private let now: Date
  private let context: LegContext
  private let departure: Date?
  private let knots: Double?

  init(
    areas: [SavedArea], notices: [Notice], now: Date, width: PassageWidth,
    departure: Date? = nil, knots: Double? = nil, boat: TripBoat = TripBoat(),
    searchLimit: Int = 20_000
  ) {
    self.searchLimit = searchLimit
    self.areas = areas
    self.now = now
    self.notices = notices
    self.departure = departure
    self.knots = knots.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    context = LegContext(areas: areas, notices: notices, now: now, width: width, boat: boat)
  }

  private let searchLimit: Int
  var hasMeasurements: Bool { context.layers.contains { !$0.vertical.isEmpty } }
  var timed: Bool { departure != nil && knots != nil && context.timed }

  private func check(_ points: [Point], from offset: Double) throws -> LegCheck {
    try LegCheck(
      path: points, context: context, departure: departure, knots: knots, offsetMetres: offset)
  }

  func route(_ start: Point, _ end: Point, offsetMetres: Double = 0) throws -> [Point] {
    try route(through: [start, end], offsetMetres: offsetMetres)
  }

  func route(through anchors: [Point], offsetMetres: Double) throws -> [Point] {
    try search(through: anchors, offsetMetres: offsetMetres).points
  }

  func search(through anchors: [Point], offsetMetres: Double) throws -> (
    points: [Point], incomplete: Bool
  ) {
    try Task.checkCancellation()
    guard anchors.count >= 2, Bounds.basin.contains(anchors[0]) else { throw WaterFailure.start }
    let legs = try zip(anchors, anchors.dropFirst()).map { start, end in
      guard Bounds.basin.contains(end), let leg = Geodesic(start, end) else {
        throw WaterFailure.end
      }
      return leg
    }
    let direct = try check(anchors, from: offsetMetres)
    if direct.canReview && direct.conflicts.isEmpty { return (anchors, false) }
    let closures = context.notices.filter { $0.kind == .closure && !$0.shapes.isEmpty }
    let obstacles = context.patches.flatMap(\.features).filter { $0.solid || $0.prohibited }
    let restrictions = Set(obstacles.filter(\.prohibited).map(\.id) + closures.map(\.id))
    let directional = Set(obstacles.filter { !$0.solid && $0.direction != nil }.map(\.id))
    let blocks = direct.issues.filter(\.blocking)
    for block in blocks where !directional.contains(block.source) {
      let length = legs[block.leg - 1].meters
      guard block.lower == 0 || block.upper == length else { continue }
      // A different approach can reach even a blocked destination after expiry.
      if timed && restrictions.contains(block.source) && !(block.leg == 1 && block.lower == 0) {
        continue
      }
      if block.kind == .gap { throw WaterFailure.detail }
      if context.width.radius > 0 {
        let narrow = try LegCheck(
          path: anchors, areas: areas, notices: notices, now: now,
          departure: departure, knots: knots, offsetMetres: offsetMetres)
        if !narrow.issues.contains(where: { issue in
          issue.blocking && issue.leg == block.leg
            && ((block.lower == 0 && issue.lower == 0)
              || (block.upper == length && issue.upper == length))
        }) {
          throw WaterFailure.width
        }
      }
      if block.leg == 1 && block.lower == 0 { throw WaterFailure.start }
      if block.leg == legs.count && block.upper == length { throw WaterFailure.end }
      throw WaterFailure.disconnected
    }

    let mesh = try CoastalCells(context: context, closures: closures)
    var fallback = direct.canReview ? direct : nil
    var incomplete = mesh.truncated
    // Find a legal fallback first, then exclude all nonpositive edges.
    // Keep a fully rechecked candidate even if refinement exhausts the budget.
    for avoiding in [false, true] {
      if avoiding && !hasMeasurements { break }
      if !avoiding && direct.canReview { continue }
      var best: LegCheck?
      for resolution in mesh.resolutions {
        do {
          guard
            let route = try shortest(
              legs, mesh: mesh, resolution: resolution,
              directional: directional, offset: offsetMetres, avoiding: avoiding)
          else { continue }
          let result = try check(route, from: offsetMetres)
          guard result.canReview, !avoiding || result.conflicts.isEmpty else { continue }
          if result.distanceNM < best?.distanceNM ?? .infinity { best = result }
          if !hasMeasurements { break }
        } catch WaterFailure.incomplete {
          incomplete = true
          break
        }
      }
      if let best {
        if best.conflicts.isEmpty { return (best.path, incomplete) }
        fallback = best
      }
    }
    try Task.checkCancellation()
    if let fallback { return (fallback.path, incomplete) }
    if incomplete { throw WaterFailure.incomplete }
    // Diagnose width only with positive evidence of a narrower connection.
    // Never offer this diagnostic search as a fallback.
    if context.width.radius > 0 {
      let narrow = WaterRouter(
        areas: areas, notices: notices, now: now, width: PassageWidth(),
        departure: departure, knots: knots)
      _ = try narrow.route(through: anchors, offsetMetres: offsetMetres)
      throw WaterFailure.width
    }
    if blocks.contains(where: { restrictions.contains($0.source) }) {
      throw WaterFailure.prohibition
    }
    if blocks.contains(where: { $0.kind == .gap }) { throw WaterFailure.detail }
    throw mesh.truncated ? WaterFailure.incomplete : WaterFailure.disconnected
  }

  // Directed A* over successive required points. A static check can settle
  // a vertex once. With timed gates the same water may be reachable at a
  // different instant, including via a longer path to a previous waypoint.
  private func shortest(
    _ legs: [Geodesic], mesh: CoastalCells, resolution: Int,
    directional: Set<String>, offset: Double, avoiding: Bool
  ) throws -> [Point]? {
    var tail = [Double](repeating: 0, count: legs.count + 1)
    for i in legs.indices.reversed() { tail[i] = tail[i + 1] + legs[i].meters }
    var stages = [Stage]()
    var queue = Frontier()
    var arrivals = [Link]()
    var link = Link(stage: 0, from: 0, to: 0, parent: nil, cost: offset, estimate: offset + tail[0])
    var checks = 0
    repeat {
      try Task.checkCancellation()
      var stage = link.stage
      var i = link.to
      if i != 0 {
        if stages[stage].closed.contains(i) { continue }
        checks += 1
        guard checks <= searchLimit else { throw WaterFailure.incomplete }
        let nodes = stages[stage].nodes
        let edge = try check([nodes[link.from], nodes[i]], from: arrivals[link.parent!].cost)
        if !edge.canReview {
          if !timed {
            let length = Geodesic(nodes[link.from], nodes[i])!.meters
            if edge.issues.contains(where: {
              $0.blocking && $0.upper == length && !directional.contains($0.source)
            }) {
              stages[stage].closed.insert(i)
            }
          }
          continue
        }
        if avoiding && edge.issues.contains(where: \.shortfall) { continue }
        if !timed { stages[stage].closed.insert(i) }
        if i == nodes.count - 1 {
          stage += 1
          i = 0
          if stage == legs.count {
            var path = [nodes.last!]
            var cursor = link.parent
            while let index = cursor {
              let arrival = arrivals[index]
              path.append(stages[arrival.stage].nodes[arrival.to])
              cursor = arrival.parent
            }
            return path.reversed()
          }
        }
      }
      if stages.count == stage {
        let leg = legs[stage]
        let turns = try mesh.turns(on: leg, resolution: resolution)
        let nodes = [leg.start] + turns + [leg.end]
        let estimates = nodes.map { (Geodesic($0, leg.end)?.meters ?? 0) + tail[stage + 1] }
        stages.append(Stage(nodes: nodes, estimates: estimates))
      }
      // No loops to consume time. Required points may intentionally revisit water.
      var visited = stages[stage].closed
      let parent = arrivals.count
      arrivals.append(link)
      if timed {
        var cursor: Int? = parent
        while let index = cursor, arrivals[index].stage == stage {
          visited.insert(arrivals[index].to)
          cursor = arrivals[index].parent
        }
      }
      let nodes = stages[stage].nodes
      for j in nodes.indices where !visited.contains(j) {
        if legs.count == 1 && i == 0 && j == nodes.count - 1 { continue }
        guard let length = Geodesic(nodes[i], nodes[j])?.meters else { continue }
        let cost = link.cost + length
        queue.push(
          Link(
            stage: stage, from: i, to: j, parent: parent, cost: cost,
            estimate: cost + stages[stage].estimates[j]))
      }
      guard queue.count < 500_000 else { throw WaterFailure.incomplete }
    } while queue.pop(into: &link)
    return nil
  }
}

private struct Stage {
  let nodes: [Point]
  let estimates: [Double]
  var closed: Set<Int> = [0]
}

private struct Link: Comparable {
  let stage, from, to: Int
  let parent: Int?
  let cost, estimate: Double

  static func < (a: Link, b: Link) -> Bool {
    (a.estimate, a.stage, a.to, a.from, a.parent ?? -1) < (
      b.estimate, b.stage, b.to, b.from, b.parent ?? -1
    )
  }
}

private struct Frontier {
  private var links = [Link]()
  var count: Int { links.count }

  mutating func push(_ link: Link) {
    var index = links.count
    links.append(link)
    while index > 0 {
      let parent = (index - 1) / 2
      guard links[index] < links[parent] else { break }
      links.swapAt(index, parent)
      index = parent
    }
  }

  mutating func pop(into link: inout Link) -> Bool {
    guard let last = links.popLast() else { return false }
    link = links.first ?? last
    if !links.isEmpty {
      links[0] = last
      var i = 0
      while i * 2 + 1 < links.count {
        var child = i * 2 + 1
        if child + 1 < links.count && links[child + 1] < links[child] { child += 1 }
        guard links[child] < links[i] else { break }
        links.swapAt(i, child)
        i = child
      }
    }
    return true
  }
}
