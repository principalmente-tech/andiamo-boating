import Foundation

public struct ForecastWater: Sendable {
  private let context: LegContext

  public init(_ areas: [SavedArea], now: Date) {
    context = LegContext(areas: Self.solids(areas), notices: [], now: now)
  }

  // Keep entire directed shorelines, including distant portions used to
  // classify the water side. Navigation rules cannot change water connectivity.
  private static func solids(_ areas: [SavedArea]) -> [SavedArea] {
    areas.map { area in
      var chart = area.chart
      chart.features = chart.features.filter(\.solid)
      chart.layers = nil
      chart.detail = nil
      chart.names = nil
      chart.stretches = nil
      return SavedArea(id: area.id, name: "", chart: chart)
    }
  }

  static func snapshot(_ areas: [SavedArea], cells: Set<Point>) -> [UUID: Snapshot] {
    let relevant = areas.filter { area in
      guard let box = area.chart.area else { return false }
      return cells.contains { point in
        box.intersects(
          Bounds(
            west: point.lon - 0.1, south: point.lat - 0.1, east: point.lon + 0.1,
            north: point.lat + 0.1))
      }
    }
    return Dictionary(
      solids(relevant).map { ($0.id, $0.chart) }, uniquingKeysWith: { first, _ in first })
  }

  public func matches(_ series: ForecastSeries, at point: Point) -> Bool {
    let grid = series.grid
    guard point.valid, grid.valid, series.field.permitted,
      MeteoBatch.cell(point) == series.cell,
      abs(grid.lon - point.lon) <= 0.05, abs(grid.lat - point.lat) <= 0.05
    else { return false }
    // Even at the exact grid center require a classified wet patch.
    let end = grid == point ? Point(grid.lon + 0.0000001, grid.lat) : grid
    return (try? LegCheck(path: [point, end], context: context).canReview) == true
  }

  public func coarse(_ series: ForecastSeries, at point: Point) -> Bool {
    if series.coarse { return true }
    let radius = series.field.product == .marine ? 9000.0 : 12000.0
    let step = radius / (110_000 * cos(point.lat * .pi / 180))
    return context.patches.contains { patch in
      patch.features.contains { feature in feature.distance(to: point) <= step }
    }
  }
}
