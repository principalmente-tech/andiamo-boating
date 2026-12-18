import Foundation
import Testing

@testable import Coast

struct WeatherFeedTests {
  private static let toulon = Bounds(west: 5.90, south: 43.08, east: 5.98, north: 43.12)
  private static let start = Date(timeIntervalSince1970: 1_797_584_400)
  private static let index = """
    {"2026":{"12":{"18":{"090005":["CDP_CARTE_EXTERNE.json","CDP_TEXTES_VIGILANCE.json"]}}}}
    """
  private static let meta = """
    "meta":{"snapshot_id":"42f14918-fa3b-4612-976c-c4b59b033143",
    "product_datetime":"2026-12-18T09:00:00+00:00","generation_timestamp":"2026-12-18T09:00:07+00:00"},
    "product":{"warning_type":"vigilance","version_vigilance":"V6","version_cdp":"1.0.0",
    "update_time":"2026-12-18T09:00:07Z","domain_id":"FRA",
    """
  private static let domain = """
    {"domain_id":"8310","max_color_id":3,"phenomenon_items":[{"phenomenon_id":"9",
    "phenomenon_max_color_id":3,"timelaps_items":[{"begin_time":"2026-12-18T09:00:00Z",
    "end_time":"2026-12-18T23:00:00Z","color_id":3}]}]}
    """
  private static let map = """
    {\(meta)"type_cdp":"cdp_carte_externe","periods":[{"echeance":"J",
    "begin_validity_time":"2026-12-18T09:00:00Z","end_validity_time":"2026-12-18T23:00:00Z",
    "timelaps":{"domain_ids":[\(domain)]}}]}}
    """
  private static let message = """
    {\(meta)"type_cdp":"cdp_textes","domain_name":"France","text_bloc_items":[
    {"domain_id":"83","domain_name":"Var","bloc_id":"BULLETIN_DEPARTEMENTAL",
    "bloc_title":"Bulletin de suivi départemental de la Vigilance : Var (83)",
    "bloc_items":[{"type_name":"Situation actuelle","text_items":[{"hazard_name":"Vagues",
    "term_items":[{"term_names":"J","start_time":"2026-12-18T09:00:00Z",
    "end_time":"2026-12-18T23:00:00Z","risk_name":"Orange","risk_code":"3",
    "subdivision_text":[{"underline_text":"","text":["Texte officiel.","Consigne."]}]}]}]}]}]}}
    """

  private func check(
    index: String = index, map: String = map, message: String = message,
    media: String = "application/json", age: TimeInterval = 60
  ) async throws -> Bulletin {
    try await WeatherFeed.check(bounds: Self.toulon, now: Self.start.addingTimeInterval(age)) {
      url in
      #expect(url.host == "meteofrance.s3.sbg.io.cloud.ovh.net" && url.query == nil)
      switch url.lastPathComponent {
      case "vigilance-hexagone-tree.json":
        return WarningResponse(data: Data(index.utf8), media: media)
      case "CDP_CARTE_EXTERNE.json":
        return WarningResponse(data: Data(map.utf8), media: media)
      case "CDP_TEXTES_VIGILANCE.json":
        if message.isEmpty { throw WarningGap.timeout }
        return WarningResponse(data: Data(message.utf8), media: media)
      default: throw WarningGap.failed
      }
    }
  }

  @Test func authoritativeCoastalTimelineStaysRegional() async throws {
    let result = try await check()
    #expect(result.gap == .incomplete)
    let notice = try #require(result.notices.first)
    #expect(notice.start == Self.start)
    #expect(notice.issued == Self.start.addingTimeInterval(7))
    #expect(notice.end == Self.start.addingTimeInterval(14 * 3600))
    #expect(notice.kind == .regional && notice.shapes.isEmpty)
    #expect(notice.scope.contains("Var") && notice.title.contains("Orange"))
    #expect(notice.wording.contains("Texte officiel.\nConsigne."))
    #expect(WeatherFeed.permits(notice))
    #expect(!WeatherFeed.relevant(notice, in: Bounds(west: 8, south: 42, east: 9, north: 43)))
  }

  @Test func indexAloneCannotSupplyWarnings() async {
    for bad in [
      "<html>moved</html>", Self.map.replacingOccurrences(of: "V6", with: "V7"),
      Self.map.replacingOccurrences(of: "vigilance", with: "test"),
      Self.map.replacingOccurrences(of: "FRA", with: "ESP"),
    ] {
      await #expect(throws: WarningGap.invalid) { try await check(map: bad) }
    }
    await #expect(throws: WarningGap.invalid) { try await check(media: "text/html") }
    await #expect(throws: WarningGap.stale) { try await check(age: 86400) }
    await #expect(throws: WarningGap.invalid) {
      try await check(message: Self.message.replacingOccurrences(of: "42f14918", with: "32f14918"))
    }
  }

  @Test func unresolvedDistrictCannotSuppressAnother() async throws {
    let extra = Self.domain.replacingOccurrences(of: "8310", with: "ZZ10")
    let result = try await check(
      map: Self.map.replacingOccurrences(of: Self.domain, with: "\(extra),\(Self.domain)"))
    #expect(result.notices.count == 1 && result.gap != nil)
    let bad = try await check(map: Self.map.replacingOccurrences(of: "8310", with: "83"))
    #expect(bad.notices.isEmpty && bad.gap != nil)
  }

  @Test func lostSupplementDoesNotRetractIndependentYellowTimeline() async throws {
    let local = Self.domain.replacingOccurrences(of: "8310", with: "83")
      .replacingOccurrences(of: ":3", with: ":2").replacingOccurrences(of: #""9""#, with: #""1""#)
    let map = Self.map.replacingOccurrences(of: Self.domain, with: "\(local),\(Self.domain)")
    let result = try await check(map: map, message: "")
    #expect(result.gap == .incomplete)
    #expect(result.notices.count == 1)
    #expect(result.notices.first?.title.contains("Jaune") == true)
    #expect(result.notices.first?.wording.contains("unavailable") == true)
  }
}
