import Foundation

extension LegProjection {
  var finiteDistance: Double { hypot(lateral, beyond) }

  func deviation(error: Double) -> String {
    let side: String
    if abs(lateral) <= error + 0.00001 {
      side = "Side uncertain"
    } else {
      let sign = lateral < 0 ? "−" : "+"
      let amount = abs(lateral) / 1852
      let value = amount < 0.005 ? "<0.01" : String(format: "%.2f", amount)
      side = sign + value + (lateral < 0 ? " NM port" : " NM starboard")
    }
    if beyond < -error { return "Before start · " + side }
    if beyond > error { return "Beyond end · " + side }
    return side
  }
}

public struct HelmReadings: Sendable {
  public let target, destination, nextStop: String
  public let range, deviation, eta, turnTime: String
  public let remainingNM: Double?

  public init(
    path: [Point], leg: Int, fix: TripFix?, now: Date, knots: Double?, homeZone: String,
    names: [Int: String] = [:], passed: Bool = false, hold: String? = nil,
    destinationZone: String? = nil, deviationNM: Double = 0.05
  ) {
    let last = path.count - 1
    destination = names[last] ?? "Destination"
    guard leg >= 0, leg < last, let line = Geodesic(path[leg], path[leg + 1]) else {
      target = "—"
      nextStop = "—"
      range = "—"
      deviation = "—"
      eta = "Check route"
      turnTime = "—"
      remainingNM = nil
      return
    }
    target = names[leg + 1] ?? (leg + 1 == last ? destination : "Turn \(leg+1)")
    let stop = ((leg + 1)...last).first { names[$0] != nil } ?? last
    let stopName = names[stop] ?? destination
    guard let fix, fix.reliable(at: now, precise: true) else {
      nextStop = stopName
      range = "—"
      deviation = "—"
      eta = passed ? "Passed" : "Waiting for GPS"
      turnTime = "—"
      remainingNM = nil
      return
    }
    let offset = line.project(fix.point)
    deviation = offset.deviation(error: fix.error)
    range =
      fix.point == line.end
      ? "0.00 NM"
      : Geodesic(fix.point, line.end).map { String(format: "%.2f NM", $0.nm) } ?? "—"
    let timing = TripTiming(homeZone: homeZone, departure: now, knots: knots)
    let reason: String?
    if passed {
      reason = "Passed"
    } else if let hold {
      reason = hold
    } else if deviationNM > 0.05 && offset.finiteDistance + fix.error > 0.05 * 1852 {
      reason = "ETA needs a match within 0.05 NM"
    } else if abs(offset.beyond) > fix.error
      || offset.finiteDistance + fix.error > deviationNM * 1852
    {
      reason = "Check position on leg"
    } else if TurnTracker.overlaps(path, except: leg, fix: fix) {
      reason = "Check position on selected leg"
    } else if timing.knots == nil {
      reason = "Set trip speed"
    } else if timing.homeZone == nil {
      reason = "Choose home clock"
    } else {
      reason = nil
    }

    // Along-leg progress is measured only on the selected segment. Direct
    // range to the bend is a separate reading, never a proposed shortcut.
    let toTurn = line.meters - offset.along
    var toStop = toTurn
    var total = toTurn
    for i in (leg + 1)..<last {
      guard let segment = Geodesic(path[i], path[i + 1]) else {
        total = .infinity
        break
      }
      total += segment.meters
      if i < stop { toStop = total }
    }
    remainingNM = reason == nil && total.isFinite ? total / 1852 : nil
    func arrival(_ meters: Double) -> Date? {
      guard let knots = timing.knots else { return nil }
      let instant = now + meters / 1852 / knots * 3600
      return instant >= .distantPast && instant <= .distantFuture ? instant : nil
    }
    guard reason == nil, let end = arrival(total) else {
      eta = reason ?? "Time unavailable"
      turnTime = "—"
      nextStop = stopName
      return
    }
    // Round display only, so small inverse-solution residuals cannot
    // turn an exact hour into the preceding minute.
    func display(_ date: Date) -> Date {
      Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded())
    }
    let local =
      destinationZone
      ?? {
        let choices = PortZone.candidates(path[last])
        return choices.count == 1 ? choices[0] : nil
      }()
    let home = timing.crossingTime(display(end))
    if let local, TimeZone(identifier: local) != nil, local != homeZone {
      let other = TripTiming(homeZone: local, departure: now, knots: knots)
      eta = home + " · " + local + " " + other.crossingTime(display(end))
    } else {
      eta = home
    }
    turnTime = timing.crossingTime(arrival(toTurn).map(display))
    nextStop = stopName + " · " + timing.crossingTime(arrival(toStop).map(display))
  }
}

extension TripView {
  public var instrumentValues: [(title: String, value: String)] {
    let speed = currentBoat?.speedKnots.map { String(format: "%.1f kn", $0) } ?? "— kn"
    let course =
      currentBoat?.courseTrue.map { String(format: "%03d° true", Int($0.rounded()) % 360) }
      ?? "—° true"
    var values = [("Speed", speed), ("Course", course)]
    if let helm {
      var destination = helm.destination + " · " + helm.eta
      if let underway {
        if let status = underway.status { destination += " · " + status }
        if underway.margin != nil {
          destination += underway.status == nil ? " · Home " : " · Conditional home "
          destination += underway.marginLabel
        }
      }
      values += [
        ("Next", helm.target), ("Range", helm.range), ("Deviation", helm.deviation),
        ("ETA", destination),
      ]
    }
    return values
  }

  public var stackedInstruments: [(title: String, value: String)] {
    let values = instrumentValues
    guard helm != nil else { return values }
    return [values[2], values[3], values[4], values[0], values[1], values[5]]
  }

  public var instrumentSpeech: String {
    var words = stackedInstruments.map { $0.title + " " + $0.value }
    if let guidanceHold {
      words.insert("Reference only · " + guidanceHold, at: min(2, words.count))
    }
    if let fix = currentBoat ?? active?.last {
      words.append(
        "\(Int(max(0,now.timeIntervalSince(fix.time)))) seconds ago, uncertainty \(Int(ceil(fix.error))) metres"
      )
    }
    return words.joined(separator: ", ").replacingOccurrences(of: "—", with: "unavailable")
      .replacingOccurrences(of: " kn", with: " knots").replacingOccurrences(
        of: " NM", with: " nautical miles"
      )
      .replacingOccurrences(of: "°", with: " degrees")
  }
}
