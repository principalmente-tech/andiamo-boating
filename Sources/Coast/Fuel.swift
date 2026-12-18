import Foundation

public struct FuelInputs: Codable, Hashable, Sendable {
  public var rate, reserve, price, currency: String

  public init(rate: String = "", reserve: String = "", price: String = "", currency: String = "") {
    self.rate = rate
    self.reserve = reserve
    self.price = price
    self.currency = currency
  }

  public static func number(_ text: String) -> Double? {
    let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ",", with: ".")
    guard token.allSatisfy({ "0123456789.eE+-".contains($0) }),
      let value = Double(token), value.isFinite, value.sign == .plus
    else { return nil }
    // Double can parse a tiny, nonzero decimal as zero. Never turn that into an explicit zero.
    if value == 0
      && token.prefix(while: { $0 != "e" && $0 != "E" }).contains(where: {
        "123456789".contains($0)
      })
    {
      return nil
    }
    return value
  }

  public var litresPerHour: Double? { Self.number(rate).flatMap { $0 > 0 ? $0 : nil } }
  public var reserveLitres: Double? { Self.number(reserve) }
  public var pricePerLitre: Double? { Self.number(price) }
  private static let currencies = Set(Locale.Currency.isoCurrencies.map(\.identifier)).subtracting([
    "XXX", "XTS",
  ])
  public var code: String? {
    let value = currency.uppercased()
    return Self.currencies.contains(value) ? value : nil
  }
  public var invalid: Bool {
    (!rate.isEmpty && litresPerHour == nil) || (!reserve.isEmpty && reserveLitres == nil)
      || (!price.isEmpty && pricePerLitre == nil) || (!currency.isEmpty && code == nil)
  }

  public var summary: String {
    [
      rate.isEmpty ? "Rate unknown" : rate + " L/h for all engines",
      reserve.isEmpty ? "No reserve set" : reserve + " L reserve",
      price.isEmpty ? "No price set" : price + " per litre",
      currency.isEmpty ? "No currency set" : currency.uppercased(),
    ].joined(separator: " · ")
  }
}

public struct FuelLeg: Codable, Hashable, Sendable {
  public let hours, litres, cost: Double?

  fileprivate init(_ time: Double?, inputs: FuelInputs) {
    func product(_ amount: Double?, _ factor: Double?) -> Double? {
      guard let amount, let factor else { return nil }
      let value = amount * factor
      return value.isFinite && (value > 0 || factor == 0) ? value : nil
    }
    hours = time.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    litres = product(hours, inputs.litresPerHour)
    cost = product(litres, inputs.code == nil ? nil : inputs.pricePerLitre)
  }
}

public struct FuelEstimate: Codable, Hashable, Sendable {
  public let inputs: FuelInputs
  public let out, back, total: FuelLeg
  public let bring: Double?
  public let blocked: Bool
  public let repair: String?

  public init(_ row: DeparturePreview, inputs: FuelInputs) {
    self.init(row.schedule, inputs: inputs, blocked: row.headline != nil)
  }

  public init(_ schedule: Schedule, inputs: FuelInputs, blocked: Bool = false) {
    self.inputs = inputs
    self.blocked = blocked
    repair = schedule.repair
    out = FuelLeg(schedule.outSeconds.map { $0 / 3600 }, inputs: inputs)
    back = FuelLeg(schedule.homeSeconds.map { $0 / 3600 }, inputs: inputs)
    var hours: Double?
    if repair == nil, let first = out.hours, let second = back.hours {
      hours = first + second
    }
    total = FuelLeg(hours, inputs: inputs)
    if let burn = total.litres, let reserve = inputs.reserveLitres, (burn + reserve).isFinite {
      bring = burn + reserve
    } else {
      bring = nil
    }
  }
}

private func digits(_ value: Double) -> String {
  if value.rounded() == value { return String(format: "%.0f", value) }
  let compact = String(format: "%.12g", value)
  // A hidden fraction above a whole litre would make the upward rounding look wrong.
  return Double(compact) == value.rounded(.down) ? String(value) : compact
}

private func money(_ cost: Double, _ code: String) -> String {
  let value = cost > 0 && cost < 0.01 ? digits(cost) : String(format: "%.2f", cost)
  let amount = value.hasSuffix(".00") ? String(value.dropLast(3)) : value
  return code == "EUR" ? "€" + amount : amount + " " + code
}

public struct FuelRow: Equatable, Sendable {
  public let title, reading, spoken: String

  fileprivate init(_ title: String, leg: FuelLeg, inputs: FuelInputs, blocked: Bool) {
    self.title = title
    func line(spoken: Bool) -> String {
      var parts = [String]()
      if blocked { parts.append("Hypothetical") }
      if let hours = leg.hours {
        parts.append(digits(hours) + (spoken ? " hours" : " h"))
      } else {
        parts.append("Moving time unknown")
      }
      if let litres = leg.litres {
        parts.append(digits(litres) + (spoken ? " litres" : " L"))
        if let cost = leg.cost, let code = inputs.code {
          parts.append(money(cost, code))
        } else if inputs.code != nil && inputs.pricePerLitre != nil {
          parts.append("Cost outside numeric limits")
        }
      } else if leg.hours != nil && inputs.litresPerHour != nil {
        parts.append("Burn outside numeric limits")
      }
      return parts.joined(separator: " · ")
    }
    reading = line(spoken: false)
    spoken = title + " · " + line(spoken: true)
  }
}

extension FuelEstimate {
  public var rows: [FuelRow] {
    var legs = [("Outward", out), ("Return", back)]
    if repair == nil { legs.append(("Round trip", total)) }
    return legs.map { FuelRow($0.0, leg: $0.1, inputs: inputs, blocked: blocked) }
  }

  public var headline: String {
    let prefix = blocked ? "Blocked · Hypothetical · " : ""
    if let repair { return prefix + repair }
    guard total.hours != nil else {
      return prefix + "Enter a valid speed for fuel"
    }
    guard let burn = total.litres else {
      return prefix
        + (inputs.litresPerHour == nil
          ? "Enter a combined fuel rate" : "Burn too large or too small")
    }
    guard let bring else {
      let reason =
        inputs.reserve.isEmpty
        ? "No reserve set" : inputs.reserveLitres == nil ? "Check reserve" : "Sum too large"
      return prefix + digits(burn) + " L estimated burn · " + reason
    }
    let whole = bring.rounded(.up)
    let label = blocked ? "Blocked · Hypothetical total" : "Fuel to bring"
    return label + " · " + digits(whole) + " L" + (whole == bring ? "" : " rounded up")
  }

  public var arithmetic: String? {
    guard let burn = total.litres, let reserve = inputs.reserveLitres, let bring else { return nil }
    return (blocked ? "Hypothetical · " : "") + digits(burn) + " L burn + " + digits(reserve)
      + " L reserve = " + digits(bring) + " L"
  }

  public var summary: String {
    var parts = [headline]
    if let arithmetic { parts.append(arithmetic) }
    if let cost = total.cost, let code = inputs.code {
      parts.append("Running cost " + money(cost, code))
    }
    return parts.joined(separator: " · ")
  }
}
