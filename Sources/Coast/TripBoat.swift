import Foundation

public enum TripBoatField: String, CaseIterable, Codable, Sendable {
  case airDraft, overheadMargin, loadedDraft, keelMargin
  case windLimit, gustLimit, waveLimit
  case speed, length, beam, rate

  public var allowsZero: Bool {
    [.keelMargin, .overheadMargin, .windLimit, .gustLimit, .waveLimit].contains(self)
  }

  func parse(_ input: String) -> Double? {
    guard let number = FuelInputs.number(input), allowsZero || number > 0 else { return nil }
    return number
  }

  public var title: String {
    switch self {
    case .airDraft: "Air draft"
    case .loadedDraft: "Loaded draft"
    case .keelMargin: "Under-keel margin"
    case .overheadMargin: "Overhead margin"
    case .windLimit: "Wind limit"
    case .gustLimit: "Gust limit"
    case .waveLimit: "Overall wave height limit"
    case .speed: "Speed over ground"
    case .length: "Length"
    case .beam: "Beam"
    case .rate: "Consumption · All engines"
    }
  }

  public var unit: String {
    switch self {
    case .speed, .windLimit, .gustLimit: "kn"
    case .length, .beam, .airDraft, .loadedDraft, .keelMargin, .overheadMargin, .waveLimit: "m"
    case .rate: "L/h"
    }
  }

  public var spokenUnit: String {
    switch self {
    case .speed, .windLimit, .gustLimit: "knots"
    case .length, .beam, .airDraft, .loadedDraft, .keelMargin, .overheadMargin, .waveLimit: "metres"
    case .rate: "litres per hour"
    }
  }

  func value(_ profile: BoatProfile?) -> Double? {
    switch self {
    case .airDraft: profile?.airDraft
    case .loadedDraft: profile?.loadedDraft
    case .keelMargin: profile?.keelMargin
    case .overheadMargin: profile?.overheadMargin
    case .windLimit: profile?.windLimit
    case .gustLimit: profile?.gustLimit
    case .waveLimit: profile?.waveLimit
    case .speed: profile?.speed
    case .length: profile?.length
    case .beam: profile?.beam
    case .rate: profile?.rate
    }
  }
}

public struct TripBoat: Codable, Hashable, Sendable {
  public var profile: BoatProfile?
  public var fuel = FuelInputs()
  // A deliberate clear is a trip choice too, even when the profile is incomplete.
  fileprivate var manual: Set<TripBoatField> = []

  fileprivate var entries: [TripBoatField: String]?
  fileprivate(set) var sketchSpeed: Double?

  public init() {}

  fileprivate func entry(_ field: TripBoatField) -> String {
    if manual.contains(field) { return entries?[field] ?? "" }
    return field.value(profile).map { String($0) } ?? ""
  }

  public func value(_ field: TripBoatField) -> Double? {
    if field == .rate { return fuel.litresPerHour }
    return field.parse(entry(field))
  }

  fileprivate mutating func set(_ field: TripBoatField, _ text: String?) {
    if let text {
      manual.insert(field)
      if entries == nil { entries = [:] }
      entries?[field] = text
    } else {
      manual.remove(field)
      entries?[field] = nil
      if entries?.isEmpty == true { entries = nil }
    }
  }

  mutating func copyWeather(from boat: TripBoat) {
    for field in [TripBoatField.windLimit, .gustLimit, .waveLimit] {
      set(field, boat.manual.contains(field) ? boat.entry(field) : nil)
    }
  }

  public func inherited(_ field: TripBoatField) -> Bool {
    !manual.contains(field) && field.value(profile) != nil
  }

  public var inheritedSpeed: Bool { inherited(.speed) }
  public var inheritedBeam: Bool { inherited(.beam) }
  public var inheritedRate: Bool { inherited(.rate) }

  public mutating func overrideSpeed() { manual.insert(.speed) }
  public mutating func overrideBeam() { manual.insert(.beam) }
  public mutating func overrideRate() { manual.insert(.rate) }

  public func speedNotice(_ speed: String) -> String? {
    guard inheritedRate, let cruise = profile?.speed, let knots = FuelInputs.number(speed),
      knots > 0, knots != cruise
    else { return nil }
    return
      "Trip \(speed) kn · Boat cruise \(cruise) kn · Still using \(fuel.rate) L/h for all engines"
  }
}

extension PassageVersion {
  var boatSpeed: String {
    (timing == nil ? boat.sketchSpeed : timing?.knots).map { String($0) } ?? ""
  }
}

public struct BoatReview: Sendable {
  public let original: TripBoat
  public let originalSpeed: String
  public let originalWidth: PassageWidth
  public var boat: TripBoat
  public private(set) var speed: String
  private var beam: String
  fileprivate var passageID, generation: UUID?

  public init(_ trip: Voyage, proposed: BoatProfile?) {
    let version = PassageVersion(trip)
    self.init(boat: version.boat, speed: version.boatSpeed, width: trip.width, proposed: proposed)
    passageID = trip.id
    generation = trip.work?.generation
  }

  public init(boat: TripBoat, speed: String, width: PassageWidth, proposed: BoatProfile?) {
    original = boat
    originalSpeed = speed
    originalWidth = width
    self.boat = boat
    self.boat.profile = proposed
    self.speed = speed
    beam = width.beam.map { String($0) } ?? ""
    let same = proposed?.id == boat.profile?.id
    for field in TripBoatField.allCases {
      // Opening an unchanged profile must preserve the origin of existing trip values.
      if same && !boat.inherited(field) && field.value(proposed) == nil { continue }
      if same, boat.inherited(field), let supplied = field.value(proposed),
        supplied == field.value(boat.profile), field.parse(current(field)) == supplied
      {
        continue
      }
      let tripEntry =
        boat.manual.contains(field) || (!boat.inherited(field) && !current(field).isEmpty)
      if tripEntry && (same || field.value(proposed) == nil) {
        keep(field)
      } else {
        restore(field)
      }
    }
  }

  public func current(_ field: TripBoatField) -> String {
    switch field {
    case .speed: originalSpeed
    case .beam: originalWidth.beam.map { String($0) } ?? ""
    case .rate: original.fuel.rate
    default: original.entry(field)
    }
  }

  public func supplied(_ field: TripBoatField) -> String {
    field.value(boat.profile).map { String($0) } ?? ""
  }

  public func value(_ field: TripBoatField) -> String {
    switch field {
    case .speed: speed
    case .beam: beam
    case .rate: boat.fuel.rate
    default: boat.entry(field)
    }
  }

  public mutating func restore(_ field: TripBoatField) {
    edit(field, supplied(field))
    boat.set(field, nil)
  }

  public mutating func keep(_ field: TripBoatField) {
    edit(field, current(field))
  }

  public mutating func edit(_ field: TripBoatField, _ value: String) {
    boat.manual.insert(field)
    switch field {
    case .speed: speed = value
    case .beam: beam = value
    case .rate: boat.fuel.rate = value
    default: boat.set(field, value)
    }
  }

  public func valid(_ field: TripBoatField) -> Bool {
    let entry = value(field)
    return entry.isEmpty || field.parse(entry) != nil
  }

  public var valid: Bool {
    TripBoatField.allCases.allSatisfy(valid) && width != nil && !boat.fuel.invalid
  }

  public var width: PassageWidth? {
    guard valid(.beam) else { return nil }
    return try? PassageWidth(beam: FuelInputs.number(beam), extra: originalWidth.extra)
  }
}

extension Personal {
  public mutating func applyBoat(_ change: BoatReview) throws {
    guard let i = activeIndex, plans[i].id == change.passageID,
      plans[i].work?.generation == change.generation,
      change.original == PassageVersion(plans[i]).boat,
      change.originalWidth == plans[i].width
    else { throw PlotError.stale }
    guard change.valid, let width = change.width else { throw PlotError.invalid }
    let trip = plans[i]
    var work = trip.work ?? PassageWork()
    let sides = Set(Course.allCases.filter { trip.hasDraft($0) || !trip.selection($0).isEmpty })
    work.beginEdit([.out, .home], previousWidth: trip.width)
    var boat = change.boat
    let speed = FuelInputs.number(change.speed)
    if let time = trip.timing {
      boat.sketchSpeed = nil
      work.draftTime = TripTiming(
        homeZone: time.homeZone, departure: time.departure, knots: speed, stay: time.stay,
        deadline: time.deadline, stopZone: time.stopZone, origin: time.origin, stop: time.stop)
    } else {
      boat.sketchSpeed = speed
    }
    work.draftBoat = boat
    work.draftWidth = width
    for side in sides { work.drafts[side] = trip.path(side) }
    work.paired = !trip.path(.home).isEmpty && !trip.path(.out).isEmpty
    plans[i].work = work
  }
}
