import CZlib
import Foundation

public enum TideRight: Sendable {
  case access, derive, retain, display, redistribute
}

public enum Ticon {
  public static let revision = "PANGAEA.951610/6680aaa9a9bf/gesla3-1"
  public static let bytes = 2_836_543
  // Keep the delegate alive through task teardown on FoundationNetworking.
  private static let transport = HTTPTransport()
  public static let credit = """
    Hart-Davis, Michael G; Dettmering, Denise; Seitz, Florian (2022): TICON-3: Tidal Constants based on GESLA-3 sea-level records from globally distributed tide gauges including gauge type information (data) [dataset]. PANGAEA, https://doi.org/10.1594/PANGAEA.951610
    CC BY 4.0 https://creativecommons.org/licenses/by/4.0/
    Selected, converted and predicted by Andiamo. Station identities checked against Haigh et al., GESLA-3 (ISPRA, CMEMS and IEO) https://doi.org/10.1002/gdj3.174
    """

  public static func permitted(_ operation: TideRight) -> Bool {
    let allowed: Set<TideRight> = [.access, .derive, .retain, .display]
    return allowed.contains(operation)
  }

  public static func fetch() async throws -> Data {
    try await fetch(meter: ResponseMeter())
  }

  static func fetch(meter: ResponseMeter, mobile: Bool = false) async throws -> Data {
    guard permitted(.access),
      let url = URL(string: "https://download.pangaea.de/dataset/951610/files/TICON_3.zip")
    else { throw CoastError.unsupported }
    let query = RangeQuery(
      url: url, range: "bytes=0-\(bytes-1)", validator: nil, limit: bytes,
      media: ["application/zip"], mobileAllowed: mobile, meter: meter)
    let reply = try await transport.fetch(query)
    try Task.checkCancellation()
    guard try reply.validate(query) == bytes, verified(reply.body) else { throw CoastError.invalid }
    return reply.body
  }

  private static func verified(_ zip: Data) -> Bool {
    zip.count == bytes && digest(zip) == "ZoCqqam/v8HhJFVPA/bqDpfCHvMgtO2Zc6qcGT6dyr0="
  }

  // The SHA-256 pin covers both ZIP directories and the exact raw DEFLATE offsets.
  // Expand only TICON_3.txt, retaining just the reviewed GESLA series.
  public static func decode(_ zip: Data) throws -> [TideStation] {
    guard permitted(.derive) else { throw CoastError.unsupported }
    try Task.checkCancellation()
    guard verified(zip) else { throw CoastError.invalid }
    var stream = z_stream()
    guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
    else { throw CoastError.invalid }
    defer { inflateEnd(&stream) }
    var chunk = [UInt8](repeating: 0, count: 65536)
    var extracts = identities.map { _ in [UInt8]() }
    try zip.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      stream.next_in = UnsafeMutablePointer(
        mutating: input.bindMemory(to: UInt8.self).baseAddress?.advanced(by: 41))
      stream.avail_in = 1_941_428
      while true {
        try Task.checkCancellation()
        let start = Int(stream.total_out)
        let status = chunk.withUnsafeMutableBufferPointer {
          stream.next_out = $0.baseAddress
          stream.avail_out = uInt($0.count)
          return inflate(&stream, Z_NO_FLUSH)
        }
        let end = Int(stream.total_out)
        guard status == Z_OK || status == Z_STREAM_END, end <= 14_548_217,
          end > start || status == Z_STREAM_END
        else { throw CoastError.invalid }
        for (i, record) in identities.enumerated() where record.bytes.overlaps(start..<end) {
          let portion = record.bytes.clamped(to: start..<end)
          extracts[i].append(
            contentsOf: chunk[(portion.lowerBound - start)..<(portion.upperBound - start)])
        }
        if status == Z_STREAM_END {
          guard stream.avail_in == 0, end == 14_548_217 else { throw CoastError.invalid }
          break
        }
      }
    }

    var candidates = [String: [Series]]()
    for (i, record) in identities.enumerated() {
      guard let text = String(bytes: extracts[i], encoding: .utf8),
        let waves = parse(text, index: i)
      else { continue }
      let station = TideStation(
        id: record.id, name: record.name, point: record.point, zone: record.zone, waves: waves,
        basis: .greenwichUTCHarmonicZero)
      candidates[record.id, default: []].append(
        Series(station: station, span: record.effectiveDays))
    }
    return candidates.values.compactMap(select).sorted { $0.id < $1.id }
  }

  struct Series {
    let station: TideStation
    let span: Double
  }

  // All inputs are Greenwich lag relative to the same harmonic zero. Do not
  // resolve a tie or a conflicting principal tide by choosing a feed label.
  static func select(_ choices: [Series]) -> TideStation? {
    guard choices.allSatisfy({ $0.station.basis == .greenwichUTCHarmonicZero }),
      let best = choices.max(by: { $0.span < $1.span }),
      let main = best.station.waves["M2"]
    else { return nil }
    if choices.count == 1 { return best.station }
    guard choices.filter({ $0.span == best.span }).count == 1 else { return nil }
    for series in choices {
      guard let other = series.station.waves["M2"], series.station.point == best.station.point,
        series.station.id == best.station.id,
        abs(main.amplitude - other.amplitude) <= 0.01,
        abs((main.lag - other.lag).remainder(dividingBy: 360)) <= 10
      else { return nil }
    }
    return best.station
  }

  static let codes = """
    M2 K1 N2 O1 P1 Q1 K2 S2 S1 SA T2 MF MM 2N2 M4 J1 SSA MSF MSQ EP2 L2 M3 R2 MI2 MTM NI2 LM2 MN4 MS4 MKS N4 M6 M8 S4 2Q1 OO1 S3 MA2 MB2 M1
    """.split(separator: " ").map(String.init)

  static func parse(_ text: String, index: Int) -> [String: TideWave]? {
    guard identities.indices.contains(index) else { return nil }
    let identity = identities[index]
    let rows = text.split(whereSeparator: \.isNewline)
    guard rows.count == codes.count, identity.effectiveDays >= 730 else { return nil }
    var waves = [String: TideWave]()
    for (row, code) in zip(rows, codes) {
      let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 14, fields[13] == "Coastal",
        fields[2].trimmingCharacters(in: .whitespaces) == code,
        fields[0] == identity.latitude, fields[1] == identity.longitude,
        fields[7...12].joined(separator: " ") == identity.metadata,
        let amplitude = Double(fields[3]), (0...1000).contains(amplitude),
        let lag = Double(fields[4]), (0...360).contains(lag),
        let sigma = Double(fields[5]), (0...0.02).contains(sigma),
        let phaseSigma = Double(fields[6]), (0...5).contains(phaseSigma)
      else { return nil }
      waves[code] = TideWave(amplitude: amplitude / 100, lag: lag)
    }
    return waves
  }

  // Revision-bound join on coordinates, accepted observation count and dates.
  // The archive's provider column does not reliably identify the source.
  private struct Identity {
    let id, name, zone, latitude, longitude, metadata: String
    let bytes: Range<Int>
    let effectiveDays: Double
    var point: Point {
      let x = Double(longitude) ?? .nan
      return Point(((x > 180 ? x - 360 : x) * 1000).rounded() / 1000, Double(latitude) ?? .nan)
    }
    init(
      _ id: String, _ name: String, _ zone: String, _ latitude: String, _ longitude: String,
      _ metadata: String, _ bytes: Range<Int>, _ span: Double, _ gap: Double, _ missing: Double
    ) {
      self.id = id
      self.name = name
      self.zone = zone
      self.latitude = latitude
      self.longitude = longitude
      self.metadata = metadata
      self.bytes = bytes
      effectiveDays = (span - gap) * (1 - missing / 100)
    }
  }
  private static let identities = [
    Identity(
      "algeciras-alg-esp-cmems", "Algeciras (ALG)", "Europe/Madrid", "36.177", "354.602",
      "0.000 99527 11.88 16/07/2009 31/01/2021 gesla.usgs", 230267..<234429, 4217, 11.88, 0),
    Identity(
      "algeciras-alge-esp-ieo", "Algeciras (ALGE)", "Europe/Madrid", "36.117", "354.567",
      "5.030 1357464 1862.04 01/07/1943 31/12/2015 gesla.usgs", 234429..<238753, 26481, 1862.04,
      5.03),
    Identity(
      "genova-gen-ita-ispra", "Genova", "Europe/Rome", "44.410", "8.925",
      "0.000 1305957 4.78 03/08/2017 29/02/2020 gesla.cmems", 4_093_889..<4_098_059, 940, 4.78, 0),
    Identity(
      "genova-gen-ita-ispra", "Genova", "Europe/Rome", "44.410", "8.925",
      "4.250 970177 739.96 11/12/1998 10/05/2021 gesla.cmems", 4_098_059..<4_102_270, 8186, 739.96,
      4.25),
    Identity(
      "laspezia-las-ita-ispra", "LaSpezia", "Europe/Rome", "44.097", "9.858",
      "0.060 319318 1503.9 01/01/2010 10/05/2021 gesla.bom", 6_633_105..<6_637_235, 4147, 1503.9,
      0.06),
    Identity(
      "napoli-nap-ita-ispra", "Napoli", "Europe/Rome", "40.841", "14.269",
      "7.610 969718 1428.05 10/10/1986 10/05/2021 gesla.rws", 8_387_035..<8_391_246, 12631, 1428.05,
      7.61),
  ]
}
