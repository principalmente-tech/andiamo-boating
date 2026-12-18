import Foundation

#if canImport(FoundationXML)
  import FoundationXML
#endif

enum NavigationFeed {
  static let extent = Bounds(west: 0, south: 37, east: 12, north: 44.5)
  static let maxRequests = 1
  static let maxBytes = 1_048_576
  // Independently withdraw operations when reviewing terms or service changes.
  private static let automatedAccess = true
  private static let display = true
  private static let deriveGeometry = true
  private static let retain = true
  private static let series = "AVURNAV TOULON"
  private static let agency = "FR03"
  private static let source = "[PING](https://portail.ping-info-nautique.fr/)"
  private static let endpoint =
    "https://services.ping-info-nautique.fr/nw/v2/Get_NW_Messages?nameOfSeries=AVURNAV%20TOULON&lang=en"

  static func permits(_ notice: Notice) -> Bool {
    display && (retain || notice.retainUntil == nil)
      && (deriveGeometry || notice.shapes.isEmpty)
      && notice.authority == agency && notice.series == series && notice.credit.hasPrefix(source)
  }

  static func check(now: Date, fetch: WarningFetch) async throws -> Bulletin {
    guard automatedAccess, display else { throw WarningGap.unauthorized }
    let response = try await fetch(URL(string: endpoint)!)
    guard response.media == "application/xml", response.data.count <= maxBytes,
      let root = PingParser().parse(response.data), root.name == "S124:ExchangeSet",
      root.children.count <= 256,
      root.children.allSatisfy({ $0.name == "S124:Dataset" })
    else { throw WarningGap.invalid }
    let notices = root.children.compactMap { try? decode($0, now: now) }
    // The API reports in-force coastal notices. It gives no complete spatial or trip horizon.
    return Bulletin(notices: notices, gap: notices.isEmpty ? .invalid : .incomplete)
  }

  private static func decode(_ data: PingNode, now: Date) throws -> Notice {
    let meta = try data.one("S100:DatasetIdentificationInformation")
    let members = try data.one("members")
    let header = try members.one("NavwarnPreamble")
    let part = try members.one("NavwarnPart")
    let identity = try header.one("messageSeriesIdentifier")
    let number = try identity.value("warningNumber")
    let year = try identity.value("year")
    let suffix = ".AVURNAV_TOULON.\(number).\(year).eng"
    let id = "NW" + suffix
    let warning = try part.one("warningInformation")
    let text = try warning.one("information")
    let wording = try text.value("text")
    let category = try header.one("navwarnTypeGeneral")
    let detail = try warning.one("navwarnTypeDetails")
    let published = try header.value("publicationTime")
    let issued = try instant(published)
    guard
      meta.only(
        [
          "encodingSpecification", "encodingSpecificationEdition", "productIdentifier",
          "productEdition",
          "applicationProfile", "datasetFileIdentifier", "datasetTitle", "datasetReferenceDate",
          "datasetLanguage", "datasetTopicCategory", "datasetPurpose", "updateNumber",
        ], prefix: "S100:"),
      identity.only([
        "agencyResponsibleForProduction", "nameOfSeries", "warningNumber", "warningType", "year",
      ]),
      try meta.value("S100:productIdentifier") == "S-124",
      try meta.value("S100:productEdition") == "2.0.0",
      try meta.value("S100:datasetLanguage") == "eng",
      try meta.value("S100:datasetPurpose") == "base", try meta.value("S100:updateNumber") == "0",
      members.children.count == 2, data.children.count == 2,
      header.only([
        "generalArea", "locality", "messageSeriesIdentifier", "cancellationDate", "intService",
        "navwarnTypeGeneral", "publicationTime",
      ]),
      part.only(["warningInformation", "geometry", "header", "fixedDateRange"]),
      warning.only(["information", "navwarnTypeDetails"]),
      text.only(["language", "text"]),
      try identity.value("agencyResponsibleForProduction") == agency,
      try identity.value("nameOfSeries") == series,
      try identity.one("warningType").attributes["code"] == "2",
      try identity.value("warningType") == "Coastal Navigational Warning",
      try header.value("intService") == "true", try text.value("language") == "eng",
      let n = Int(number), n > 0, String(n) == number, year == String(published.prefix(4)),
      data.attributes["gml:id"] == id, header.attributes["gml:id"] == "PR" + suffix,
      part.attributes["gml:id"] == id + ".1",
      try part.one("header").attributes["xlink:href"] == "#PR" + suffix,
      issued <= now, now.timeIntervalSince(issued) < 31 * 86400,
      let code = category.attributes["code"], kinds[code] == category.text,
      let detailCode = detail.attributes["code"], details[detailCode] == detail.text,
      wording.uppercased().range(
        of:
          #"\b(TEST|CANCEL THIS MESSAGE|EXERCISE MESSAGE|MIGRATED|MIGRATION|IN FORCE BULLETIN)\b"#,
        options: .regularExpression) == nil
    else { throw WarningGap.invalid }
    let areas = header.all("generalArea")
    guard !areas.isEmpty else { throw WarningGap.invalid }
    let scope = try (areas + header.all("locality")).map { area in
      let place = try area.one("locationName")
      guard try place.value("language") == "eng", place.only(["language", "text"]) else {
        throw WarningGap.invalid
      }
      return try place.value("text")
    }.joined(separator: " · ")
    let districts = [
      "LIGURE", "LION", "PROVENCE", "CORSE", "ELBE", "MADDALENA", "SARDAIGNE", "MINORQUE",
      "CABRERA",
    ]
    for area in areas {
      guard try districts.contains(area.one("locationName").value("text")) else {
        throw WarningGap.invalid
      }
    }
    let cancellation = try instant(header.value("cancellationDate"))
    var start = issued
    var end = cancellation
    var facts = ""
    if !part.all("fixedDateRange").isEmpty {
      let range = try part.one("fixedDateRange")
      guard range.only(["dateStart", "dateEnd", "timeOfDayStart", "timeOfDayEnd"]) else {
        throw WarningGap.invalid
      }
      if !range.all("dateStart").isEmpty || !range.all("timeOfDayStart").isEmpty {
        start = try occurrence(range, "Start")
      }
      let finish = try occurrence(range, "End")
      end = min(finish, cancellation)
      facts =
        "\n\nFixed end \(finish.chartTime)\nNotice cancellation \(cancellation.chartTime)"
    }
    guard end > start, end > now else { throw WarningGap.expired }
    let geometry = deriveGeometry ? part.all("geometry") : []
    let shapes = try? geometry.enumerated().map { index, node in
      try shape(node, id: id + ".1.\(index + 1)")
    }
    let located = shapes.flatMap { corroborate($0, wording: wording) ? $0 : nil }
    let closes = wording.components(separatedBy: .newlines).contains {
      $0 == "NAVIGATION PROHIBITED" || $0.hasPrefix("PROHIBITION ON NAVIGATION WITHIN ")
    }
    var notice = Notice(
      authority: agency, series: series, identifier: "\(number)/\(year)", issued: issued,
      start: start, end: end, kind: closes ? .closure : .navigation,
      title: "\(category.text) · \(detail.text)", wording: wording,
      scope: scope + facts, credit: "\(source) · \(published.prefix(10))", shapes: located ?? [],
      retainUntil: retain ? .distantFuture : nil)
    notice.review = located == nil || wording.uppercased().contains("CANCEL")
    return notice
  }

  private static let kinds = [
    "1": "Aids to Navigation Changes", "15": "Scientific Instruments Change",
    "17": "Special Operations", "19": "Works",
  ]
  private static let details = [
    "48": "Buoy Establishment", "120": "Firing Exercise", "160": "Light Range Reduced",
    "170": "Light Unlit", "208": "Presence of Scientific Equipment", "244": "Sea Trials",
    "278": "Underwater Operations",
  ]

  private static func instant(_ raw: String) throws -> Date {
    let date = try Date(raw, strategy: .iso8601)
    guard date.ISO8601Format() == raw else { throw WarningGap.invalid }
    return date
  }

  private static func occurrence(_ range: PingNode, _ edge: String) throws -> Date {
    let day = try range.one("date" + edge).value("S100:date")
    return try instant(day + "T" + range.value("timeOfDay" + edge))
  }

  private static func shape(_ node: PingNode, id: String) throws -> NoticeShape {
    let property = try node.sole()
    let shape = try property.sole()
    guard node.attributes.isEmpty, property.attributes.isEmpty,
      shape.attributes["srsName"] == "http://www.opengis.net/def/crs/EPSG/0/4326",
      shape.attributes["gml:id"] == id, shape.attributes.count == 2
    else { throw WarningGap.invalid }
    switch (property.name, shape.name) {
    case ("S100:pointProperty", "S100:Point"):
      let path = try points(shape, ["gml:pos"])
      guard path.count == 1 else { throw WarningGap.invalid }
      return .point(path[0])
    case ("S100:curveProperty", "S100:Curve"):
      let path = try points(shape, ["gml:segments", "gml:LineStringSegment", "gml:posList"])
      guard Set(path).count > 1 else { throw WarningGap.invalid }
      return .line(path)
    case ("S100:surfaceProperty", "S100:Surface"):
      let ring = try points(
        shape, ["gml:patches", "gml:PolygonPatch", "gml:exterior", "gml:LinearRing", "gml:posList"])
      guard ring.count >= 4, ring.first == ring.last, Set(ring).count == ring.count - 1,
        simple(ring)
      else { throw WarningGap.invalid }
      return .polygon([ring])
    default: throw WarningGap.invalid
    }
  }

  private static func points(_ node: PingNode, _ path: [String]) throws -> [Point] {
    var item = node
    for tag in path {
      item = try item.sole()
      guard item.name == tag, item.attributes.isEmpty else { throw WarningGap.invalid }
    }
    let words = item.text.split(whereSeparator: \.isWhitespace)
    guard item.children.isEmpty, words.count <= 512, words.count.isMultiple(of: 2) else {
      throw WarningGap.invalid
    }
    return try stride(from: 0, to: words.count, by: 2).map { i in
      guard let lat = Double(words[i]), let lon = Double(words[i + 1]),
        extent.contains(Point(lon, lat))
      else { throw WarningGap.invalid }
      return Point(lon, lat)
    }
  }

  private static func simple(_ ring: [Point]) -> Bool {
    func side(_ a: Point, _ b: Point, _ c: Point) -> Double {
      (b.lon - a.lon) * (c.lat - a.lat) - (b.lat - a.lat) * (c.lon - a.lon)
    }
    for i in 1..<ring.count {
      let a = ring[i - 1]
      let b = ring[i]
      if side(a, b, ring[i == ring.count - 1 ? 1 : i + 1]) == 0 { return false }
      for j in stride(from: i + 2, to: ring.count, by: 1) {
        if i == 1 && j == ring.count - 1 { continue }
        let c = ring[j - 1]
        let d = ring[j]
        if side(a, b, c) * side(a, b, d) <= 0 && side(c, d, a) * side(c, d, b) <= 0 { return false }
      }
    }
    return true
  }

  // Even in production a valid GML point can disagree with the published position.
  private static func corroborate(_ shapes: [NoticeShape], wording: String) -> Bool {
    let points = shapes.flatMap(\.paths).flatMap { path in
      path.count > 1 && path.first == path.last ? path.dropLast() : path[...]
    }
    let matches = wording.matches(
      of: /([0-9]{2})-([0-5][0-9]\.[0-9]{2})N ([0-9]{3})-([0-5][0-9]\.[0-9]{2})E/)
    guard !points.isEmpty, matches.count == points.count else { return false }
    for (point, match) in zip(points, matches) {
      let (_, lat, north, lon, east) = match.output
      guard let y = Double(lat), let dy = Double(north), let x = Double(lon), let dx = Double(east),
        abs(point.lat - y - dy / 60) <= 0.0001, abs(point.lon - x - dx / 60) <= 0.0001
      else { return false }
    }
    return true
  }
}

private final class PingNode {
  let name: String
  let attributes: [String: String]
  var text = ""
  var children = [PingNode]()
  init(_ name: String, _ attributes: [String: String] = [:]) {
    self.name = name
    self.attributes = attributes
  }
  func all(_ tag: String) -> [PingNode] {
    let key = tag.contains(":") ? tag : "S124:" + tag
    return children.filter { $0.name == key }
  }
  func only(_ tags: [String], prefix: String = "S124:") -> Bool {
    let keys = Set(tags.map { prefix + $0 })
    return children.allSatisfy { keys.contains($0.name) }
  }
  func sole() throws -> PingNode {
    guard children.count == 1 else { throw WarningGap.invalid }
    return children[0]
  }
  func one(_ tag: String) throws -> PingNode {
    let nodes = all(tag)
    guard nodes.count == 1 else { throw WarningGap.invalid }
    return nodes[0]
  }
  func value(_ tag: String) throws -> String {
    let node = try one(tag)
    guard node.children.isEmpty, !node.text.isEmpty else { throw WarningGap.invalid }
    return node.text
  }
}

private final class PingParser: NSObject, XMLParserDelegate {
  private var stack = [PingNode("root")]
  private var count = 0
  private var failed = false
  private let namespaces = [
    "xmlns:S124": "http://www.iho.int/S124/gml/2.0",
    "xmlns:S100": "http://www.iho.int/s100gml/5.0",
    "xmlns:gml": "http://www.opengis.net/gml/3.2",
    "xmlns:xlink": "http://www.w3.org/1999/xlink",
  ]

  func parse(_ data: Data) -> PingNode? {
    guard let string = String(data: data, encoding: .utf8),
      !string.contains("<!"), !string.utf8.contains(0)
    else { return nil }
    let parser = XMLParser(data: data)
    parser.delegate = self
    parser.shouldResolveExternalEntities = false
    guard parser.parse(), !failed, parser.parserError == nil, stack.count == 1 else { return nil }
    return try? stack.first?.sole()
  }
  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    count += 1
    guard stack.count < 24, count < 24000,
      namespaces.allSatisfy({ key, value in
        attributes[key] == value || (count > 1 && attributes[key] == nil)
      })
    else {
      failed = true
      parser.abortParsing()
      return
    }
    let node = PingNode(name, attributes)
    stack.last?.children.append(node)
    stack.append(node)
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) {
    stack.last?.text += string
  }
  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    guard stack.count > 1, let node = stack.popLast(), node.name == name else {
      failed = true
      return
    }
    node.text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !node.text.isEmpty && !node.children.isEmpty { failed = true }
  }
}
