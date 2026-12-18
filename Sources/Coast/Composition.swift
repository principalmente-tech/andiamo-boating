import Foundation

public struct DetailPatch: Sendable, Codable, Hashable {
  public let id: UUID
  public let area: Bounds
  public let downloaded: Date?
  public let regions: [Bounds]
  public let features: [Feature]
  let holes: [Bounds]
  public var restrictions = [Feature]()
  public var revisions: [String]? = nil
  var resolutionMetres: Double? = nil
  var sameEditionListings: [Feature]?
  var listingExpiry: Date?
  var listingLoss: Bool?
  public var verified: [Bounds] {
    holes.reduce([area]) { regions, hole in regions.flatMap { $0.removing(hole) } }
  }

  func contains(_ p: Point) -> Bool {
    regions.contains(where: { $0.contains(p) }) && !holes.contains(where: { $0.contains(p) })
  }

  // A complete pier may start and end outside a saved area. Select a point
  // on its verified part without truncating the object's original geometry.
  func anchor(_ feature: Feature) -> Point? {
    if contains(feature.position) { return feature.position }
    for path in feature.paths {
      for (a, b) in zip(path, path.dropFirst()) {
        for region in regions {
          guard let clip = region.interval(a, b) else { continue }
          let p = a.toward(b, fraction: (clip.lowerBound + clip.upperBound) / 2)
          if contains(p) { return p }
        }
      }
    }
    return regions.lazy.map(\.center).first { feature.distance(to: $0) == 0 }
  }
}

extension String {
  fileprivate var searchKey: String {
    folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
}

extension Feature {
  var restrictive: Bool {
    solid || prohibited
      || ["restricted_area", "restriction", "hazard", "obstruction", "wreck", "danger", "rock"]
        .contains(
          kind)
      || (stopRoles.isEmpty && ["no", "private", "restricted"].contains(tags["access"]))
      || tags.keys.contains { $0.contains("restriction") || $0.contains("prohibited") }
  }
}

extension Snapshot {
  public func hasDetail(at p: Point) -> Bool {
    if let detail { return detail.contains { $0.contains(p) } }
    return area?.contains(p) == true && !holes.contains(where: { $0.contains(p) })
  }

  public func lookup(_ name: String) -> [Feature] {
    let query = name.trimmingCharacters(in: .whitespacesAndNewlines).searchKey
    guard !query.isEmpty else { return [] }
    if let names {
      let offsets = Set(names.filter { $0.key.contains(query) }.values.joined())
      return offsets.sorted().compactMap { features.indices.contains($0) ? features[$0] : nil }
    }
    return features.filter { $0.selectable && $0.name?.searchKey.contains(query) == true }
  }

  public func detailDate(_ id: String) -> Date? {
    let matches = detail?.filter { patch in patch.features.contains { $0.id == id } }
    if let matches {
      return (matches.first(where: { $0.contains(center) }) ?? matches.first)?.downloaded
    }
    return features.contains(where: { $0.id == id }) ? downloaded : nil
  }

  public func anchor(_ feature: Feature) -> Point {
    for patch in detail ?? [] where patch.features.contains(feature) {
      if let point = patch.anchor(feature) { return point }
    }
    return feature.position
  }

  public func lostDetail(replacing id: UUID, proposal: Bounds?) -> [Bounds] {
    guard let detail, let target = detail.first(where: { $0.id == id }) else { return [] }
    var lost = target.regions
    if let proposal, proposal.supported {
      lost = lost.flatMap { $0.removing(proposal) }
    }
    for patch in detail where patch.id != id && patch.area.intersects(target.area) {
      for verified in patch.verified {
        lost = lost.flatMap { $0.removing(verified) }
      }
    }
    return lost
  }

  public mutating func combine(_ areas: [SavedArea], now: Date = Date()) {
    let ranked = areas.filter { $0.chart.current(now) }.sorted(by: SavedArea.preferred)
    var patches = [DetailPatch]()
    var chosen = [String: Feature]()
    var gaps = [Bounds]()
    var notices =
      ranked.count == areas.count
      ? [] : ["Some detail unavailable · Check dates and position reference"]
    var conflict = false
    let newest = ranked.first?.chart
    for item in ranked {
      let source = item.chart
      guard let bounds = source.area else { continue }
      notices += source.messages
      var regions = [bounds]
      for hole in source.holes {
        regions = regions.flatMap { $0.removing(hole) }
        if bounds.intersects(hole) {
          gaps.append(
            Bounds(
              west: max(hole.west, bounds.west), south: max(hole.south, bounds.south),
              east: min(hole.east, bounds.east), north: min(hole.north, bounds.north)))
        }
      }
      let own = DetailPatch(
        id: item.id, area: bounds, downloaded: source.downloaded, regions: regions, features: [],
        holes: source.holes)
      for prior in patches where prior.area.intersects(bounds) {
        if source.revisions != ranked.first(where: { $0.id == prior.id })?.chart.revisions {
          conflict = true
        }
        for mask in prior.regions { regions = regions.flatMap { $0.removing(mask) } }
      }
      let patch = DetailPatch(
        id: item.id, area: bounds, downloaded: source.downloaded, regions: regions, features: [],
        holes: source.holes)
      let corrections = ranked.filter { $0.chart.profile.supersedes(source.profile) }
      var visible = [Feature]()
      var restrictions = [Feature]()
      var variants = [Feature]()
      for feature in source.features {
        if let existing = chosen[feature.id], existing != feature { conflict = true }
        let hidden = feature.selectable && patch.anchor(feature) == nil
        if feature.restrictive, hidden || chosen[feature.id] != nil,
          chosen[feature.id] != feature, let anchor = own.anchor(feature),
          !corrections.contains(where: { $0.chart.hasDetail(at: anchor) })
        {
          restrictions.append(feature)
          notices.append("Check older restriction · " + (feature.name ?? feature.kind))
        }
        if hidden {
          if let selected = chosen[feature.id], selected != feature,
            selected.paths == feature.paths,
            !feature.stopRoles.isEmpty,
            patches.contains(where: {
              $0.revisions == source.revisions && $0.features.contains(selected)
            })
          {
            variants.append(feature)
          }
          continue
        }
        visible.append(feature)
        if chosen[feature.id] == nil { chosen[feature.id] = feature }
      }
      patches.append(
        DetailPatch(
          id: item.id, area: bounds, downloaded: source.downloaded, regions: regions,
          features: visible, holes: source.holes, restrictions: restrictions,
          revisions: source.revisions, resolutionMetres: source.profile.resolutionMetres,
          sameEditionListings: variants, listingExpiry: source.expires,
          listingLoss: source.messages.contains(listingGap)))
    }
    for patch in patches {
      for region in patch.regions { gaps = gaps.flatMap { $0.removing(region) } }
    }
    if conflict { notices.insert("Saved charts differ · Check overlapping detail", at: 0) }
    var seen = Set<String>()
    messages = notices.filter { seen.insert($0).inserted }
    area = newest?.area
    downloaded = newest?.downloaded
    revisions = newest?.revisions ?? []
    issue = newest?.issue
    expires = newest?.expires
    request = newest?.request
    layers = newest?.layers
    detail = patches
    holes = gaps
    features = chosen.values.sorted { $0.id < $1.id }
    var index = [String: [Int]]()
    for (offset, feature) in features.enumerated() where feature.selectable {
      if let name = feature.name { index[name.searchKey, default: []].append(offset) }
    }
    names = index
    validateView()
  }
}

extension Snapshot {
  public func disagreements(at point: Point, tolerance: Double) -> [Feature] {
    guard let detail else { return [] }
    return detail.flatMap { patch -> [Feature] in
      guard patch.area.contains(point), !patch.holes.contains(where: { $0.contains(point) }) else {
        return []
      }
      return patch.restrictions.filter { $0.distance(to: point) <= tolerance }.map {
        Feature(
          id: patch.id.uuidString + "/" + $0.id, kind: $0.kind, name: $0.name, paths: $0.paths,
          tags: $0.tags, parts: $0.parts)
      }
    }
  }
}
