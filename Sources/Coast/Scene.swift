import Foundation

public struct ChartColors: Sendable {
  public let ink: Int
  public let water: Int
  public let land: Int
  public let track: Int
  public let unknown: Int
  public let danger: Int

  public static let day = ChartColors(
    ink: 0x092940, water: 0xD3F0F6, land: 0xF3F1D9, track: 0x004DB8, unknown: 0x904800,
    danger: 0xAE2030)
  public static let night = ChartColors(
    ink: 0xD3F0F6, water: 0x092940, land: 0x304645, track: 0x84C9FF, unknown: 0xFFBD74,
    danger: 0xFF9AA5)
}

public enum MarkShape: Hashable, Sendable {
  case star, square, diamond, triangle, circle

  public init(_ kind: String) {
    switch kind.lowercased() {
    case "light", "lighthouse", "light_major", "light_minor": self = .star
    case "pier": self = .square
    case "marina", "port": self = .diamond
    case "breakwater": self = .triangle
    default: self = .circle
    }
  }
}

public enum ReadingPriority {
  public static let leg = 4.0
  public static let nearby = 3.0
  public static let alert = 2.0
  public static let instrument = 1.0
}

public enum StripPosition: String, CaseIterable, Sendable {
  case collapsed = "Collapsed"
  case inspection = "Inspector"
  case list = "Full list"

  public var chartFraction: Double {
    switch self {
    case .collapsed: 0.67
    case .inspection: 0.49
    case .list: 0.32
    }
  }
}

public struct StripState: Sendable {
  public private(set) var position: StripPosition
  public init(_ position: StripPosition = .collapsed) { self.position = position }

  public mutating func show(_ next: StripPosition) -> String? {
    guard next != position else { return nil }
    position = next
    return next.rawValue
  }
}

public enum ChartDirection: String, CaseIterable, Sendable {
  case west, north, south, east
}

/// Local equirectangular projection. Scale is approximate at the crosshair.
public struct ChartProjection: Sendable {
  public let center: Point
  public let span, width, height: Double
  private let longitudeStep, latitudeStep: Double

  public let rotation: Double
  private let sine, cosine: Double

  public init(center: Point, span: Double, width: Double, height: Double, rotation: Double = 0) {
    self.rotation = rotation
    sine = sin(rotation * .pi / 180)
    cosine = cos(rotation * .pi / 180)
    self.center = center
    self.span = span
    self.width = max(1, width)
    self.height = max(1, height)
    longitudeStep = span / self.width
    latitudeStep = longitudeStep * cos(center.lat * .pi / 180)
  }

  public static func following(
    _ boat: Point, span: Double, width: Double, height: Double,
    rotation: Double
  ) -> ChartProjection {
    let view = ChartProjection(
      center: boat, span: span, width: width, height: height, rotation: rotation)
    let center = view.point(x: width / 2, y: height * 0.28)
    return ChartProjection(
      center: center, span: span, width: width, height: height, rotation: rotation)
  }

  public func x(_ point: Point) -> Double {
    width / 2 + (point.lon - center.lon) / longitudeStep * cosine
      - (point.lat - center.lat) / latitudeStep * sine
  }
  public func y(_ point: Point) -> Double {
    height / 2 - (point.lat - center.lat) / latitudeStep * cosine
      - (point.lon - center.lon) / longitudeStep * sine
  }

  public func point(x: Double, y: Double) -> Point {
    let dx = x - width / 2
    let dy = y - height / 2
    return Point(
      center.lon + (dx * cosine - dy * sine) * longitudeStep,
      center.lat - (dy * cosine + dx * sine) * latitudeStep)
  }

  public func pan(dx: Double, dy: Double) -> Point {
    let moved = point(x: width / 2 - dx, y: height / 2 - dy)
    return Point(max(-12, min(42, moved.lon)), max(24, min(52, moved.lat)))
  }

  public func move(_ direction: ChartDirection) -> Point {
    let dx = direction == .west ? width / 4 : direction == .east ? -width / 4 : 0
    let dy = direction == .north ? height / 4 : direction == .south ? -height / 4 : 0
    return pan(dx: dx * cosine + dy * sine, dy: dy * cosine - dx * sine)
  }

  public func zoom(by factor: Double) -> Double {
    min(47, max(0.002, span / factor))
  }

  public func fit(_ area: Bounds) -> Double {
    let vertical = (area.north - area.south) * width / height / cos(area.center.lat * .pi / 180)
    return min(47, max(0.002, max(area.east - area.west, vertical) * 1.12))
  }

  public var scaleNM: Double {
    let desired = width * latitudeStep * 60 / 4
    let magnitude = pow(10, floor(log10(desired)))
    let units = desired / magnitude
    return magnitude * (units >= 5 ? 5 : (units >= 2 ? 2 : 1))
  }
  public var scalePoints: Double { scaleNM / (latitudeStep * 60) }
}

public enum Corner: String, CaseIterable, Sendable {
  case a = "A"
  case b = "B"
}

public struct ChartSelection: Sendable {
  public private(set) var editing = false
  private var inspectionPoint: Point?
  public private(set) var matches: [Feature] = []

  public init() {}

  public mutating func start(_ chart: inout Snapshot) {
    matches = []
    editing = true
    chart.first = nil
    chart.second = nil
  }

  public mutating func reset(_ chart: inout Snapshot, corner: Corner) {
    switch corner {
    case .a: chart.first = nil
    case .b: chart.second = nil
    }
  }

  public mutating func end(_ chart: inout Snapshot) {
    editing = false
    chart.first = nil
    chart.second = nil
  }

  public mutating func mark(_ chart: inout Snapshot, at point: Point) {
    guard editing else { return }
    if chart.first == nil {
      chart.move(first: true, to: point)
    } else if chart.second == nil {
      chart.move(first: false, to: point)
    }
  }

  public mutating func inspect(_ chart: inout Snapshot, at point: Point, tolerance: Double) {
    inspectionPoint = point
    matches = chart.matches(point, tolerance: tolerance)
    if matches.count == 1, let only = matches.first {
      choose(&chart, feature: only)
    } else {
      chart.selectedID = nil
    }
  }

  public mutating func choose(_ chart: inout Snapshot, feature: Feature) {
    let wasMatch = matches.contains { $0.id == feature.id }
    chart.selectedID = feature.id
    // A crossing feature can begin well outside the downloaded rectangle.
    if wasMatch, let point = inspectionPoint,
      chart.features.contains(where: { $0.id == feature.id }),
      !chart.hasDetail(at: feature.position)
    {
      chart.center = point
    } else {
      chart.center = chart.anchor(feature)
    }
    matches = []
    inspectionPoint = nil
  }
}

extension ChartProjection {
  public func step(_ anchor: Point, _ direction: ChartDirection) -> Point {
    let dx: Double = direction == .east ? 24 : direction == .west ? -24 : 0
    let dy: Double = direction == .south ? 24 : direction == .north ? -24 : 0
    return point(x: x(anchor) + dx * cosine + dy * sine, y: y(anchor) + dy * cosine - dx * sine)
  }

  public func handle(in chart: Snapshot, x: Double, y: Double) -> Corner? {
    let nearest = Corner.allCases.compactMap { corner -> (Corner, Double)? in
      guard let p = corner == .a ? chart.first : chart.second else { return nil }
      let dx = self.x(p) - x
      let dy = self.y(p) - y
      return abs(dx) <= 22 && abs(dy) <= 22 ? (corner, hypot(dx, dy)) : nil
    }.min { $0.1 < $1.1 }
    return nearest?.0
  }
}

extension Snapshot {
  public mutating func move(first: Bool, to point: Point) {
    if first { self.first = point } else { second = point }
  }
}

public enum DepartureSection: Hashable, Sendable {
  case conditions, inspect, fuel, details, actions
}

extension StripPosition {
  public var departureSections: [DepartureSection] {
    self == .collapsed ? [.conditions, .inspect] : [.conditions, .fuel, .details, .actions]
  }
}
