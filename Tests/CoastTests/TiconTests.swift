import Foundation
import Testing

@testable import Coast

@Test func checkTiconBoundsAndRights() {
  #expect(Ticon.permitted(.retain))
  #expect(!Ticon.permitted(.redistribute))
  #expect(throws: CoastError.invalid) { try Ticon.decode(Data(count: Ticon.bytes)) }
  #expect(throws: CoastError.invalid) { try Ticon.decode(Data(count: Ticon.bytes + 1)) }
}

@Test func checkTiconLayout() throws {
  let lines = Ticon.codes.map {
    "36.177\t354.602\t\($0)\t32.536\t48.705\t0.010\t0.000\t0.000\t99527\t11.88\t16/07/2009\t31/01/2021\tgesla.usgs\tCoastal"
  }
  let text = lines.joined(separator: "\r\n").replacingOccurrences(of: "R2\t", with: "R2 \t")
  let waves = try #require(Ticon.parse(text, index: 0))
  #expect(waves.count == 40)
  #expect(waves["M2"]?.lag == 48.705)
  #expect(abs((waves["M2"]?.amplitude ?? 0) - 0.32536) < 1e-9)
  #expect(Ticon.parse(lines.dropLast().joined(separator: "\n"), index: 0) == nil)
  for (old, new) in [
    ("Coastal", "River"), ("Coastal", "Lake"), ("Coastal", "Unknown"), ("K1", "M2"), ("M2", "MSL"),
    ("99527", "1"), ("2009", "2010"), ("0.010", "-1"), ("0.010", "2"), ("48.705", "361"),
    ("32.536", "nan"),
    ("354.602", "354.601"), ("11.88", "999999"),
  ] {
    #expect(Ticon.parse(text.replacingOccurrences(of: old, with: new), index: 0) == nil)
  }
  var changed = lines
  changed[8] = changed[8].replacingOccurrences(of: "gesla.usgs", with: "gesla.noaa")
  #expect(Ticon.parse(changed.joined(separator: "\n"), index: 0) == nil)
}

@Test func checkTiconArchive() throws {
  guard let path = ProcessInfo.processInfo.environment["TIDE_ARCHIVE"] else { return }
  let stations = try Ticon.decode(Data(contentsOf: URL(fileURLWithPath: path)))
  struct Reference: Decodable {
    let name: String
    let waves: [String: TideWave]
  }
  let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../docs/harmonics.json")
  let reference = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: file))
  #expect(stations.count == 5)
  #expect(stations.count == reference.count)
  for station in stations {
    let sample = try #require(reference.first { $0.name == station.name })
    #expect(station.waves == sample.waves)
  }
  let genova = try #require(stations.first { $0.name == "Genova" })
  #expect(genova.waves["M2"]?.lag == 222.146)
  #expect(stations.contains { $0.point == Point(-5.398, 36.177) })
}

@Test func checkTiconDuplicates() {
  func sample(_ days: Double, _ lag: Double) -> Ticon.Series {
    let station = TideStation(
      id: "same", name: "same", point: Point(1, 1), zone: nil,
      waves: ["M2": TideWave(amplitude: 0.1, lag: lag)], basis: .greenwichUTCHarmonicZero)
    return Ticon.Series(station: station, span: days)
  }
  let first = sample(950, 359)
  let longer = sample(1200, 2)
  #expect(Ticon.select([first, longer]) == longer.station)
  #expect(Ticon.select([longer, first]) == longer.station)
  #expect(Ticon.select([first, sample(950, 2)]) == nil)
  #expect(Ticon.select([first, sample(1200, 179)]) == nil)
}
