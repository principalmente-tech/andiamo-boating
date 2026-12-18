import Foundation

public struct TideTurn: Hashable, Sendable {
  public let date: Date
  public let high: Bool
  public let metres: Double
  public let reliable: Bool
}

public enum Harmonics {
  public static let range =
    Date(timeIntervalSince1970: 1_577_836_800)..<Date(timeIntervalSince1970: 1_924_992_000)

  // Coefficients in degrees, D = days since 1899-12-31 12 UTC / 10,000.
  typealias Polynomial = SIMD4<Double>
  private static let moon = Polynomial(270.434164, 131763.965268, -0.0000850, 0.000000039)
  private static let sun = Polynomial(279.696678, 9856.473354, 0.00002267, 0)
  private static let perigee = Polynomial(334.329556, 1114.040803, -0.0007739, -0.00000026)
  private static let node = Polynomial(-259.183275, 529.539222, -0.0001557, -0.000000050)
  private static let perihelion = Polynomial(281.220844, 0.470684, 0.0000339, 0.000000070)
  private static let lunarTime = Polynomial(180, 3_600_000, 0, 0) + sun - moon
  static let principals: [(String, Polynomial)] = [
    ("M2", 2 * lunarTime),
    ("K1", lunarTime + moon + angle(90)),
    ("N2", 2 * lunarTime - moon + perigee),
    ("O1", lunarTime - moon - angle(90)),
    ("P1", lunarTime + moon - 2 * sun - angle(90)),
    ("Q1", lunarTime - 2 * moon + perigee - angle(90)),
    ("K2", 2 * (lunarTime + moon)),
    ("S2", 2 * (lunarTime + moon - sun)),
  ]

  private static func angle(_ degrees: Double) -> Polynomial { Polynomial(degrees, 0, 0, 0) }

  struct Satellite: Sendable {
    fileprivate let delta: Polynomial
    let ratio: Double
    let factor: Int
    init(_ p: Double, _ n: Double, _ s: Double, _ phase: Double, _ ratio: Double, _ factor: Int) {
      delta = p * perigee + n * node + s * perihelion + angle(phase)
      self.ratio = ratio
      self.factor = factor
    }
  }

  private struct Term {
    let amplitude: Double
    let phase: Polynomial
    init(_ amplitude: Double, _ degrees: Polynomial) {
      self.amplitude = amplitude
      phase = degrees * (.pi / 180)
    }
  }

  // Sum nodal sidebands directly so both their changing amplitude and changing
  // phase enter the analytic derivative used to isolate turning points.
  private struct Series {
    var terms: [Term] = []
    let curvatureLimit: Double

    init?(_ station: TideStation) {
      guard station.basis == .greenwichUTCHarmonicZero, station.point.valid,
        abs(station.point.lat) >= 5
      else { return nil }
      let sine = sin(station.point.lat * .pi / 180)
      let scale = [1, 0.36309 * (1 - 5 * sine * sine) / sine, 2.59808 * sine]
      terms.reserveCapacity(64)
      for (code, argument) in principals {
        guard let wave = station.waves[code], (0...20).contains(wave.amplitude),
          (0...360).contains(wave.lag), let offsets = satellites[code]
        else { return nil }
        let phase = argument - angle(wave.lag)
        terms.append(Term(wave.amplitude, phase))
        for offset in offsets {
          terms.append(
            Term(wave.amplitude * offset.ratio * scale[offset.factor], phase + offset.delta))
        }
      }
      // All expanded frequencies are below 13 radians/day. Allow also for
      // their slow drift in the second derivative bound.
      curvatureLimit = terms.reduce(0) { $0 + abs($1.amplitude) * 170 }
    }

    func value(_ unix: Double, slope: Bool = false) -> Double {
      let d = (unix / 86400 + 25567.5) / 10000
      var sum = 0.0
      for term in terms {
        let q = term.phase
        let phase = ((q.w * d + q.z) * d + q.y) * d + q.x
        if slope {
          let rate = ((3 * q.w * d + 2 * q.z) * d + q.y) / 10000
          sum -= term.amplitude * rate * sin(phase)
        } else {
          sum += term.amplitude * cos(phase)
        }
      }
      return sum
    }
  }

  public static func height(_ station: TideStation, at instant: Date) -> Double? {
    guard range.contains(instant), !Task.isCancelled else { return nil }
    return Series(station)?.value(instant.timeIntervalSince1970)
  }

  public static func turns(_ station: TideStation, in interval: Range<Date>) -> [TideTurn] {
    let span = interval.clamped(to: range)
    guard !span.isEmpty, span.upperBound.timeIntervalSince(span.lowerBound) <= 4 * 86400,
      let series = Series(station), series.curvatureLimit > 0
    else { return [] }
    var events = [TideTurn]()
    var budget = 20000
    func search(_ left: Double, _ right: Double) {
      guard budget > 0, !Task.isCancelled else { return }
      budget -= 1
      let mid = (left + right) / 2
      let half = (right - left) / 2
      let slope = series.value(mid, slope: true)
      // The slope cannot cross zero anywhere in this interval.
      if abs(slope) > series.curvatureLimit * half / 86400 { return }
      if half > 0.01 {
        search(left, mid)
        search(mid, right)
        return
      }
      let rising = series.value(left, slope: true) > 0
      guard (series.value(right, slope: true) > 0) != rising else { return }
      let date = Date(timeIntervalSince1970: mid)
      guard span.contains(date) else { return }
      let metres = series.value(mid)
      // Suppress the clock time for a plateau indistinguishable to half
      // a display increment on either shoulder at one hour.
      let reliable = [-3600.0, 3600.0].allSatisfy { offset in
        range.contains(date.addingTimeInterval(offset))
          && (metres - series.value(mid + offset)) * (rising ? 1 : -1) >= 0.005
      }
      events.append(TideTurn(date: date, high: rising, metres: metres, reliable: reliable))
    }
    // Anchor subdivision at fixed UTC hours across overlapping queries.
    let start = floor(span.lowerBound.timeIntervalSince1970 / 3600) * 3600
    for hour in stride(from: start, to: span.upperBound.timeIntervalSince1970, by: 3600) {
      search(hour, hour + 3600)
    }
    return budget > 0 && !Task.isCancelled ? events : []
  }
}
