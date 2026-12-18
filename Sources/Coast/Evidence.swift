import Foundation

extension Feature {
  /// Legacy charts only identified rings by closure. New WKB preserves the
  /// distinction between a closed line, an island and an interior ring.
  public var polygons: [[[Point]]] {
    guard let parts else {
      let rings = paths.filter { $0.count >= 4 && $0.first == $0.last }
      return rings.isEmpty ? [] : [rings]
    }
    var offset = 0
    var result = [[[Point]]]()
    for n in parts {
      guard n >= 0, max(1, n) <= paths.count - offset else { return [] }
      if n > 0 { result.append(Array(paths[offset..<(offset + n)])) }
      offset += max(n, 1)
    }
    return result
  }
  public var positions: [Point] { paths.compactMap { $0.count == 1 ? $0.first : nil } }
  public var lines: [[Point]] {
    if parts?.allSatisfy({ $0 == 0 }) == true { return paths.filter { $0.count >= 2 } }
    let rings = polygons.flatMap { $0 }
    return paths.filter { $0.count >= 2 && !rings.contains($0) }
  }

  public var solid: Bool {
    !id.hasPrefix("pm/")
      && ["coastline", "land", "pier", "breakwater", "groyne", "seawall", "quay", "dam"].contains(
        kind)
  }
  public var prohibited: Bool {
    if tags["navigation"] == "no" { return true }
    for key in ["seamark:restricted_area:restriction", "seamark:restriction", "restriction"] {
      if let value = tags[key],
        value.split(separator: ";").contains(where: {
          ["entry_prohibited", "navigation_prohibited"].contains($0)
        })
      {
        return true
      }
    }
    return false
  }
  public var uncertaintyMetres: Double {
    for key in ["uncertainty:m", "seamark:positional_accuracy", "accuracy"] {
      if let value = tags[key], let metres = Double(value), metres.isFinite && metres >= 0 {
        return metres
      }
    }
    return 0
  }
  public var direction: ClosedRange<Double>? {
    guard let a = Double(tags["bearing:from"] ?? ""), let b = Double(tags["bearing:to"] ?? ""),
      (0...360).contains(a), (0...360).contains(b), a != b
    else { return nil }
    return a...(b < a ? b + 360 : b)
  }
  public var chartFacts: [String] {
    var text = [String]()
    func datum(for key: String) -> String? {
      let surface = tags[key] ?? tags["seamark:vertical_datum"]
      return surface.flatMap {
        ["LAT", "MLLW", "MSL", "HAT", "MHWS", "MHW", "MLW", "survey geoid"].contains($0) ? $0 : nil
      }
    }
    let reference = datum(for: "depth:datum")
    func value(_ keys: [String]) -> Double? {
      for key in keys {
        if let raw = tags[key], let n = Double(raw), n.isFinite { return n }
      }
      return nil
    }
    if let metres = value([
      "seamark:sounding:depth", "seamark:depth_contour:depth", "seamark:rock:depth",
      "seamark:wreck:depth", "seamark:obstruction:depth", "depth",
    ]) {
      if let reference {
        text.append(
          metres < 0
            ? "Drying height · \(-metres) m above \(reference)"
            : "Depth · \(metres) m below \(reference)")
      } else {
        text.append("Depth reference unknown")
      }
    } else if kind == "depth_contour" || kind == "sounding" || tags["depth"] != nil {
      text.append(reference == nil ? "Depth reference unknown" : "Depth unavailable")
    }
    if let height = value(["seamark:light:height", "seamark:height", "height"]) {
      if let reference = datum(for: "height:datum") {
        text.append("Height · \(height) m above \(reference)")
      } else {
        text.append("Height reference unknown")
      }
    }
    var sectors = Set<Int>()
    for key in tags.keys where key.hasPrefix("seamark:light:") {
      let fields = key.split(separator: ":")
      if fields.count == 4, let index = Int(fields[2]), index > 0 { sectors.insert(index) }
    }
    for index in [0] + sectors.sorted() {
      let prefix = index == 0 ? "seamark:light:" : "seamark:light:\(index):"
      let label = index == 0 ? "" : "Light \(index) · "
      for (key, title, unit) in [
        ("colour", "Colour", ""), ("character", "Character", ""), ("group", "Group", ""),
        ("period", "Period", " s"), ("range", "Nominal range", " NM"),
        ("sector_start", "Sector starts", "° true"), ("sector_end", "Sector ends", "° true"),
      ] where index != 0 || !unit.isEmpty {
        if let fact = tags[prefix + key], !fact.isEmpty {
          text.append(label + title + " · " + fact + (Double(fact) == nil ? "" : unit))
        }
      }
    }
    for (key, label) in [
      ("seamark:restricted_area:restriction", "Restriction"),
      ("seamark:restricted_area:category", "Area"),
      ("access", "Access"), ("opening_hours", "Hours"), ("start_date", "From"),
      ("end_date", "Until"),
      ("seamark:rock:water_level", "Water level"), ("seamark:wreck:category", "Wreck"),
      ("survey:date", "Survey"), ("survey:method", "Method"),
    ] {
      if let fact = tags[key], !fact.isEmpty {
        text.append(label + " · " + fact.replacingOccurrences(of: "_", with: " "))
      }
    }
    if prohibited { text.append("Navigation prohibited") }
    if id.hasPrefix("unresolved/") { text.append("Earlier edition · Unresolved restriction") }
    if let direction, prohibited {
      text.append(
        "From \(direction.lowerBound)° to \(direction.upperBound.truncatingRemainder(dividingBy:360))° true clockwise"
      )
    }
    text.append(
      uncertaintyMetres > 0
        ? "Position uncertainty · \(uncertaintyMetres) m" : "Position uncertainty unknown")
    if tags["start_date"] == nil && tags["end_date"] == nil { text.append("Validity unknown") }
    return text
  }
}

/// Only supplied by a qualified importer. Download time alone cannot
/// establish lineage or resolve incompatible vertical references.
public struct EditionProfile: Codable, Hashable, Sendable {
  public var horizontal = "CRS84"
  public var vertical: String?
  public var epoch: Double?
  public var lineage: String?
  public var correction: Int?
  public var resolutionMetres: Double?
  public var accuracyMetres: Double?
  public init() {}
  var supported: Bool { ["CRS84", "WGS84", "EPSG:4326"].contains(horizontal) }
  func supersedes(_ old: Self) -> Bool {
    guard supported, old.supported, vertical == old.vertical, epoch == old.epoch,
      lineage != nil, lineage == old.lineage, let correction, let previous = old.correction,
      correction > previous
    else { return false }
    return resolutionMetres ?? .infinity <= old.resolutionMetres ?? .infinity
      && accuracyMetres ?? .infinity <= old.accuracyMetres ?? .infinity
  }
}

extension Snapshot {
  var profile: EditionProfile { editionProfile ?? EditionProfile() }
  func current(_ now: Date) -> Bool {
    profile.supported && (expires ?? .distantFuture) > now && (issue ?? .distantPast) <= now
  }
}

extension SavedArea {
  static func preferred(_ lhs: SavedArea, _ rhs: SavedArea) -> Bool {
    let a = lhs.chart.profile
    let b = rhs.chart.profile
    let l = (a.resolutionMetres ?? .infinity, a.accuracyMetres ?? .infinity)
    let r = (b.resolutionMetres ?? .infinity, b.accuracyMetres ?? .infinity)
    if l != r { return l < r }
    if a.lineage != nil, a.lineage == b.lineage, a.correction != b.correction {
      return (a.correction ?? -1) > (b.correction ?? -1)
    }
    return (lhs.chart.issue ?? lhs.chart.downloaded ?? .distantPast, lhs.id.uuidString)
      > (rhs.chart.issue ?? rhs.chart.downloaded ?? .distantPast, rhs.id.uuidString)
  }
}

public struct EvidencePatch: Sendable {
  public let id: UUID
  public let regions, holes: [Bounds]
  public let features: [Feature]
  public let revisions: [String]
  public let conflict: Bool
  public let supplemental: Bool
}

public struct ChartEvidence: Sendable {
  public let patches: [EvidencePatch]

  public init(areas: [SavedArea], now: Date) {
    var result = [EvidencePatch]()
    let ranked = areas.filter { $0.chart.current(now) }.sorted(by: SavedArea.preferred)
    for source in ranked {
      if Task.isCancelled { break }
      let chart = source.chart
      guard let box = chart.area else { continue }
      let originals = chart.features.filter { !$0.id.hasPrefix("pm/") }
      let essential = originals.contains { feature in
        if feature.kind == "land" { return !feature.polygons.isEmpty }
        guard feature.kind == "coastline" else { return false }
        return feature.paths.contains { path in
          zip(path, path.dropFirst()).contains { a, b in a != b && box.interval(a, b) != nil }
        }
      }
      var regions = chart.holes.reduce([box]) { remainder, hole in
        remainder.flatMap { $0.removing(hole) }
      }
      for prior in result where !prior.supplemental {
        for mask in prior.regions { regions = regions.flatMap { $0.removing(mask) } }
      }
      guard !regions.isEmpty else { continue }
      if !essential { continue }
      let known = Set(originals)
      var retained = [EvidencePatch]()
      for other in ranked where other.id != source.id {
        guard let overlap = other.chart.area, overlap.intersects(box),
          !chart.profile.supersedes(other.chart.profile)
        else { continue }
        let shared = regions.compactMap { region -> Bounds? in
          let rectangle = Bounds(
            west: max(overlap.west, region.west), south: max(overlap.south, region.south),
            east: min(overlap.east, region.east), north: min(overlap.north, region.north))
          return rectangle.valid && rectangle.west < rectangle.east ? rectangle : nil
        }
        let effective = other.chart.holes.reduce(shared) { remainder, hole in
          remainder.flatMap { $0.removing(hole) }
        }
        guard !effective.isEmpty else { continue }
        let barriers = other.chart.features.filter {
          ($0.restrictive || $0.clearance != nil || $0.clearanceGap != nil)
            && !$0.id.hasPrefix("pm/")
        }
        guard
          barriers.contains(where: { feature in
            guard !known.contains(feature), let extent = feature.footprint else { return false }
            return effective.contains(where: extent.intersects)
          })
        else { continue }
        retained.append(
          EvidencePatch(
            id: other.id, regions: effective, holes: other.chart.holes + chart.holes,
            features: barriers, revisions: other.chart.revisions, conflict: true, supplemental: true
          ))
      }
      result.append(
        EvidencePatch(
          id: source.id, regions: regions, holes: chart.holes, features: originals,
          revisions: chart.revisions, conflict: !retained.isEmpty, supplemental: false))
      result += retained
    }
    // An isolated obstruction can block even where no usable coast
    // exists. It must never turn the rest of the gap into checked water.
    let covered = result.filter { !$0.supplemental }.flatMap(\.regions)
    for item in ranked {
      guard let box = item.chart.area else { continue }
      let mask = item.chart.holes + covered
      let regions = mask.reduce([box]) { rest, hole in rest.flatMap { $0.removing(hole) } }
      guard !regions.isEmpty else { continue }
      let barriers = item.chart.features.filter {
        ($0.restrictive || $0.clearance != nil || $0.clearanceGap != nil) && !$0.id.hasPrefix("pm/")
      }
      guard !barriers.isEmpty else { continue }
      result.append(
        EvidencePatch(
          id: item.id, regions: regions, holes: item.chart.holes, features: barriers,
          revisions: item.chart.revisions, conflict: false, supplemental: true))
    }
    patches = result
  }
}

extension Snapshot {
  /// Missing or changed prohibitions in a new extract may be mapping
  /// disagreement. Keep the source version until a comparable correction.
  func retainingRestrictions(from old: Snapshot?) throws -> Snapshot {
    guard let old, let area, let downloaded, old.current(downloaded),
      !profile.supersedes(old.profile), let prior = old.area, area.intersects(prior)
    else { return self }
    let common = Bounds(
      west: max(area.west, prior.west), south: max(area.south, prior.south),
      east: min(area.east, prior.east), north: min(area.north, prior.north))
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    var next = self
    var ids = Set(features.map(\.id))
    let present = Set(features)
    for item in old.features
    where item.prohibited || ["restriction", "restricted_area"].contains(item.kind) {
      guard !present.contains(item), let extent = item.footprint, common.intersects(extent) else {
        continue
      }
      let unresolved = item.id.hasPrefix("unresolved/")
      let key = unresolved ? item.id : "unresolved/" + digest(try encoder.encode(item))
      guard ids.insert(key).inserted else { continue }
      var tags = item.tags
      if !unresolved { tags["previous:revision"] = old.revisions.last }
      next.features.append(
        Feature(
          id: key, kind: item.kind, name: item.name, paths: item.paths, tags: tags,
          parts: item.parts))
    }
    if next.features.count > features.count {
      next.messages.append("Chart editions disagree · Earlier restrictions retained")
    }
    return next
  }
}
