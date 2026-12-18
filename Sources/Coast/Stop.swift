import Foundation

/// An explicit, independently supplied confirmation applies only to the named
/// service, listing and validity interval. No OSM tag constructs this evidence.
struct ServiceConfirmation: Sendable {
  let listing: Feature
  let service: String
  let valid: DateInterval
}

public struct Stop: Identifiable, Hashable, Sendable {
  public let id, name: String
  public let point: Point
  public let feature: Feature?
  public let gem: Gem?
  public let overview, reference: Bool
  public let aliases, roles: [String]
  public let details: [String]
  public let waterCandidate: Point?
  public var preferredWater: Point? { feature != nil || gem?.listingID == nil ? gem?.water : nil }
  public let summary: String
  public let listingIDs: [String]
  let listings: [Feature]

  init(gem: Gem) {
    id = "gem/" + gem.id.uuidString
    name = gem.name
    point = gem.point
    feature = nil
    self.gem = gem
    overview = false
    reference = false
    aliases = []
    roles = ["Private gem"]
    details = gem.listingID == nil ? [] : ["Linked listing changed or unavailable"]
    waterCandidate = gem.listingID == nil ? point : nil
    summary = "Private gem"
    listingIDs = []
    listings = []
  }

  init(
    _ item: Feature, point: Point, downloaded: Date?, others: [Feature] = [],
    restrictions: [Feature] = [], gem: Gem? = nil, overview: Bool = false,
    confirmations: [ServiceConfirmation] = [], now: Date = Date()
  ) {
    id = item.id
    self.point = point
    self.feature = item
    self.gem = gem
    self.overview = overview
    self.reference = overview || item.kind == "reference"
    let mapped = [item] + others
    listings = mapped
    listingIDs = Array(Set(mapped.map(\.id))).sorted()
    let categories = mapped.flatMap(\.stopRoles).unique
    let names = mapped.flatMap(\.placeNames).unique
    let fallback =
      reference
      ? (item.tags["place"] ?? item.tags["natural"] ?? item.kind) : categories.first ?? "place"
    name = names.first ?? "Unnamed " + fallback.lowercased()
    aliases = Array(names.dropFirst())
    roles =
      (reference ? [fallback.capitalized + " · Reference"] : categories)
      + (gem == nil ? [] : ["Private gem"])
    let marine = mapped.contains(where: \.marineFuel)
    summary = roles.map { role in
      guard role == "Fuel" else { return role }
      return marine ? "Marine fuel mapped" : "Fuel mapped · boat access unknown"
    }.joined(separator: " · ")

    let water = categories.contains("Mooring buoy") || categories.contains("Anchorage")
    waterCandidate =
      water && !reference && item.paths == [[point]]
        && !categories.contains("Restaurant") && !categories.contains("Beach")
        && ["mooring", "anchorage", "mooring_buoy", "listing"].contains(item.kind)
        && !(mapped + restrictions).contains(where: \.restrictive) ? point : nil

    if reference {
      details = ["Use this name to frame a search or download."]
      return
    }
    var lines = mapped.flatMap(\.facilities).unique.map { "Mapped · " + $0 }
    for confirmation in confirmations
    where mapped.contains(confirmation.listing)
      && confirmation.valid.start <= now && now < confirmation.valid.end
      && (confirmation.listing.facilities.contains(confirmation.service)
        || (confirmation.listing.marineFuel && confirmation.service == "Fuel"))
    {
      lines.append("Verified marine service · " + confirmation.service)
    }
    let evidence = mapped + restrictions
    func values(_ keys: [String]) -> [String] {
      evidence.flatMap { feature in keys.compactMap { feature.tags[$0] } }.filter { !$0.isEmpty }
        .unique
    }
    func line(_ label: String, _ keys: [String], unknown: Bool = false) {
      let facts = values(keys)
      if facts.isEmpty {
        if unknown { lines.append(label + " unknown") }
      } else {
        let prefix = facts.count > 1 ? "Conflicting listings · " : ""
        lines.append(prefix + label + " · " + facts.joined(separator: " / "))
      }
    }
    line("Landing", ["landing", "landing:access"], unknown: true)
    line("Boat access", ["boat", "access:boat"], unknown: true)
    line("Site access", ["access"])
    line("Listed hours · local", ["opening_hours"])
    line("Season", ["seasonal", "season"])
    line("From", ["start_date", "seamark:period_start"])
    line("Until", ["end_date", "seamark:period_end"])
    lines.append("Opening now unknown")
    var capacity = ["capacity:boats", "capacity:moorings", "seamark:mooring:capacity"]
    if categories.contains("Marina") || categories.contains("Mooring buoy") {
      capacity.append("capacity")
    }
    line("Mooring capacity", capacity, unknown: true)
    line("Mooring", ["mooring"])
    line("Maximum length", ["maxlength", "maxlength:boat"])
    line("Maximum draught", ["maxdraft", "maxdraught"])
    line(
      "Restrictions",
      [
        "restriction", "seamark:restriction", "seamark:restricted_area:restriction",
        "access:conditional", "boat:conditional", "navigation",
      ], unknown: true)
    if evidence.contains(where: \.prohibited) { lines.append("Navigation prohibited") }
    if evidence.contains(where: \.solid) { lines.append("Mapped obstruction") }
    if !restrictions.isEmpty { lines.append("Unresolved restrictions · Check older chart detail") }
    if let downloaded {
      lines.append("Downloaded " + downloaded.formatted(date: .abbreviated, time: .omitted))
    } else {
      lines.append("Download date unknown")
    }
    details = lines.unique
  }
}

extension [String] {
  fileprivate var unique: [String] {
    var seen = Set<String>()
    return filter { seen.insert($0).inserted }
  }
}

extension Feature {
  var placeNames: [String] {
    var values = [name, tags["name"], tags["seamark:name"]].compactMap { $0 }
    for key in tags.keys.sorted() {
      let root = key.split(separator: ":").first.map(String.init)
      if [
        "name", "alt_name", "loc_name", "official_name", "short_name", "int_name", "old_name",
        "nat_name", "reg_name",
      ].contains(root),
        let value = tags[key]
      {
        values += value.split(separator: ";").map(String.init)
      }
    }
    return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      .unique
  }
}
