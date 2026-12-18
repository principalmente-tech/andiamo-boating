import Foundation

/// Vigilance V6 identifies districts and littoraux. Neither represents a marine zone.
enum WeatherFeed {
  static let extent = Bounds(west: 1.5, south: 41, east: 10, north: 45)
  static let maxRequests = 3
  static let maxBytes = 3_000_000
  private static let root = URL(
    string: "https://meteofrance.s3.sbg.io.cloud.ovh.net/data/vigilance/")!
  private static let mapFile = "CDP_CARTE_EXTERNE.json"
  private static let textFile = "CDP_TEXTES_VIGILANCE.json"
  private static let authority = "Météo-France"
  private static let series = "Vigilance Métropole V6 · 1.0.0"
  private static let retrieval = true, display = true, derivation = true, retention = true
  private static let levels = ["", "Vert", "Jaune", "Orange", "Rouge"]
  private static let hazards = [
    "1": "Vent", "2": "Pluie", "3": "Orages", "5": "Neige / verglas", "6": "Canicule",
    "7": "Grand froid", "8": "Avalanches", "9": "Vagues submersion",
  ]
  // Conservative search windows only. Never render these or claim district membership.
  private static let districts: [String: (name: String, window: Bounds)] = [
    "66": ("Pyrénées-Orientales", Bounds(west: 1.5, south: 42, east: 3.5, north: 43.1)),
    "11": ("Aude", Bounds(west: 1.5, south: 42.5, east: 3.5, north: 43.6)),
    "34": ("Hérault", Bounds(west: 2.4, south: 43, east: 4.5, north: 44.1)),
    "30": ("Gard", Bounds(west: 3.2, south: 43.2, east: 5, north: 44.6)),
    "13": ("Bouches-du-Rhône", Bounds(west: 4, south: 42.9, east: 5.85, north: 44)),
    "83": ("Var", Bounds(west: 5.5, south: 42.8, east: 7, north: 44)),
    "06": ("Alpes-Maritimes", Bounds(west: 6.5, south: 43.3, east: 7.8, north: 44.6)),
    "2A": ("Corse-du-Sud", Bounds(west: 8.3, south: 41, east: 9.7, north: 42.6)),
    "2B": ("Haute-Corse", Bounds(west: 8.4, south: 41.7, east: 10, north: 43.2)),
  ]
  static func cacheable(_ url: URL) -> Bool {
    retention && retrieval && display && derivation
      && [mapFile, textFile].contains(url.lastPathComponent)
  }

  static func permits(_ notice: Notice) -> Bool {
    display && derivation && (retention || notice.retainUntil == nil)
      && notice.authority == authority && notice.series == series && notice.kind == .regional
  }

  static func relevant(_ notice: Notice, in bounds: Bounds) -> Bool {
    let code = String(notice.identifier.prefix(2))
    return districts[code]?.window.intersects(bounds) == true
  }

  private typealias Index = [String: [String: [String: [String: [String]]]]]
  private struct Edition: Decodable {
    let meta: Metadata
    let product: Product
    struct Metadata: Decodable, Equatable {
      let snapshotId: UUID
      let productDatetime, generationTimestamp: Date
    }
    struct Product: Decodable {
      let warningType, typeCdp, versionVigilance, versionCdp, domainId: String
      let updateTime: Date
      let periods: [Period]?
      let textBlocItems: [Block]?
    }
  }
  private struct Period: Decodable {
    let echeance: String
    let beginValidityTime, endValidityTime: Date
    let timelaps: Timeline
    let textItems: Comment?
    struct Timeline: Decodable { let domainIds: [Domain] }
    struct Comment: Decodable {
      let title: String
      let text: [String]
    }
    struct Domain: Decodable {
      let domainId: String
      let maxColorId: Int
      let phenomenonItems: [Phenomenon]
    }
    struct Phenomenon: Decodable {
      let phenomenonId: String
      let phenomenonMaxColorId: Int
      let timelapsItems: [Interval]
    }
    struct Interval: Decodable {
      let beginTime, endTime: Date
      let colorId: Int
    }
  }
  private struct Block: Decodable {
    let domainId, domainName, blocTitle, blocId: String
    let blocItems: [Item]
    struct Item: Decodable {
      let typeName: String
      let textItems: [Text]
    }
    struct Text: Decodable {
      let hazardName: String
      let termItems: [Term]
    }
    struct Term: Decodable {
      let termNames, riskName, riskCode: String
      let startTime, endTime: Date
      let subdivisionText: [Paragraph]
    }
    struct Paragraph: Decodable {
      let underlineText, boldText: String?
      let text: [String]
    }

    func wording(for period: Period) throws -> String {
      var lines = [blocTitle]
      for item in blocItems {
        for section in item.textItems {
          for term in section.termItems {
            guard ["J", "J1", "J+J1"].contains(term.termNames),
              term.startTime < term.endTime,
              let risk = Int(term.riskCode), (1...4).contains(risk), levels[risk] == term.riskName
            else { throw WarningGap.invalid }
            guard term.startTime < period.endValidityTime && term.endTime > period.beginValidityTime
            else { continue }
            lines.append(
              [item.typeName, section.hazardName, term.termNames, term.riskName].joined(
                separator: " · "))
            for paragraph in term.subdivisionText {
              lines += [paragraph.underlineText, paragraph.boldText].compactMap { $0 }.filter {
                !$0.isEmpty
              }
              lines += paragraph.text
            }
          }
        }
      }
      return lines.joined(separator: "\n")
    }
  }

  private static func decode<T: Decodable>(_ type: T.Type, _ response: WarningResponse) throws -> T
  {
    guard response.media == "application/json", response.data.count <= maxBytes else {
      throw WarningGap.invalid
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .custom { value in
      let string = try value.singleValueContainer().decode(String.self)
      guard string.hasSuffix("Z") || string.hasSuffix("+00:00"),
        let date = try? Date(string, strategy: .iso8601)
      else { throw WarningGap.invalid }
      return date
    }
    guard let value = try? decoder.decode(type, from: response.data) else {
      throw WarningGap.invalid
    }
    return value
  }

  private static func directory(_ index: Index, now: Date) throws -> (URL, Date, Bool) {
    var paris = Calendar(identifier: .gregorian)
    paris.timeZone = TimeZone(identifier: "Europe/Paris")!
    // Allow twenty minutes after each nominal 06:00/16:00 Paris edition.
    let threshold = now.addingTimeInterval(-1200)
    guard
      let due = [6, 16].compactMap({ hour in
        paris.nextDate(
          after: threshold.addingTimeInterval(1),
          matching: DateComponents(hour: hour, minute: 0, second: 0),
          matchingPolicy: .nextTime, direction: .backward)
      }).max()
    else { throw WarningGap.stale }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "yyyy/MM/dd"
    for day in [now, now.addingTimeInterval(-86400)] {
      let path = format.string(from: day)
      let parts = path.components(separatedBy: "/")
      guard let entries = index[parts[0]]?[parts[1]]?[parts[2]] else { continue }
      guard let time = entries.keys.max(), time.utf8.count == 6,
        time.allSatisfy({ $0.isASCII && $0.isNumber }),
        let files = entries[time], files.contains(mapFile)
      else { throw WarningGap.invalid }
      format.dateFormat = "yyyy/MM/dd/HHmmss"
      guard let stamp = format.date(from: path + "/" + time), stamp <= now else {
        throw WarningGap.invalid
      }
      guard stamp >= due else { throw WarningGap.stale }
      return (
        root.appendingPathComponent("metropole/" + path + "/" + time), stamp,
        files.contains(textFile)
      )
    }
    throw WarningGap.stale
  }

  private static func validate(_ edition: Edition, type: String, stamp: Date, now: Date) throws {
    let p = edition.product
    guard p.warningType == "vigilance", p.typeCdp == type, p.versionVigilance == "V6",
      p.versionCdp == "1.0.0", p.domainId == "FRA",
      p.updateTime == edition.meta.generationTimestamp, p.updateTime <= now,
      abs(p.updateTime.timeIntervalSince(stamp)) < 120
    else { throw WarningGap.invalid }
  }

  static func check(bounds: Bounds, now: Date, fetch: WarningFetch) async throws -> Bulletin {
    guard retrieval && display && derivation,
      districts.values.contains(where: { $0.window.intersects(bounds) })
    else { throw WarningGap.unsupported }
    let listing = try await fetch(root.appendingPathComponent("vigilance-hexagone-tree.json"))
    let (url, stamp, hasText) = try directory(decode(Index.self, listing), now: now)
    let map = try decode(Edition.self, await fetch(url.appendingPathComponent(mapFile)))
    try validate(map, type: "cdp_carte_externe", stamp: stamp, now: now)
    guard let periods = map.product.periods,
      periods.map(\.echeance) == ["J"] || periods.map(\.echeance) == ["J", "J1"],
      periods.first?.beginValidityTime == map.meta.productDatetime,
      let until = periods.last?.endValidityTime,
      until.timeIntervalSince(map.meta.productDatetime) <= 50 * 3600
    else { throw WarningGap.invalid }
    guard until > now else { throw WarningGap.expired }
    var blocks = [Block]()
    var missing: WarningGap?
    if hasText {
      do {
        let detail = try decode(Edition.self, await fetch(url.appendingPathComponent(textFile)))
        try validate(detail, type: "cdp_textes", stamp: stamp, now: now)
        guard detail.meta == map.meta, let text = detail.product.textBlocItems else {
          throw WarningGap.invalid
        }
        blocks = text
      } catch let gap as WarningGap {
        // Yellow chronology is independently authoritative. Orange and red require the supplement.
        missing = gap
      }
    }
    var notices = [Notice]()
    var previous = map.meta.productDatetime
    for period in periods {
      guard period.beginValidityTime == previous, period.endValidityTime > previous else {
        throw WarningGap.invalid
      }
      previous = period.endValidityTime
      let domains = period.timelaps.domainIds
      guard domains.count <= 200, blocks.count <= 200 else { throw WarningGap.invalid }
      for (code, district) in districts.sorted(by: { $0.key < $1.key })
      where district.window.intersects(bounds) {
        let local = blocks.filter { $0.domainId == code }
        if hasText && missing == nil {
          guard local.count == 1, local[0].blocId == "BULLETIN_DEPARTEMENTAL",
            local[0].domainName == district.name, !local[0].blocTitle.isEmpty
          else { continue }
        }
        // Keep the complete French bulletin with each district, including wider context explicitly labelled.
        let context = blocks.filter {
          $0.domainId == "FRA" && $0.blocId == "BULLETIN_NATIONAL"
            || $0.domainId == "ZDF_SUD" && $0.blocId == "BULLETIN_ZONAL"
        }.filter { !$0.blocItems.isEmpty }
        var lines = try (local + context).map { try $0.wording(for: period) }
        if let missing { lines.append("Supplement unavailable · " + missing.rawValue) }
        if let comment = period.textItems { lines += [comment.title] + comment.text }
        let text = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        guard text.utf8.count <= 65536 else { continue }
        for id in [code, code + "10"] {
          let matches = domains.filter { $0.domainId == id }
          guard matches.count == 1, let domain = matches.first, (2...4).contains(domain.maxColorId),
            domain.phenomenonItems.map(\.phenomenonMaxColorId).max() == domain.maxColorId,
            domain.maxColorId == 2 || !blocks.isEmpty
          else { continue }
          let coast = id != code
          let scope = district.name + (coast ? " · Coast" : " · Department")
          guard domain.phenomenonItems.count <= 9 else { continue }
          for hazard in domain.phenomenonItems {
            let key = hazard.phenomenonId
            guard let name = hazards[key], coast == (key == "9"),
              domain.phenomenonItems.filter({ $0.phenomenonId == key }).count == 1,
              hazard.timelapsItems.map(\.colorId).max() == hazard.phenomenonMaxColorId
            else { continue }
            var cursor = period.beginValidityTime
            guard
              hazard.timelapsItems.allSatisfy({ slot in
                defer { cursor = slot.endTime }
                return slot.beginTime == cursor && slot.endTime > cursor
                  && (1...4).contains(slot.colorId)
              }), cursor == period.endValidityTime
            else { continue }
            for slot in hazard.timelapsItems where slot.colorId > 1 && slot.endTime > now {
              let level = levels[slot.colorId]
              let title = "Vigilance \(level) · \(name)"
              // V6 has no incident references. Only identical district, hazard, level and UTC intervals match.
              let identity = [
                id, key, String(slot.colorId), slot.beginTime.ISO8601Format(),
                slot.endTime.ISO8601Format(),
              ].joined(separator: "/")
              notices.append(
                Notice(
                  authority: authority, series: series, identifier: identity,
                  issued: map.product.updateTime,
                  start: slot.beginTime, end: slot.endTime, kind: .regional, title: title,
                  wording: [title, text].filter { !$0.isEmpty }.joined(separator: "\n"),
                  scope: scope,
                  credit: "Source Météo-France · " + map.product.updateTime.ISO8601Format(),
                  retainUntil: retention ? .distantFuture : nil))
              if notices.count == 96 {
                return Bulletin(notices: notices, issued: map.product.updateTime, until: until)
              }
            }
          }
        }
      }
    }
    if let missing, notices.isEmpty { throw missing }
    return Bulletin(notices: notices, issued: map.product.updateTime, until: until)
  }
}
