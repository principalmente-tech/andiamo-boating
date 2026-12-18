import Foundation
import Testing

@testable import Coast

private struct Oracle: Decodable {
  struct Day: Decodable {
    let unix: Double
    let heights: [Double]
    let turns: [[Double]]
  }
  let name: String
  let lat, lon: Double
  let waves: [String: TideWave]
  let days: [Day]

  func station(_ transform: (TideWave) -> TideWave = { $0 }) -> TideStation {
    TideStation(
      id: name, name: name, point: Point(lon, lat), zone: nil, waves: waves.mapValues(transform),
      basis: .greenwichUTCHarmonicZero)
  }

  static func cases() throws -> [Self] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../docs/harmonics.json")
    return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file))
  }
}

@Test func compareHarmonics() throws {
  let series = try Oracle.cases()
  try #require(series.count == 5)
  for item in series {
    try #require(item.days.count == 6 && item.waves.count == 40)
    let gauge = item.station()
    var heights = [Double]()
    var times = [Double]()
    for day in item.days {
      let start = Date(timeIntervalSince1970: day.unix)
      for (index, target) in day.heights.enumerated() {
        let at = start.addingTimeInterval(Double(index) * 10_800)
        let computed = try #require(Harmonics.height(gauge, at: at))
        heights.append(computed - target)
      }
      let end = start.addingTimeInterval(86_400)
      let turns = Harmonics.turns(gauge, in: start..<end)
      try #require(turns.count == day.turns.count)
      for (turn, target) in zip(turns, day.turns) {
        #expect(turn.high == (target[0] > 0))
        times.append(turn.date.timeIntervalSince(start) - target[1])
        heights.append(turn.metres - target[2])
      }
    }
    print(
      item.name, heights.count, "height errors (m)", heights.min()!, heights.max()!,
      times.count, "turn errors (s)", times.min()!, times.max()!)
    #expect(heights.allSatisfy { abs($0) < 0.0001 })
    #expect(times.allSatisfy { abs($0) < 1 })
  }
}

@Test func rejectHarmonicsMutations() throws {
  let item = try #require(Oracle.cases().first)
  let day = try #require(item.days.first)
  let start = Date(timeIntervalSince1970: day.unix)
  let wrongSign = item.station { TideWave(amplitude: $0.amplitude, lag: 360 - $0.lag) }
  let wrongUnits = item.station { TideWave(amplitude: $0.amplitude / 100, lag: $0.lag) }
  for (gauge, date) in [
    (wrongSign, start), (wrongUnits, start), (item.station(), start.addingTimeInterval(3600)),
  ] {
    let computed = try #require(Harmonics.height(gauge, at: date))
    #expect(abs(computed - day.heights[0]) > 0.0001)
  }
  let gauge = item.station()
  #expect(Harmonics.height(gauge, at: Harmonics.range.upperBound) == nil)
  #expect(Harmonics.height(gauge, at: Harmonics.range.lowerBound.addingTimeInterval(-1)) == nil)
  let zero = item.station { TideWave(amplitude: 0, lag: $0.lag) }
  #expect(Harmonics.turns(zero, in: start..<start.addingTimeInterval(86_400)).isEmpty)
  let flat = item.station { TideWave(amplitude: $0.amplitude / 1000, lag: $0.lag) }
  let turns = Harmonics.turns(flat, in: start..<start.addingTimeInterval(172_800))
  #expect(!turns.isEmpty && turns.allSatisfy { !$0.reliable })
  let midnight = start.addingTimeInterval(86_400)
  let today = Harmonics.turns(flat, in: start..<midnight)
  let tomorrow = Harmonics.turns(flat, in: midnight..<midnight.addingTimeInterval(86_400))
  #expect(turns.count == today.count + tomorrow.count)
}

@Test(arguments: [240.0, 15.0]) func harmonicsCloseMidnightTurns(separation: Double) throws {
  // Synthetic UTide derivative constraints at midnight ±4 min and ±15 s. Both roots
  // sit between samples of a quarter-hour curve centred on midnight.
  let item = try #require(Oracle.cases().first)
  var waves = item.waves.mapValues { _ in TideWave(amplitude: 0, lag: 0) }
  waves["M2"] = TideWave(amplitude: 1, lag: 90)
  waves["K1"] =
    separation == 15
    ? TideWave(amplitude: 2.243640132363265, lag: 140.72593255973575)
    : TideWave(amplitude: 2.2430735854922457, lag: 140.7338597620266)
  let gauge = TideStation(
    id: "pair", name: "Pair", point: Point(item.lon, item.lat), zone: nil, waves: waves,
    basis: .greenwichUTCHarmonicZero)
  let midnight = Date(timeIntervalSince1970: 1_797_552_000)
  let turns = Harmonics.turns(gauge, in: (midnight - 450)..<(midnight + 450))
  try #require(turns.count == 2)
  #expect(abs(turns[0].date.timeIntervalSince(midnight) + separation) < 1)
  #expect(abs(turns[1].date.timeIntervalSince(midnight) - separation) < 1)
  #expect(turns[0].high != turns[1].high)
  #expect(turns.allSatisfy { !$0.reliable })
  #expect(Harmonics.turns(gauge, in: (midnight - 450)..<midnight) == [turns[0]])
  #expect(Harmonics.turns(gauge, in: midnight..<(midnight + 450)) == [turns[1]])
}

@Test func harmonicsFrequencies() {
  let catalogue = [
    "M2": 0.0805114007, "K1": 0.0417807462, "N2": 0.0789992488,
    "O1": 0.0387306544, "P1": 0.0415525871, "Q1": 0.0372185026,
    "K2": 0.0835614924, "S2": 0.0833333333,
  ]
  #expect(Set(Harmonics.principals.map { $0.0 }) == Set(catalogue.keys))
  for (code, q) in Harmonics.principals {
    for date in [Harmonics.range.lowerBound, Harmonics.range.upperBound] {
      let d = (date.timeIntervalSince1970 / 86400 + 25567.5) / 10000
      let cyclesPerHour = ((3 * q.w * d + 2 * q.z) * d + q.y) / (10000 * 360 * 24)
      #expect(abs(cyclesPerHour - (catalogue[code] ?? 0)) < 1e-8)
    }
  }
}
