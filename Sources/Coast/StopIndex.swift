import Foundation

public struct StopHit: Identifiable, Hashable, Sendable {
  public var id: String { stop.id }
  public let stop: Stop
  public let nm: Double
  public let reason: String?
  fileprivate let group, tier: Int
  public var section: String { ["In view", "Elsewhere on this phone", "Overview only"][group] }
}

extension String {
  fileprivate var foldedStop: String {
    folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")
    )
    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

private struct Words: Sendable {
  let names, categories, latin: [String]
  let note: String?
  init(_ stop: Stop) {
    names = ([stop.name] + stop.aliases + [stop.gem?.name].compactMap { $0 }).map(\.foldedStop)
    categories = (stop.roles + (stop.feature?.facilities ?? [])).map { $0.foldedStop + "s" }
    note = stop.gem?.note.foldedStop
    latin = names.compactMap { name in
      guard !name.utf8.allSatisfy({ $0 < 128 }) else { return nil }
      return name.applyingTransform(.toLatin, reverse: false)?.foldedStop
    }
  }
  func match(_ text: String) -> (Int, String?)? {
    if text.isEmpty || names.contains(text) { return (0, nil) }
    if names.contains(where: { $0.contains(text) })
      || categories.contains(where: { $0.contains(text) })
    {
      return (1, nil)
    }
    if note?.contains(text) == true { return (1, "Matches private note") }
    if latin.contains(where: { $0.contains(text) }) { return (2, "Approximate spelling") }
    return nil
  }
}

// Use only exact source geometry and conservative name normalization for
// cross-identifier matches. Search folding and transliteration are too broad.
private struct Identity: Hashable {
  let name, kind: String
  let roles: [String]
  let paths: [[Point]]
  let parts: [Int]?
  let identifiers: [String: String]
  init?(_ feature: Feature) {
    guard let local = feature.name, !local.isEmpty,
      !feature.stopRoles.contains("Mooring buoy"), feature.tags["berth"] == nil,
      feature.tags["seamark:type"] != "berth", feature.tags["mooring"] == nil,
      !feature.restrictive, !feature.solid
    else { return nil }
    name = local.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !name.isEmpty else { return nil }
    kind = feature.kind
    roles = feature.stopRoles
    paths = feature.paths
    parts = feature.parts
    identifiers = feature.identifiers
  }
}

private struct Listing {
  let feature: Feature
  let point: Point
  let downloaded: Date?
  var others: [Feature] = []
  var restrictions: [Feature] = []
}

public struct StopIndex: Sendable {
  public let stops: [Stop]
  private let words: [Words]
  private var regions = [Bounds]()
  private var partial = [Bounds]()
  private var unavailable = false

  public init(snapshot: Snapshot, gems: [Gem], now: Date = Date()) {
    var listings = [String: Listing]()
    var variants = [Feature]()
    var restrictions = [Feature]()
    let patches: [DetailPatch]
    if let detail = snapshot.detail {
      patches = detail
    } else if let area = snapshot.area, snapshot.current(now) {
      patches = [
        DetailPatch(
          id: UUID(), area: area, downloaded: snapshot.downloaded,
          regions: snapshot.holes.reduce([area]) { rest, hole in rest.flatMap { $0.removing(hole) }
          }, features: snapshot.features, holes: snapshot.holes, revisions: snapshot.revisions)
      ]
    } else {
      patches = []
    }
    unavailable =
      snapshot.area != nil || !patches.isEmpty
      || snapshot.messages.contains { $0.contains("unavailable") }
    for patch in patches where (patch.listingExpiry ?? .distantFuture) > now {
      regions += patch.regions
      if patch.listingsIncomplete || snapshot.messages.contains(listingGap) {
        partial += patch.regions
      }
      variants += patch.sameEditionListings ?? []
      restrictions += patch.restrictions
      for item in patch.features {
        if Task.isCancelled { break }
        guard item.kind == "reference" || !item.stopRoles.isEmpty, let point = patch.anchor(item)
        else { continue }
        if let known = listings[item.id] {
          if known.feature != item, known.feature.paths == item.paths { variants.append(item) }
        } else {
          listings[item.id] = Listing(feature: item, point: point, downloaded: patch.downloaded)
        }
      }
    }
    for feature in variants { listings[feature.id]?.others.append(feature) }
    for item in restrictions { listings[item.id]?.restrictions.append(item) }
    var identities = [Identity: String]()
    var linked = [String: Gem]()
    for gem in gems {
      guard let id = gem.listingID, let listing = listings[id], linked[id] == nil,
        gem.belongs(to: listing.feature, at: listing.point)
      else { continue }
      linked[id] = gem
    }
    // Prefer a linked record as representative to keep its saved identity.
    let sorted = listings.keys.sorted {
      (linked[$0] == nil ? 1 : 0, $0) < (linked[$1] == nil ? 1 : 0, $1)
    }
    var result = [Stop]()
    for id in sorted {
      if Task.isCancelled { break }
      guard let listing = listings[id], let identity = Identity(listing.feature) else { continue }
      if let first = identities[identity], linked[id] == nil {
        listings[first]?.others += [listing.feature] + listing.others
        listings[first]?.restrictions += listing.restrictions
        listings[id] = nil
      } else {
        identities[identity] = id
      }
    }
    for id in sorted {
      if Task.isCancelled { break }
      guard let listing = listings[id] else { continue }
      result.append(
        Stop(
          listing.feature, point: listing.point, downloaded: listing.downloaded,
          others: listing.others, restrictions: listing.restrictions, gem: linked[id]))
    }
    let joined = Set(linked.values.map(\.id))
    result += gems.filter { !joined.contains($0.id) }.map { Stop(gem: $0) }
    for item in Overview.features where item.kind == "port" {
      result.append(Stop(item, point: item.position, downloaded: nil, overview: true))
    }
    var search = [Words]()
    for item in result {
      if Task.isCancelled { break }
      search.append(Words(item))
    }
    stops = search.count == result.count ? result : []
    words = search
  }

  public func coverage(_ bounds: Bounds) -> String {
    if regions.isEmpty && unavailable { return "Saved detail unavailable · Update the area" }
    let nearby = regions.filter(bounds.intersects)
    if nearby.isEmpty { return "No detail here · Download the area" }
    if partial.contains(where: bounds.intersects)
      || !nearby.reduce([bounds], { rest, box in rest.flatMap { $0.removing(box) } }).isEmpty
    {
      return "Partial listings · Download or update the area"
    }
    return "Saved listings · Some places may be unmapped"
  }

  public func search(query: String, bounds: Bounds) -> [StopHit] {
    let text = query.foldedStop
    var results = [StopHit]()
    for (stop, words) in zip(stops, words) {
      if Task.isCancelled { return [] }
      let group = stop.overview ? 2 : bounds.contains(stop.point) ? 0 : 1
      guard !text.isEmpty || (group == 0 && !stop.reference), let (tier, reason) = words.match(text)
      else { continue }
      let distance = Geodesic(bounds.center, stop.point)?.nm ?? 0
      results.append(StopHit(stop: stop, nm: distance, reason: reason, group: group, tier: tier))
    }
    return results.sorted { ($0.group, $0.tier, $0.nm, $0.id) < ($1.group, $1.tier, $1.nm, $1.id) }
  }
}
