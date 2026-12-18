import Foundation
import Testing

@testable import Coast

struct NavigationFeedTests {
  // Synthetic, using Port-la-Nouvelle decimal minutes as an independent location oracle.
  let xml = """
    <S124:ExchangeSet xmlns:gml="http://www.opengis.net/gml/3.2"
      xmlns:S100="http://www.iho.int/s100gml/5.0" xmlns:S124="http://www.iho.int/S124/gml/2.0"
      xmlns:xlink="http://www.w3.org/1999/xlink">
    <S124:Dataset gml:id="NW.AVURNAV_TOULON.7.2026.eng">
    <S100:DatasetIdentificationInformation>
    <S100:productIdentifier>S-124</S100:productIdentifier>
    <S100:productEdition>2.0.0</S100:productEdition>
    <S100:datasetLanguage>eng</S100:datasetLanguage>
    <S100:datasetPurpose>base</S100:datasetPurpose>
    <S100:updateNumber>0</S100:updateNumber></S100:DatasetIdentificationInformation>
    <S124:members>
    <S124:NavwarnPreamble gml:id="PR.AVURNAV_TOULON.7.2026.eng">
    <S124:generalArea><S124:locationName><S124:language>eng</S124:language>
    <S124:text>LION</S124:text></S124:locationName></S124:generalArea>
    <S124:messageSeriesIdentifier>
    <S124:agencyResponsibleForProduction>FR03</S124:agencyResponsibleForProduction>
    <S124:nameOfSeries>AVURNAV TOULON</S124:nameOfSeries><S124:warningNumber>7</S124:warningNumber>
    <S124:warningType code="2">Coastal Navigational Warning</S124:warningType>
    <S124:year>2026</S124:year></S124:messageSeriesIdentifier>
    <S124:intService>true</S124:intService>
    <S124:navwarnTypeGeneral code="1">Aids to Navigation Changes</S124:navwarnTypeGeneral>
    <S124:publicationTime>2026-12-18T10:00:00Z</S124:publicationTime>
    <S124:cancellationDate>2026-12-20T10:00:00Z</S124:cancellationDate>
    </S124:NavwarnPreamble>
    <S124:NavwarnPart gml:id="NW.AVURNAV_TOULON.7.2026.eng.1">
    <S124:warningInformation><S124:information><S124:language>eng</S124:language>
    <S124:text>43-00.74N 003-04.19E
    CAUTION</S124:text></S124:information>
    <S124:navwarnTypeDetails code="170">Light Unlit</S124:navwarnTypeDetails>
    </S124:warningInformation><S124:header xlink:href="#PR.AVURNAV_TOULON.7.2026.eng"/>
    <S124:geometry><S100:pointProperty>
    <S100:Point gml:id="NW.AVURNAV_TOULON.7.2026.eng.1.1"
      srsName="http://www.opengis.net/def/crs/EPSG/0/4326">
    <gml:pos>43.01235 3.0698167</gml:pos></S100:Point>
    </S100:pointProperty></S124:geometry></S124:NavwarnPart>
    </S124:members></S124:Dataset></S124:ExchangeSet>
    """
  func read(_ body: String, media: String = "application/xml") async throws -> Bulletin {
    let date = try Date("2026-12-18T12:00:00Z", strategy: .iso8601)
    return try await NavigationFeed.check(now: date) { url in
      #expect(
        url.absoluteString.hasSuffix("/nw/v2/Get_NW_Messages?nameOfSeries=AVURNAV%20TOULON&lang=en")
      )
      return WarningResponse(data: Data(body.utf8), media: media)
    }
  }
  @Test func qualified() async throws {
    let result = try await read(xml)
    #expect(result.gap == .incomplete)
    let notice = try #require(result.notices.first)
    #expect(notice.kind == .navigation)
    #expect(notice.wording.contains("CAUTION"))
    #expect(notice.credit.contains("2026-12-18"))
    #expect(notice.start.ISO8601Format() == "2026-12-18T10:00:00Z")
    #expect(notice.end?.ISO8601Format() == "2026-12-20T10:00:00Z")
    let point = try #require(notice.bounds?.center)
    #expect(abs(point.lat - 43 - 0.74 / 60) < 0.0001)
    #expect(abs(point.lon - 3 - 4.19 / 60) < 0.0001)
  }
  @Test func scheduledClosure() async throws {
    let range = """
      <S124:fixedDateRange>
      <S124:dateEnd><S100:date>2026-12-21</S100:date></S124:dateEnd>
      <S124:dateStart><S100:date>2026-12-19</S100:date></S124:dateStart>
      <S124:timeOfDayEnd>19:00:00Z</S124:timeOfDayEnd>
      <S124:timeOfDayStart>05:00:00Z</S124:timeOfDayStart></S124:fixedDateRange>
      """
    let body = xml.replacingOccurrences(
      of: "<S124:warningInformation>", with: range + "<S124:warningInformation>"
    )
    .replacingOccurrences(of: "CAUTION", with: "NAVIGATION PROHIBITED")
    let notice = try #require(try await read(body).notices.first)
    #expect(notice.kind == .closure)
    #expect(notice.start.ISO8601Format() == "2026-12-19T05:00:00Z")
    #expect(notice.end?.ISO8601Format() == "2026-12-20T10:00:00Z")
    #expect(notice.scope.contains("21 Dec 2026 19:00 UTC"))
  }

  @Test func unplaced() async throws {
    for (from, to) in [
      ("4326", "3857"), ("43.01235 3.0698167", "3.0698167 43.01235"), ("3.0698167", "9.05"),
      ("3.0698167", "nan"), ("<S100:pointProperty>", "<S100:pointProperty uom=\"radian\">"),
    ] {
      let result = try await read(xml.replacingOccurrences(of: from, with: to))
      let notice = try #require(result.notices.first)
      #expect(notice.shapes.isEmpty)
    }
  }
  @Test func reject() async {
    await #expect(throws: WarningGap.invalid) { try await read(xml, media: "text/html") }
    await #expect(throws: WarningGap.invalid) { try await read("Service migrated") }
    for (from, to) in [
      ("gml/2.0", "gml/3.0"), ("2.0.0", "1.0.0"), ("FR03", "ZZ99"), ("base", "test"),
      ("CAUTION", "TEST MESSAGE"), ("CAUTION", "CANCEL THIS MESSAGE"),
      ("<S100:datasetPurpose>", "<S100:status>test</S100:status><S100:datasetPurpose>"),
      ("#PR.", "#XX."),
      ("Aids to Navigation Changes", "In-Force Bulletin"), ("2026-12-20", "2026-02-30"),
      ("AVURNAV TOULON", "AVURNAV BREST"),
    ] {
      let result = try? await read(xml.replacingOccurrences(of: from, with: to))
      #expect(result?.notices.isEmpty != false)
      #expect(result == nil || result?.gap != nil)
    }
  }
}
