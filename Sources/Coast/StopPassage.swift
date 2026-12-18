import Foundation

public struct StopLink: Codable, Equatable, Sendable {
  public let id, label: String
  public let place, water: Point

  public init(id: String, label: String, place: Point, water: Point) {
    self.id = id
    self.label = label
    self.place = place
    self.water = water
  }
}

extension Voyage {
  public var stop: StopLink? { work?.stop }
  public var selectedStop: StopLink? { work?.selectedStop }
}

public enum StopEdit: Sendable {
  case new(name: String, start: Point)
  case append
  case replace
}

public struct StopError: Error {
  public let reason: String
  public let missing: Bool
  init(_ reason: String, missing: Bool = false) {
    self.reason = reason
    self.missing = missing
  }
}

func touchesBoundary(_ point: Point, _ paths: [[Point]], _ radius: Double) throws -> Bool {
  let limit = radius + 0.00002
  let margin = min(30, limit / 100000)
  let x = scale(at: min(89, point.lat + margin)).x
  let y = scale(at: max(0, point.lat - margin)).y
  for path in paths {
    try Task.checkCancellation()
    guard var a = path.first else { continue }
    if path.count == 1 {
      if (Geodesic(point, a)?.meters ?? 0) <= limit { return true }
      continue
    }
    for b in path.dropFirst() {
      let east = (point.lon - a.lon) * x
      let north = (point.lat - a.lat) * y
      let dx = (b.lon - a.lon) * x
      let dy = (b.lat - a.lat) * y
      let square = dx * dx + dy * dy
      let t = square > 0 ? min(1, max(0, (east * dx + north * dy) / square)) : 0
      if hypot(east - t * dx, north - t * dy) <= limit { return true }
      a = b
    }
  }
  return false
}

// Check a disk at the actual coordinates. There is no incoming heading or
// passage time yet, so directional and scheduled prohibitions remain in force.
extension LegContext {
  func checkWater(_ point: Point, at instant: Date? = nil) throws {
    func hits(_ feature: Feature, _ radius: Double) throws -> Bool {
      try touchesBoundary(point, feature.paths, radius)
        || (!feature.polygons.isEmpty && feature.distance(to: point) == 0)
    }
    guard point.valid, footprints.contains(where: { $0.contains(point) }),
      try !touchesBoundary(point, gaps, width.radius)
    else {
      throw StopError("Missing detail at the boat point. Expand the saved area.", missing: true)
    }
    for layer in layers {
      func relevant(_ radius: Double) throws -> Bool {
        if layer.footprint.contains(point) { return true }
        guard radius > 0 else { return false }
        return try touchesBoundary(point, layer.edges, radius)
      }
      if try relevant(layer.shoreRadius) {
        for coast in layer.coasts {
          let radius = width.radius + max(layer.accuracy ?? 0, coast.uncertaintyMetres)
          if try hits(coast, radius) { throw StopError("Too close to land or coastline.") }
        }
        if try leftOfShore(point, paths: layer.coasts.flatMap(\.lines)) {
          throw StopError("On land. Aim at water.")
        }
      }
      for (radius, group) in layer.groups where try relevant(radius) {
        let delta = (radius + 0.00002) / 60000
        for barrier in group {
          let f = barrier.feature
          if let instant, let window = barrier.schedule,
            window.separation(entry: instant, exit: instant) != nil
          {
            continue
          }
          guard
            f.solid || f.prohibited
              || ["obstruction", "wreck", "rock", "danger", "hazard"].contains(f.kind),
            barrier.extent.west <= point.lon + delta, barrier.extent.east >= point.lon - delta,
            barrier.extent.south <= point.lat + delta, barrier.extent.north >= point.lat - delta,
            try hits(f, radius)
          else { continue }
          if f.prohibited { throw StopError("Navigation prohibited here. Choose another point.") }
          throw StopError(
            "Too close to mapped " + f.kind.replacingOccurrences(of: "_", with: " ")
              + ". Allow room for width and uncertainty.")
        }
      }
    }
    for notice in notices where notice.kind == .closure {
      for shape in notice.shapes {
        var paths = shape.paths
        var parts = [0]
        if case .polygon = shape {
          parts = [paths.count]
          for i in paths.indices {
            if let first = paths[i].first, paths[i].last != first { paths[i].append(first) }
          }
        }
        let barrier = Feature(id: notice.id, kind: "notice", paths: paths, parts: parts)
        if try hits(barrier, width.radius) {
          throw StopError("Navigation prohibited · " + notice.title)
        }
      }
    }
    try Task.checkCancellation()
  }
}

public struct StopConfirmation: Sendable {
  public let stop: StopLink
  private let evidence: SearchEvidence
  private let generation, passage: UUID?
  private let version: PassageVersion?

  public init(_ stop: StopLink, book: Personal, areas: [SavedArea], board: WarningBoard) throws {
    guard stop.place.valid, !stop.id.isEmpty, !stop.label.isEmpty else { throw PlotError.invalid }
    self.stop = stop
    generation = book.current?.work?.generation
    passage = book.passageID
    version = book.current.map { PassageVersion($0) }
    evidence = SearchEvidence(areas, board)
    try LegContext(
      areas: areas, notices: board.passageNotices, now: board.now,
      width: version?.width ?? PassageWidth()
    ).checkWater(stop.water)
  }

  public func applying(
    _ edit: StopEdit, shared: SharedChange? = nil, to book: Personal, areas: [SavedArea],
    board: WarningBoard
  ) throws -> Personal {
    guard passage == book.passageID, generation == book.current?.work?.generation,
      version == book.current.map({ PassageVersion($0) }), evidence == SearchEvidence(areas, board)
    else { throw PlotError.stale }
    if stop.id.hasPrefix("gem/") {
      guard
        book.gems.contains(where: {
          "gem/" + $0.id.uuidString == stop.id && $0.name == stop.label && $0.point == stop.place
        })
      else { throw PlotError.stale }
    }
    _ = try StopConfirmation(stop, book: book, areas: areas, board: board)
    var next = book
    switch edit {
    case .new(let name, let start):
      try next.start(name, points: [start, stop.water])
    case .append, .replace:
      guard let trip = book.current else { throw PlotError.invalid }
      next.openPassage(trip.id)
      var points = next.path
      guard !points.isEmpty else { throw PlotError.invalid }
      if case .replace = edit, points.count > 1 { points.removeLast() }
      points.append(stop.water)
      if points == next.path {
        guard trip.stop != stop, let i = next.activeIndex else { throw PlotError.invalid }
        var work = trip.work ?? PassageWork()
        work.beginEdit([.out])
        work.drafts[.out] = points
        next.plans[i].work = work
      } else {
        try next.change(points, shared: shared)
      }
    }
    guard let i = next.activeIndex else { throw PlotError.invalid }
    next.plans[i].work?.stop = stop
    return next
  }
}

extension Downloads {
  public func applyStop(
    _ confirmation: StopConfirmation, edit: StopEdit, shared: SharedChange? = nil
  ) throws -> Personal {
    try refresh()
    let next = try confirmation.applying(
      edit, shared: shared, to: latestPersonal(), areas: areas, board: warnings())
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}

// This preview contains only the edit, never a replacement copy of the book.
// A return-start move can also move the outward destination.
public struct StopMove: Sendable {
  public let stop: StopLink
  private let points: [Point]
  private let shared: SharedChange?
  private let reorderedFrom: Int?
  private let passage: UUID
  private let generation: UUID?
  private let direction: Course
  private let evidence: SearchEvidence

  public init(
    _ book: Personal, points: [Point], shared: SharedChange?, reorderedFrom: Int? = nil,
    areas: [SavedArea], board: WarningBoard
  ) throws {
    guard let trip = book.current, let link = trip.stop else { throw PlotError.invalid }
    var trial = book
    try trial.change(points, shared: shared, reorderedFrom: reorderedFrom)
    guard let path = trial.current?.path(.out), path.count >= 2,
      let water = path.last, water != link.water
    else { throw PlotError.invalid }
    stop = StopLink(id: link.id, label: link.label, place: link.place, water: water)
    self.points = points
    self.shared = shared
    self.reorderedFrom = reorderedFrom
    passage = trip.id
    generation = trip.work?.generation
    direction = book.direction
    evidence = SearchEvidence(areas, board)
  }

  public func applying(keep: Bool, to book: Personal, areas: [SavedArea], board: WarningBoard)
    throws -> Personal
  {
    guard let index = book.activeIndex, book.passageID == passage, book.direction == direction,
      generation == book.current?.work?.generation, evidence == SearchEvidence(areas, board)
    else { throw PlotError.stale }
    var next = book
    try next.change(points, shared: shared, reorderedFrom: reorderedFrom)
    guard next.current?.path(.out).last == stop.water else { throw PlotError.stale }
    if keep {
      _ = try StopConfirmation(stop, book: next, areas: areas, board: board)
      next.plans[index].work?.stop = stop
    }
    return next
  }
}

extension Downloads {
  public func applyMove(_ move: StopMove, keep: Bool) throws -> Personal {
    try refresh()
    let next = try move.applying(keep: keep, to: latestPersonal(), areas: areas, board: warnings())
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}
