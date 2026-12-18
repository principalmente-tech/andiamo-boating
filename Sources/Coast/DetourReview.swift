import Foundation

extension WarningBoard {
  public func forDetour(at time: Date) -> Self {
    advanced(to: time)
  }
}

extension TripView {
  public var deviationStatus: String {
    guard let trip = active, let section = trip.guidance else { return "" }
    let distance = displacement.map { String(format: "%.1f m", $0) } ?? "Position unavailable"
    return [
      section.target, distance, "Limit \(trip.deviationNM) NM", deviationMuted ? "Muted" : nil,
    ]
    .compactMap { $0 }.joined(separator: " · ")
  }
}

extension FollowCheck {
  public var decisions: [String: LegIssue] { pending.merging(pendingBack) { first, _ in first } }

  public func comparison(to old: GuidedSection) -> [String] {
    let previous = Array(old.route.path.dropFirst(old.leg + 1))
    let proposed = Array(route.path.dropFirst())
    let retained = zip(previous.reversed(), proposed.reversed()).prefix { $0 == $1 }.count
    let original = Schedule(out: Array(old.route.path.dropFirst(old.leg)), home: [], timing: timing)
    let target = route.path.count > 2 ? "Turn 1" : route.destination
    func travel(_ value: Schedule) -> String {
      let distance = value.outNM.map { String(format: "%.2f NM", $0) } ?? "Distance unknown"
      let duration = value.outSeconds.map { String(format: "%.0f min", $0 / 60) } ?? "Time unknown"
      return distance + " · " + duration
    }
    var lines = [
      "Original from leg start · " + travel(original),
      "Proposed from boat · " + travel(schedule) + " · First target " + target,
    ]
    for (index, point) in previous.dropLast(retained).enumerated() {
      lines.append("Omit point \(old.leg+index+2) · " + point.minutes)
    }
    for (index, point) in proposed.enumerated() {
      let kind = index < proposed.count - retained ? "Add" : "Keep"
      let bend = route.generated.contains(index + 1) ? " generated bend" : ""
      lines.append("\(kind)\(bend) · " + point.minutes)
    }
    if active.canReview, !returnBlocked, let home = schedule.home {
      lines.append("Home · " + timing.label(home) + " · " + schedule.marginLabel)
    }
    let fuel = FuelEstimate(
      schedule, inputs: route.boat.fuel, blocked: !active.canReview || returnBlocked)
    if let burn = fuel.out.litres {
      if fuel.total.litres != nil && !returnBlocked {
        lines.append(fuel.summary)
      } else {
        lines.append(String(format: "Approach · %.2f L burn", burn))
        if let reserve = fuel.inputs.reserveLitres, (burn + reserve).isFinite {
          lines.append(String(format: "With reserve · %.0f L", ceil(burn + reserve)))
        }
      }
    }
    return lines
  }
}

extension FollowCheck {
  public func detourConditions(original: FollowRoute, areas: [SavedArea], now: Date) throws
    -> [String]
  {
    let saved = TripTiming(
      homeZone: original.zone, departure: original.projectedDeparture,
      knots: original.knots, stay: original.stay, deadline: original.deadline,
      stopZone: original.destinationZone)
    let old = Schedule(
      out: original.path, home: original.back, timing: saved,
      designatedHome: original.returnEndpoint)
    func samples(_ route: FollowRoute, _ timing: TripTiming, _ schedule: Schedule) throws
      -> SeaPassage
    {
      try SeaPassage(
        out: route.path, back: route.back, timing: timing, schedule: schedule,
        boat: route.boat, areas: areas, now: now)
    }
    let previous = try samples(original, saved, old)
    let current = try samples(route, timing, schedule)
    var result = [String]()
    for part in [CrossingPart.out, .stop, .back] {
      let earlier = previous[part].samples
      for (i, sample) in current[part].samples.enumerated() {
        try Task.checkCancellation()
        let same =
          earlier.indices.contains(i) && earlier[i].point == sample.point
          && earlier[i].time == sample.time && earlier[i].nm == sample.nm
        let label = part == .out ? "Approach" : part.rawValue
        result.append(label + (same ? " · Same sample" : " · Changed sample"))
        result.append(contentsOf: sample.details(timing))
      }
    }
    return result
  }
}
