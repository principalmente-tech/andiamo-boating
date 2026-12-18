import Foundation

// Cells propose possible turns, never traversability. The search tests every
// connecting geodesic against the originals, including turns in the same cell.
struct CoastalCells {
  private struct Edge {
    let a, b: Point
    let radius: Double
  }
  private let edges: [Edge]
  private let vertices: [(Point, Double)]
  private let water: [LegFootprint]

  init(context: LegContext, closures: [Notice]) throws {
    water = context.footprints
    var edges = [Edge]()
    var vertices = [Point: Double]()
    func append(_ path: [Point], margin: Double = 0) throws {
      let radius = context.width.radius + margin
      for (index, vertex) in path.enumerated() {
        if index.isMultiple(of: 256) { try Task.checkCancellation() }
        if Bounds.basin.contains(vertex) {
          vertices[vertex] = max(vertices[vertex] ?? 0, radius)
        }
        if index > 0 || path.count == 1 {
          edges.append(Edge(a: path[max(0, index - 1)], b: vertex, radius: radius))
        }
      }
    }
    for (i, patch) in context.patches.enumerated() {
      for line in context.layers[i].edges { try append(line) }
      let accuracy = context.layers[i].accuracy ?? 0
      for feature in patch.features
      where feature.solid || feature.prohibited || feature.clearance != nil {
        for path in feature.paths {
          try append(path, margin: max(accuracy, feature.uncertaintyMetres))
        }
      }
    }
    for notice in closures {
      for shape in notice.shapes {
        for path in shape.paths { try append(path) }
      }
    }
    self.edges = edges
    self.vertices = vertices.map { ($0.key, $0.value) }
  }

  var truncated: Bool { vertices.count > 512 }
  var resolutions: [Int] {
    let n = vertices.count
    return [32, 128, 512].filter { $0 < n } + (truncated ? [] : [n])
  }

  func turns(on direct: Geodesic, resolution: Int) throws -> [Point] {
    var nodes = Set<Point>()
    func offer(_ p: Point) {
      if p != direct.start && p != direct.end && Bounds.basin.contains(p)
        && water.contains(where: { $0.contains(p) })
      {
        nodes.insert(p)
      }
    }

    // Bisect only occupied cells. Split along the longer geographic axis
    // so thin coastal strips refine without gridding a whole sea basin.
    func refine(_ samples: [(Point, Double)], budget: Int) throws {
      try Task.checkCancellation()
      guard let first = samples.first else { return }
      var west = first.0.lon
      var east = west
      var south = first.0.lat
      var north = south
      var margin = first.1
      for (point, r) in samples {
        west = min(west, point.lon)
        east = max(east, point.lon)
        south = min(south, point.lat)
        north = max(north, point.lat)
        margin = max(margin, r)
      }
      let metric = scale(at: (south + north) / 2)
      if samples.count > 1 && budget > 1 {
        let ew = (east - west) * metric.x > (north - south) * metric.y
        let sorted = samples.sorted {
          ew
            ? ($0.0.lon, $0.0.lat) < ($1.0.lon, $1.0.lat)
            : ($0.0.lat, $0.0.lon) < ($1.0.lat, $1.0.lon)
        }
        let middle = sorted.count / 2
        try refine(Array(sorted.prefix(middle)), budget: budget / 2)
        try refine(Array(sorted.dropFirst(middle)), budget: budget - budget / 2)
        return
      }

      // Keep corners just clear of the contact tolerance. Clearance is
      // still decided by LegCheck, never by rounding a cell width.
      let dx = (margin + 0.001) / metric.x
      let dy = (margin + 0.001) / metric.y
      for x in [west - dx, east + dx] {
        for y in [south - dy, north + dy] { offer(Point(x, y)) }
      }
      if samples.count == 1 {
        try passages(at: first.0, margin: margin, offer: offer)
      }
    }
    // On large charts a distant coastline may have many more vertices
    // than the channel in question. Resolve the nearest vertices separately
    // before trying the coarser cells, ranked by WGS84 via-distance.
    if resolution < vertices.count {
      var near = [(Double, Point, Double)]()
      for (p, radius) in vertices {
        try Task.checkCancellation()
        guard let first = Geodesic(direct.start, p), let last = Geodesic(p, direct.end) else {
          continue
        }
        near.append((first.meters + last.meters, p, radius))
      }
      near.sort { ($0.0, $0.1.lon, $0.1.lat) < ($1.0, $1.1.lon, $1.1.lat) }
      for (_, p, r) in near.prefix(resolution / 2) {
        try refine([(p, r)], budget: 1)
      }
    }
    try refine(vertices, budget: resolution)
    return nodes.sorted { ($0.lon, $0.lat) < ($1.lon, $1.lat) }
  }

  // At a constriction put a turn midway between the expanded barriers.
  // Project onto the opposite edge, not just its vertices. This handles
  // skew piers and unequal documented uncertainty on the two banks.
  private func passages(at p: Point, margin: Double, offer: (Point) -> Void) throws {
    let metric = scale(at: p.lat)
    for (i, edge) in edges.enumerated() {
      if i.isMultiple(of: 256) { try Task.checkCancellation() }
      if edge.a == p || edge.b == p { continue }
      let x = (edge.a.lon - p.lon) * metric.x
      let y = (edge.a.lat - p.lat) * metric.y
      let dx = (edge.b.lon - edge.a.lon) * metric.x
      let dy = (edge.b.lat - edge.a.lat) * metric.y
      let norm = dx * dx + dy * dy
      let f = norm == 0 ? 0 : max(0, min(1, -(x * dx + y * dy) / norm))
      let east = x + f * dx
      let north = y + f * dy
      let gap = hypot(east, north) - margin - edge.radius
      guard gap > 0 && gap <= max(1, margin + edge.radius) else { continue }
      let fraction = (margin + gap / 2) / hypot(east, north)
      offer(Point(p.lon + fraction * east / metric.x, p.lat + fraction * north / metric.y))
    }
  }
}
