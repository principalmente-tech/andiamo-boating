import Foundation

enum SurveyCatalog {
  private struct Record: Decodable {
    let index: Int
    let depth: Double
    let points: [Point]

    init(from decoder: Decoder) throws {
      var fields = try decoder.unkeyedContainer()
      index = try fields.decode(Int.self)
      depth = try fields.decode(Double.self)
      points = try fields.decode([[Double]].self).map { pair in
        guard pair.count == 2 else { throw CoastError.invalid }
        let point = Point(pair[0], pair[1])
        guard point.valid else { throw CoastError.invalid }
        return point
      }
      guard index >= 0, depth >= 0, !points.isEmpty, fields.isAtEnd else {
        throw CoastError.invalid
      }
    }
  }

  private static let limits = [
    "muro": Bounds(Point(3.11, 39.80), Point(3.13, 39.82)),
    "rimini": Bounds(Point(12.56, 44.07), Point(12.59, 44.10)),
  ]

  static func read(_ cells: [Bounds]) throws -> [Feature] {
    let requested = limits.keys.filter { key in
      guard let box = limits[key] else { return false }
      return cells.contains(where: box.intersects)
    }
    guard !requested.isEmpty else { return [] }
    guard let url = Bundle.module.url(forResource: "Surveys.json", withExtension: "gz") else {
      throw CoastError.invalid
    }
    let bytes = try pmExpand(Data(contentsOf: url), limit: 2 << 20)
    let records = try JSONDecoder().decode([String: [Record]].self, from: Data(bytes))
    var features = [Feature]()
    for key in requested.sorted() {
      let contour = key == "rimini"
      guard let rows = records[key], rows.count == (contour ? 526 : 395) else {
        throw CoastError.invalid
      }
      for row in rows {
        try Task.checkCancellation()
        var tags = [
          "seamark:vertical_datum": contour ? "MSL" : "survey geoid",
          "depth": String(row.depth),
          "survey:date": contour ? "19 Jun 2024" : "5 Jun 2024",
          "survey:method": contour
            ? "Interpolated single-beam contour"
            : "Processed survey point · geoid model unspecified",
        ]
        if !contour { tags["uncertainty:m"] = "0.05" }
        let item = Feature(
          id: "survey/\(key)/\(row.index)", kind: contour ? "depth_contour" : "sounding",
          paths: [row.points], tags: tags, parts: [0])
        if let box = item.footprint, cells.contains(where: box.intersects) { features.append(item) }
      }
    }
    return features
  }
}
