import Foundation

/// Independent roles. The original chart symbol still takes precedence.
struct StopTags {
  let tags: [String: String]
  let kind: String
  let craft: Set<Substring>
  init(_ tags: [String: String], kind: String = "") {
    self.tags = tags
    self.kind = kind
    craft = Set(tags["seamark:small_craft_facility:category"]?.split(separator: ";") ?? [])
  }

  var marina: Bool {
    kind == "marina" || tags["leisure"] == "marina" || tags["harbour"] == "marina"
      || tags["seamark:harbour:category"] == "marina" || tags["seamark:type"] == "marina"
  }

  var anchorage: Bool {
    kind == "anchorage" || tags["seamark:type"] == "anchorage"
      || tags["waterway"] == "anchorage" || tags["anchorage"] == "yes"
  }

  var buoy: Bool {
    kind == "mooring_buoy" || tags["seamark:type"] == "mooring_buoy"
      || tags["mooring"] == "buoy" || tags["buoy"] == "mooring"
      || tags["seamark:mooring:category"] == "buoy"
      || tags["seamark:mooring:category"] == "mooring_buoy"
      || tags["seamark:buoy_special_purpose:category"] == "mooring"
      || craft.contains("mooring_buoy")
  }

  var marineFuel: Bool {
    !craft.isDisjoint(with: ["fuel", "fuel_station", "diesel", "petrol", "gasoline"])
      || tags["seamark:type"] == "bunker_station"
      || tags["waterway"] == "fuel" || tags["amenity"] == "boat_fuel"
      || tags["fuel:marine"] == "yes"
      || tags["fuel:boat"] == "yes" || tags["boat:fuel"] == "yes"
      || (tags["amenity"] == "fuel"
        && ["boat", "motorboat", "access:boat"].contains {
          ["yes", "designated"].contains(tags[$0])
        })
      || (marina && tags["fuel"] == "yes")
  }

  var facilities: [String] {
    var result = [String]()
    let marine =
      marina || tags["seamark:type"] == "small_craft_facility"
      || tags["waterway"] == "boatyard" || tags["boat"] == "yes"
    if craft.contains("electricity") || (marine && tags["electricity"] == "yes") {
      result.append("Shore power")
    }
    if !craft.isDisjoint(with: ["water", "water_tap", "drinking_water"])
      || tags["waterway"] == "water_point"
      || (marine
        && (tags["drinking_water"] == "yes" || tags["water_point"] == "yes"
          || tags["amenity"] == "water_point" || tags["amenity"] == "drinking_water"))
    {
      result.append("Water")
    }
    if !craft.isDisjoint(with: ["pump_out", "pumpout", "sewage_pump_out"])
      || tags["waterway"] == "sanitary_dump_station" || tags["pump_out"] == "yes"
      || (marine
        && (tags["sanitary_dump_station"] == "yes" || tags["amenity"] == "sanitary_dump_station"))
    {
      result.append("Pump-out")
    }
    if !craft.isDisjoint(with: ["crane", "boat_lift", "travellift", "hoist", "lifting_crane"])
      || tags["waterway"] == "boat_lift" || tags["boat_lift"] == "yes"
      || (marine && tags["crane"] == "yes")
    {
      result.append("Boat lift")
    }
    if craft.contains("slipway") || tags["leisure"] == "slipway"
      || tags["slipway"] == "yes" || tags["waterway"] == "slipway"
    {
      result.append("Slipway · Ramp")
    }
    if !craft.isDisjoint(with: ["repair", "repairs", "engine_repair", "boat_repair", "boatyard"])
      || ["boat_repair", "boatbuilder", "boat_builder"].contains(tags["craft"])
      || tags["service:boat:repair"] == "yes" || tags["boat_repair"] == "yes"
      || (marine && tags["repair"] == "yes")
    {
      result.append("Boat repairs")
    }
    if craft.contains("chandler") || tags["shop"] == "chandler" || tags["shop"] == "ship_chandler" {
      result.append("Chandler")
    }
    if tags["waterway"] == "boatyard" { result.append("Boatyard") }
    if tags["shop"] == "boat" { result.append("Boat shop") }
    return result
  }

  var roles: [String] {
    var result = [String]()
    if marina { result.append("Marina") }
    if anchorage { result.append("Anchorage") }
    if kind == "beach" || tags["natural"] == "beach" { result.append("Beach") }
    if kind == "restaurant" || tags["amenity"] == "restaurant" { result.append("Restaurant") }
    if kind == "fuel" || tags["amenity"] == "fuel" || marineFuel { result.append("Fuel") }
    if buoy { result.append("Mooring buoy") }
    if kind == "marine_service" || !facilities.isEmpty { result.append("Marine service") }
    return result
  }

  var optionalKind: String? {
    if let role = roles.first { return role.lowercased().replacingOccurrences(of: " ", with: "_") }
    if tags["name"] != nil
      && (tags["place"] != nil
        || ["bay", "cape", "strait", "peninsula", "headland"].contains(tags["natural"]))
    {
      return "reference"
    }
    return nil
  }
}

extension Feature {
  public var stopRoles: [String] {
    if id.hasPrefix("unresolved/") || id.hasPrefix("pm/") { return [] }
    return StopTags(tags, kind: kind).roles
  }
  public var marineFuel: Bool { StopTags(tags, kind: kind).marineFuel }
  public var facilities: [String] { StopTags(tags, kind: kind).facilities }
}

let listingGap = "Place listings incomplete · Update the area"
let listingRevision = " · Places v1"

extension DetailPatch {
  public var listingsIncomplete: Bool {
    listingLoss == true || !holes.isEmpty || revisions?.last?.hasSuffix(listingRevision) != true
  }
}

extension Snapshot {
  public var listingsIncomplete: Bool {
    if messages.contains(listingGap) || !holes.isEmpty { return true }
    if let detail { return detail.isEmpty || detail.contains(where: \.listingsIncomplete) }
    return revisions.last?.hasSuffix(listingRevision) != true
  }
}
