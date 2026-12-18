import Foundation

public enum PowerUnit: String, Codable, Sendable, CaseIterable {
  case hp, kW
}

public struct BoatProfile: Identifiable, Codable, Hashable, Sendable {
  public let id: UUID
  public var label, propulsion, make, model: String?
  public var length, beam, loadedDraft, airDraft: Double?
  public var keelMargin, overheadMargin, windLimit, gustLimit, waveLimit: Double?
  public var engineCount: Int?
  public var power: Double?
  public var unit: PowerUnit?
  public var speed, rate, capacity: Double?

  public init(
    id: UUID = UUID(), label: String? = nil, beam: Double? = nil, speed: Double? = nil,
    rate: Double? = nil, capacity: Double? = nil, engineCount: Int? = nil
  ) {
    self.id = id
    self.label = label
    self.beam = beam
    self.speed = speed
    self.rate = rate
    self.capacity = capacity
    self.engineCount = engineCount
  }

  public var displayName: String {
    if let name = label?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    return "Boat " + id.uuidString.prefix(8)
  }

  fileprivate var valid: Bool {
    let dimensions = [length, beam, loadedDraft, airDraft, power, speed, rate, capacity]
    let limits = [keelMargin, overheadMargin, windLimit, gustLimit, waveLimit]
    return limits.compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }
      && dimensions.compactMap { $0 }.allSatisfy { $0.isFinite && $0 > 0 }
      && (engineCount ?? 1) > 0 && (power == nil) == (unit == nil)
  }
}

extension Personal {
  public var boats: [BoatProfile] { boatProfiles ?? [] }

  public mutating func saveBoat(_ boat: BoatProfile) throws {
    guard boat.valid else { throw PlotError.invalid }
    if let index = boats.firstIndex(where: { $0.id == boat.id }) {
      boatProfiles?[index] = boat
    } else {
      boatProfiles = boats + [boat]
    }
  }

  public mutating func deleteBoat(_ id: UUID) {
    boatProfiles?.removeAll { $0.id == id }
  }

  public mutating func changeBoat(from original: BoatProfile?, to update: BoatProfile?) throws {
    guard let id = original?.id ?? update?.id,
      boats.first(where: { $0.id == id }) == original
    else { throw PlotError.stale }
    if let update {
      guard update.id == id else { throw PlotError.invalid }
      try saveBoat(update)
    } else {
      deleteBoat(id)
    }
  }
}

extension Downloads {
  public func changeBoat(from original: BoatProfile?, to update: BoatProfile?) throws -> Personal {
    var next = try latestPersonal()
    try next.changeBoat(from: original, to: update)
    try Task.checkCancellation()
    try savePersonal(next)
    return next
  }
}

public enum BoatField: String, CaseIterable, Sendable {
  case label = "Boat name"
  case speed = "Cruise speed · kn"
  case rate = "All engines combined · L/h"
  case beam = "Beam · m"
  case length = "Length · m"
  case capacity = "Total fuel capacity · L"
  case airDraft = "Air draft · m"
  case overheadMargin = "Overhead margin · m"
  case loadedDraft = "Loaded draft · m"
  case keelMargin = "Under-keel margin · m"
  case windLimit = "Wind limit · kn"
  case gustLimit = "Gust limit · kn"
  case waveLimit = "Overall wave height limit · m"
  case propulsion = "Propulsion"
  case engineCount = "Engine count"
  case make = "Engine make"
  case model = "Engine model"
  case power = "Rated power per engine"

  public var numeric: Bool {
    switch self {
    case .label, .propulsion, .make, .model: false
    default: true
    }
  }

  var allowsZero: Bool {
    [.keelMargin, .overheadMargin, .windLimit, .gustLimit, .waveLimit].contains(self)
  }

  public var spoken: String {
    switch self {
    case .rate: "All engines combined, litres per hour"
    case .speed, .windLimit, .gustLimit: rawValue.replacingOccurrences(of: " · kn", with: ", knots")
    case .capacity: "Total fuel capacity, litres"
    default: rawValue.replacingOccurrences(of: " · m", with: ", metres")
    }
  }
}

public struct BoatEditor: Sendable {
  public let original: BoatProfile?
  private let id: UUID
  public var fields = [BoatField: String]()
  public var unit: PowerUnit?

  public init(_ original: BoatProfile? = nil) {
    self.original = original
    id = original?.id ?? UUID()
    guard let boat = original else { return }
    unit = boat.unit
    fields[.label] = boat.label
    fields[.speed] = boat.speed.map { String($0) }
    fields[.rate] = boat.rate.map { String($0) }
    fields[.beam] = boat.beam.map { String($0) }
    fields[.length] = boat.length.map { String($0) }
    fields[.loadedDraft] = boat.loadedDraft.map { String($0) }
    fields[.airDraft] = boat.airDraft.map { String($0) }
    fields[.keelMargin] = boat.keelMargin.map { String($0) }
    fields[.overheadMargin] = boat.overheadMargin.map { String($0) }
    fields[.windLimit] = boat.windLimit.map { String($0) }
    fields[.gustLimit] = boat.gustLimit.map { String($0) }
    fields[.waveLimit] = boat.waveLimit.map { String($0) }
    fields[.capacity] = boat.capacity.map { String($0) }
    fields[.propulsion] = boat.propulsion
    fields[.engineCount] = boat.engineCount.map { String($0) }
    fields[.make] = boat.make
    fields[.model] = boat.model
    fields[.power] = boat.power.map { String($0) }
  }

  private func value(_ field: BoatField) -> String? {
    guard let value = fields[field]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else { return nil }
    return value
  }

  private func number(_ field: BoatField) -> Double? {
    value(field).flatMap(FuelInputs.number)
  }

  public func error(_ field: BoatField) -> String? {
    guard field.numeric, let text = value(field) else { return nil }
    if field == .engineCount {
      return (Int(text) ?? 0) > 0 ? nil : "Enter a positive whole number or clear the count."
    }
    if field.allowsZero {
      return number(field) == nil ? "Enter zero or more, or clear this field." : nil
    }
    guard let n = number(field), n.isFinite, n > 0 else {
      return "Enter a positive number or clear this field."
    }
    if field == .power && unit == nil { return "Choose hp or kW for the rated power." }
    return nil
  }

  public var profile: BoatProfile? {
    guard BoatField.allCases.allSatisfy({ error($0) == nil }) else { return nil }
    var boat = BoatProfile(
      id: id, label: value(.label), beam: number(.beam), speed: number(.speed), rate: number(.rate),
      capacity: number(.capacity), engineCount: value(.engineCount).flatMap(Int.init))
    boat.length = number(.length)
    boat.loadedDraft = number(.loadedDraft)
    boat.airDraft = number(.airDraft)
    boat.keelMargin = number(.keelMargin)
    boat.overheadMargin = number(.overheadMargin)
    boat.windLimit = number(.windLimit)
    boat.gustLimit = number(.gustLimit)
    boat.waveLimit = number(.waveLimit)
    boat.propulsion = value(.propulsion)
    boat.make = value(.make)
    boat.model = value(.model)
    boat.power = number(.power)
    boat.unit = boat.power == nil ? nil : unit
    return boat
  }
}
