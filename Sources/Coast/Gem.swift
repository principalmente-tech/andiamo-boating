import Foundation

public struct Gem: Identifiable, Hashable, Sendable, Codable {
  public let id: UUID
  public var name: String
  public var note: String
  public var point: Point
  public var water: Point?
  private let schema: Int
  private var link: Link?

  // A move, repurposed identifier or changed berth should separate the two pins.
  // A change to listed hours alone needn't break the association.
  private struct Link: Hashable, Codable, Sendable {
    let id, shape: String
    let roles: [String]
    let identifiers: [String: String]
    init?(_ feature: Feature) {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      guard !feature.stopRoles.isEmpty, let bytes = try? encoder.encode(feature.paths) else {
        return nil
      }
      id = feature.id
      shape = digest(bytes)
      roles = feature.stopRoles.sorted()
      identifiers = feature.identifiers
    }
  }

  public init(
    name: String, point: Point, note: String = "", listing: Feature? = nil, water: Point? = nil
  ) {
    id = UUID()
    schema = 1
    self.name = name
    self.point = point
    self.note = note
    self.water = water
    link = listing.flatMap(Link.init)
  }

  var listingID: String? { link?.id }

  func belongs(to feature: Feature, at anchor: Point) -> Bool {
    guard let link, link.id == feature.id, anchor == point else { return false }
    return link == Link(feature)
  }

  fileprivate mutating func validate(previous: Gem?) throws {
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard schema == 1, !name.isEmpty, point.valid, water?.valid != false else {
      throw CoastError.invalid
    }
    if let previous, previous.point != point {
      link = nil
      water = nil
    }
  }
}

extension Feature {
  var identifiers: [String: String] {
    tags.filter { key, _ in
      [
        "ref", "wikidata", "wikipedia", "operator", "phone", "website", "addr:housenumber",
        "addr:street",
      ].contains(key)
        || key.hasPrefix("ref:") || key.contains("berth") || key.contains("mooring")
        || key.hasSuffix(":ref")
    }
  }
}

extension Personal {
  public var gems: [Gem] { gemRecords ?? [] }

  public mutating func saveGem(_ value: Gem) throws {
    var records = gems
    var copy = value
    let index = records.firstIndex { $0.id == copy.id }
    try copy.validate(previous: index.map { records[$0] })
    if let index { records[index] = copy } else { records.append(copy) }
    gemRecords = records
  }

  public mutating func deleteGem(_ id: UUID) {
    gemRecords?.removeAll { $0.id == id }
  }
}
