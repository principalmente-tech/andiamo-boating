import Foundation

public enum WarningFamily: String, Codable, CaseIterable, Sendable {
  case navigation = "Navigation"
  case weather = "Weather"
}
public enum WarningGap: String, Error, Codable, Sendable {
  case invalid = "Unrecognized bulletin"
  case incomplete = "Partial bulletin"
  case stale = "Check overdue"
  case expired = "Bulletin expired"
  case offline = "Offline"
  case failed = "Check failed"
  case unsupported = "Outside verified service"
  case limited = "Request limit reached"
  case missing = "Not checked"
  case unauthorized = "Access denied"
  case timeout = "Check timed out"
  case review = "Review uncertain reports"
  case storage = "Saved check unavailable"
  case online = "Online only"
  case horizon = "Dates partly unchecked"
}
public enum NoticeKind: String, Codable, Sendable { case navigation, closure, marine, regional }
public enum NoticeAction: String, Codable, Sendable { case issue, update, cancel }
public enum NoticeShape: Hashable, Codable, Sendable {
  case point(Point)
  case line([Point])
  case polygon([[Point]])
  var paths: [[Point]] {
    switch self {
    case .point(let p): return [[p]]
    case .line(let path): return [path]
    case .polygon(let rings): return rings
    }
  }
  func intersects(_ b: Bounds) -> Bool {
    // Clip segments against both slabs, including an exact edge contact.
    func crosses(_ a: Point, _ z: Point) -> Bool {
      var lo = 0.0
      var hi = 1.0
      for (v, d, minV, maxV) in [
        (a.lon, z.lon - a.lon, b.west, b.east), (a.lat, z.lat - a.lat, b.south, b.north),
      ] {
        if d == 0 {
          if v < minV || v > maxV { return false }
          continue
        }
        let x = (minV - v) / d
        let y = (maxV - v) / d
        lo = max(lo, min(x, y))
        hi = min(hi, max(x, y))
      }
      return lo <= hi
    }
    var inside = false
    let c = b.center
    for path in paths {
      guard let first = path.first, var previous = path.last else { continue }
      if b.contains(first) { return true }
      if case .line = self { previous = first }
      for p in path {
        if crosses(previous, p) { return true }
        if (p.lat > c.lat) != (previous.lat > c.lat),
          c.lon < p.lon + (previous.lon - p.lon) * (c.lat - p.lat) / (previous.lat - p.lat)
        {
          inside.toggle()
        }
        previous = p
      }
    }
    if case .polygon = self { return inside }
    return false
  }
}
public struct Notice: Hashable, Codable, Identifiable, Sendable {
  public var authority, series, identifier: String
  public var issued, start: Date
  public var end: Date?
  public var kind: NoticeKind
  public var title, wording, scope, credit: String
  public var shapes: [NoticeShape]
  public var action: NoticeAction
  public var references: [String]
  public var retainUntil: Date?
  public internal(set) var downloaded: Date
  public internal(set) var review = false
  var root: String?
  func key(_ value: String) -> String {
    [authority, series, value].map { "\($0.utf8.count):\($0)" }.joined()
  }
  public var id: String { root ?? key(identifier) }
  public var endedAt: Date? { action == .cancel ? start : end }
  public var family: WarningFamily { kind == .regional || kind == .marine ? .weather : .navigation }
  public init(
    authority: String, series: String, identifier: String, issued: Date, start: Date, end: Date?,
    kind: NoticeKind, title: String, wording: String, scope: String, credit: String,
    shapes: [NoticeShape] = [], action: NoticeAction = .issue, references: [String] = [],
    retainUntil: Date? = .distantFuture
  ) {
    self.authority = authority
    self.series = series
    self.identifier = identifier
    self.issued = issued
    self.start = start
    self.end = end
    self.kind = kind
    self.title = title
    self.wording = wording
    self.scope = scope
    self.credit = credit
    self.shapes = shapes
    self.action = action
    self.references = references
    self.retainUntil = retainUntil
    downloaded = issued
  }
  public func intersects(_ bounds: Bounds) -> Bool { shapes.contains { $0.intersects(bounds) } }
  public var bounds: Bounds? {
    let points = shapes.flatMap(\.paths).flatMap { $0 }
    guard let p = points.first else { return nil }
    return points.reduce(Bounds(p, p)) {
      Bounds(
        west: min($0.west, $1.lon), south: min($0.south, $1.lat), east: max($0.east, $1.lon),
        north: max($0.north, $1.lat))
    }
  }
}
struct Bulletin: Sendable {
  let notices: [Notice]
  let gap: WarningGap?
  let issued, until: Date?
  let completeBounds: Bounds?
  // Omission has force only for a documented full replacement of this exact series.
  let superseding: (authority: String, series: String)?
  init(
    notices: [Notice], gap: WarningGap? = .incomplete, issued: Date? = nil, until: Date? = nil,
    completeBounds: Bounds? = nil, superseding: (authority: String, series: String)? = nil
  ) {
    self.superseding = superseding
    self.completeBounds = completeBounds
    self.notices = notices
    self.gap = gap
    self.issued = issued
    self.until = until
  }
}
typealias WarningFetch = @Sendable (URL) async throws -> WarningResponse
struct WarningResponse: Sendable {
  let data: Data
  let media: String
  let modified: Date?
  init(data: Data, media: String, modified: Date? = nil) {
    self.data = data
    self.media = media
    self.modified = modified
  }
}
