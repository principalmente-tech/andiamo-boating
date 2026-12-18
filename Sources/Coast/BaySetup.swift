import Foundation

public struct BaySetup: Sendable {
  public private(set) var diversion: DetourDestination?
  public let original: PassageVersion?
  public let selected: Bool
  public private(set) var start, home: Point?
  public var clock: DepartureEntry
  public var dated: Bool
  public var speed: String { didSet { if speed != oldValue { boat.overrideSpeed() } } }
  public var stay: String
  public var boat: TripBoat
  public var width: PassageWidth
  public var rebuild = false
  public var zones = [Point: String]()
  public var fresh: Bool { rebuild || original?.out.first != start }
  public var standard: Bool {
    diversion == nil && start != nil && home == start && (original?.out.first ?? start) == start
  }
  public var timing: TripTiming {
    if let diversion { return diversion.timing }
    return TripTiming(
      homeZone: clock.zone, departure: dated ? clock.instant : nil, knots: FuelInputs.number(speed),
      stay: FuelInputs.number(stay).map { $0 * 60 }, deadline: clock.limit, origin: start)
  }
  public var invalid: Bool {
    (dated && timing.departure == nil) || (clock.deadline != nil && timing.deadline == nil)
      || (!speed.isEmpty && timing.knots == nil) || (!stay.isEmpty && timing.stay == nil)
      || boat.fuel.invalid
  }
  public var plannedLeave: Date? {
    guard let original, start == original.out.last else { return nil }
    return Schedule(out: original.out, home: original.back, timing: original.timing).leave
  }

  init(_ trip: Voyage?, selected: Bool, now: Date) {
    self.selected = selected
    let version = trip.map { PassageVersion($0, selected: selected) }
    original = version
    start = version?.out.first
    home = (version?.back.last ?? start) == start ? start : nil
    speed = version?.boatSpeed ?? ""
    stay = version?.timing?.stay.map { String($0 / 60) } ?? ""
    boat = version?.boat ?? TripBoat()
    width = version?.width ?? PassageWidth()
    clock = DepartureEntry(version?.timing, now: now)
    dated = version?.timing?.departure != nil
    if let timing = version?.timing, timing.stop == version?.out.last,
      let point = timing.stop, let zone = timing.stopZone
    {
      zones[point] = zone
    }
    if let origin = version?.timing?.origin, origin != home { clock.zone = nil }
  }

  public init(_ diversion: DetourDestination) {
    self.init(nil, selected: false, now: diversion.now)
    self.diversion = diversion
    start = diversion.start
    home = diversion.home
    boat = diversion.original.boat
    width = diversion.original.width
    rebuild = true
    clock = DepartureEntry(diversion.timing, now: diversion.now)
  }

  public mutating func chooseHome(_ point: Point) {
    home = point
    if original?.timing?.origin != point {
      clock.zone = nil
    } else {
      clock.zone = original?.timing?.homeZone
    }
  }
  public mutating func moveStart(_ point: Point) {
    if start == nil { chooseHome(point) }
    if start != point { dated = false }
    start = point
  }
  public mutating func depart(_ instant: Date) {
    dated = true
    clock.pick(instant)
  }
  public mutating func apply(_ boat: TripBoat, speed: String, width: PassageWidth) {
    self.speed = speed
    self.boat = boat
    self.width = width
  }
}
