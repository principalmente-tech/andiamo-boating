import Foundation

public enum BayGroup: String, CaseIterable, Sendable {
  case matches = "Matches"
  case pending = "Checking water"
  case unknown = "Time unknown"
  case outside = "Over maximum"
}

public struct BayHit: Identifiable, Sendable {
  public var id: String { stop.id }
  public let stop: Stop
  public let nm: Double
}

public struct BayScope: Sendable {
  public static let categories = [
    "Marina", "Anchorage", "Beach", "Restaurant", "Fuel", "Mooring buoy", "Marine service",
    "Private gem",
  ]
  public private(set) var bounds: Bounds
  private var opening: String?
  public var all = false
  public var roles = Set<String>()
  public var maximum: Int?
  public init(bounds: Bounds, opening: String? = nil) {
    self.bounds = bounds
    self.opening = opening
  }
  public mutating func capture(_ bounds: Bounds) {
    self.bounds = bounds
    all = false
    opening = nil
  }
  public func search(_ index: StopIndex) -> [BayHit] {
    index.stops.compactMap { stop -> BayHit? in
      guard !Task.isCancelled, !stop.reference,
        all || stop.id == opening || bounds.contains(stop.point),
        roles.isEmpty || !roles.isDisjoint(with: stop.roles)
      else { return nil }
      return BayHit(stop: stop, nm: Geodesic(bounds.center, stop.point)?.nm ?? 0)
    }.sorted { ($0.nm, $0.id) < ($1.nm, $1.id) }
  }
  public func group(nm: Double?, knots: Double?) -> BayGroup {
    guard let nm, let knots, knots > 0, (nm / knots * 60).isFinite else { return .unknown }
    if let maximum, nm / knots * 60 > Double(maximum) { return .outside }
    return .matches
  }
}
