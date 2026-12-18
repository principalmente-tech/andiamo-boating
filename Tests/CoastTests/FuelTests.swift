import Foundation
import Testing

@testable import Coast

private let port = Point(0, 0)
private let stop = Point(18 * 1852 / 6_378_137.0 * 180 / .pi, 0)
private let beyond = Point(stop.lon * 1.25, 0)
private let trip = FuelInputs(rate: "24", reserve: "40", price: "2", currency: "EUR")

private func crossing(
  out: [Point] = [port, stop], back: [Point] = [stop, port], speed: Double? = 9
) -> Schedule {
  Schedule(
    out: out, home: back,
    timing: TripTiming(homeZone: nil, departure: nil, knots: speed))
}

@Test func fuelRoundTrip() throws {
  let burn = FuelEstimate(crossing(), inputs: FuelInputs(rate: "24"))
  #expect(burn.headline == "96 L estimated burn · No reserve set")
  #expect(burn.bring == nil)
  let estimate = FuelEstimate(crossing(), inputs: trip)
  for leg in [estimate.out, estimate.back] {
    #expect(abs(try #require(leg.hours) - 2) < 1e-8)
    #expect(abs(try #require(leg.litres) - 48) < 1e-8)
    #expect(abs(try #require(leg.cost) - 96) < 1e-8)
  }
  #expect(estimate.summary.contains("€192"))
  #expect(estimate.headline.hasPrefix("Fuel to bring · 136 L"))
  let long = FuelEstimate(crossing(back: [stop, beyond, port]), inputs: trip)
  #expect(abs(try #require(long.total.litres) - 120) < 1e-8)
  #expect(abs(try #require(long.total.cost) - 240) < 1e-8)
  #expect(long.headline.hasPrefix("Fuel to bring · 160 L"))
  let saved = try JSONDecoder().decode(FuelEstimate.self, from: JSONEncoder().encode(long))
  #expect(saved == long)
}

@Test func fuelPresentation() throws {
  let hours = crossing(speed: Geodesic(port, stop)!.nm / 2)
  var inputs = trip
  #expect(FuelEstimate(hours, inputs: inputs).headline == "Fuel to bring · 136 L")
  for rate in ["24,03", "24.03"] {
    inputs.rate = rate
    let estimate = FuelEstimate(hours, inputs: inputs)
    #expect(estimate.headline == "Fuel to bring · 137 L rounded up")
    #expect(estimate.arithmetic == "96.12 L burn + 40 L reserve = 136.12 L")
    #expect(estimate.summary.contains("€192.24"))
    #expect(estimate.rows.map(\.title) == ["Outward", "Return", "Round trip"])
    #expect(estimate.rows.first?.spoken.contains("litres") == true)
    #expect(estimate.rows.first?.spoken.contains("hours") == true)
    let blocked = FuelEstimate(hours, inputs: inputs, blocked: true)
    #expect(blocked.headline.contains("Hypothetical"))
    #expect(!blocked.summary.contains("bring"))
    #expect(blocked.rows.allSatisfy { $0.spoken.contains("Hypothetical") })
  }
  inputs.reserve = "0"
  inputs.price = "0"
  let zero = FuelEstimate(hours, inputs: inputs)
  #expect(zero.bring == zero.total.litres)
  #expect(zero.total.cost == 0)
  inputs.currency = ""
  #expect(FuelEstimate(hours, inputs: inputs).total.cost == nil)
  inputs.reserve = ""
  inputs.currency = "GBP"
  #expect(FuelEstimate(hours, inputs: inputs).summary.contains("GBP"))
}

@Test func fuelPartialPaths() {
  for back in [[], [stop], [beyond, port], [stop, beyond]] {
    let path = crossing(back: back)
    let estimate = FuelEstimate(path, inputs: trip)
    #expect(estimate.headline == path.repair)
    #expect(estimate.out.litres != nil)
    #expect((estimate.back.litres != nil) == (back.count > 1))
    #expect(estimate.total.hours == nil && estimate.total.cost == nil && estimate.bring == nil)
  }
  let missing = FuelEstimate(crossing(out: []), inputs: trip)
  #expect(missing.out.hours == nil && missing.back.cost != nil && missing.bring == nil)
  for speed: Double? in [nil, 0, -1, .nan, .infinity, .leastNonzeroMagnitude] {
    let unknown = FuelEstimate(crossing(speed: speed), inputs: trip)
    #expect(unknown.out.hours == nil && unknown.back.litres == nil && unknown.bring == nil)
  }
}

@Test func fuelInvalid() {
  for value in [
    "-1", "nan", "Inf", "0x1p2", ".", "1,2.3", "1 2", String(repeating: "9", count: 500),
  ] {
    var inputs = trip
    inputs.price = value
    let noPrice = FuelEstimate(crossing(), inputs: inputs)
    #expect(inputs.invalid && noPrice.total.cost == nil && noPrice.bring != nil)
    inputs = trip
    inputs.reserve = value
    let noReserve = FuelEstimate(crossing(), inputs: inputs)
    #expect(inputs.invalid && noReserve.total.cost != nil && noReserve.bring == nil)
    inputs = trip
    inputs.rate = value
    let noRate = FuelEstimate(crossing(), inputs: inputs)
    #expect(inputs.invalid && noRate.out.hours != nil && noRate.out.litres == nil)
  }
  #expect(FuelInputs(rate: "0").invalid)
  #expect(!FuelInputs().invalid)
  let huge = "1" + String(repeating: "0", count: 308)
  let overflow = FuelEstimate(crossing(), inputs: FuelInputs(rate: huge))
  #expect(overflow.total.hours != nil && overflow.total.litres == nil)
  #expect(overflow.headline.contains("too large"))
}

@Test func fuelClosingAtLimit() throws {
  func check(_ minute: Int, forecasts: Bool) throws -> FuelEstimate {
    let scene = try DepartureExercise(minute: minute)
    let version = PassageVersion(try #require(scene.book.current))
    var area = scene.area
    if !forecasts { area.forecasts = [] }
    let row = try DeparturePreview(
      scene.book, version: version, timing: try #require(version.timing), areas: [area],
      board: scene.board)
    #expect(row.limit?.canReview == false)
    return FuelEstimate(row, inputs: trip)
  }
  let planned = try check(0, forecasts: true)
  #expect(planned.headline.contains("Fuel to bring"))
  #expect(try check(0, forecasts: false) == planned)
  let affected = try check(30, forecasts: true)
  #expect(affected.headline.hasPrefix("Blocked · Hypothetical"))
  #expect(!affected.summary.contains("bring"))
  #expect(affected.total == planned.total)
  let fold = try #require(ISO8601DateFormatter().date(from: "2026-10-25T00:30:00Z"))
  for offset: Double in [-3600, 3600] {
    let timing = TripTiming(
      homeZone: "Europe/Rome", departure: fold + offset, knots: 9, stay: offset + 3600)
    let schedule = Schedule(out: [port, stop], home: [stop, port], timing: timing)
    #expect(FuelEstimate(schedule, inputs: trip) == FuelEstimate(crossing(), inputs: trip))
  }
}

@Test func fuelPrecisionAtIntegerBoundary() {
  let hours = crossing(speed: Geodesic(port, stop)!.nm / 2)
  let estimate = FuelEstimate(hours, inputs: FuelInputs(rate: "24", reserve: "40.000001"))
  #expect(estimate.headline == "Fuel to bring · 137 L rounded up")
  #expect(estimate.arithmetic?.contains("136.000001 L") == true)
  #expect(FuelInputs(currency: "not a currency").invalid)
}
