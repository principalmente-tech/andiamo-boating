import Foundation

extension ChartProjection {
  public var footprint: Bounds {
    viewport
  }
}

extension Feature {
  // Only these symbols can give up their individual chart glyph. In particular
  // a light or a pier with shoreside amenities remains in the safety layer.
  public var plainListing: Bool {
    ["restaurant", "beach", "marina", "anchorage", "mooring_buoy", "fuel", "marine_service"]
      .contains(kind)
      && !prohibited && !tags.keys.contains { $0.contains("restriction") || $0.contains("hazard") }
  }
}

public struct StopSymbol: Sendable {
  public let id: String
  public let point: Point
  let marine, personal: Bool
  public init(id: String, point: Point, marine: Bool, personal: Bool) {
    self.id = id
    self.point = point
    self.marine = marine
    self.personal = personal
  }
}

public struct StopScene: Sendable {
  public struct Group: Sendable {
    public let point: Point
    public fileprivate(set) var ids: [String]
    public fileprivate(set) var personal: Bool
  }

  private let projection: ChartProjection
  public private(set) var groups = [Group]()

  public init(
    _ marks: [StopSymbol], projection p: ChartProjection, hidePrivate: Bool = false,
    searching: Bool = false
  ) {
    projection = p
    // Index the actual anchor of each group, never a centroid in empty water.
    var cells = [Int: [Int]]()
    let stride = Int(p.width / 28) + 3
    let visible = p.footprint
    for mark in marks where visible.contains(mark.point) {
      guard !hidePrivate || !mark.personal,
        searching || p.span < (mark.marine || mark.personal ? 2 : 0.12)
      else { continue }
      let x = p.x(mark.point)
      let y = p.y(mark.point)
      let cell = Int(y / 28) * stride + Int(x / 28)
      var found: Int?
      for row in -1...1 {
        for column in -1...1 {
          for i in cells[cell + row * stride + column] ?? [] {
            let a = groups[i].point
            if hypot(p.x(a) - x, p.y(a) - y) < 28 { found = i }
          }
        }
      }
      if let found {
        groups[found].ids.append(mark.id)
        groups[found].personal = groups[found].personal || mark.personal
      } else {
        cells[cell, default: []].append(groups.count)
        groups.append(Group(point: mark.point, ids: [mark.id], personal: mark.personal))
      }
    }
  }

  public func members(at point: Point) -> [String] {
    let p = projection
    return groups.filter {
      hypot(p.x($0.point) - p.x(point), p.y($0.point) - p.y(point)) <= 22
    }.flatMap(\.ids)
  }
}
