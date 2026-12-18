import Coast
import Foundation

extension Runner {
  static func reportLayers(_ queue: Downloads, _ area: SavedArea) async {
    print("Extent", area.chart.area as Any, "credits", Overview.credit)
    let board = await queue.warnings()
    let summary = board.summary([area.id])
    for check in summary.checks {
      print(check.family, check.status, check.successful as Any, check.until as Any)
    }
    print(
      "Notice records", board.passageNotices.count, "credits", Set(summary.ordered.map(\.credit)))
    if let grid = await queue.seabed()[area.id] {
      print("Explore", grid.message, grid.bytes, grid.requests, SeabedLayer.credit)
    }
    if let tide = await queue.tides()[area.id] {
      print(Ticon.revision, tide.message, tide.bytes, tide.requests, Ticon.credit)
    }
    print(
      "Forecasts", MeteoProduct.evidence, area.forecastTransfer, area.forecastRequests,
      area.forecastNotes)
    for field in ForecastField.allCases {
      let rows = area.forecasts.filter { $0.field == field }
      let count = rows.flatMap(\.values).compactMap { $0 }.count
      print(
        field.rawValue, field.permitted, field.product.credit, "cells", rows.count, "populated",
        count,
        "valid", rows.map(\.start).min() as Any, rows.map(\.expiry).max() as Any,
        "revisions", Set(rows.map(\.revision)).sorted())
    }
  }

  static func exercise(_ queue: Downloads, cold: Bool) async throws {
    let board = await queue.warnings()
    let maps = await queue.areas
    guard let area = maps.first, let box = area.chart.area, box.contains(Point(8.95, 44.3)) else {
      return
    }
    var book = await queue.personal
    let gate = Point(8.95, 44.25)
    let origin = Point(8.91, 44.25)
    let stop = Point(9.05, 44.25)
    if !cold {
      try book.start("Offshore exercise", points: [origin, gate, stop])
      try book.addReturn(reverse: false)
      try book.change([stop, gate, Point(8.93, 44.24), origin])
    }
    guard let trip = book.current else { throw CoastError.invalid }
    let start = Date(
      timeIntervalSince1970: ceil(board.now.timeIntervalSince1970 / 3600) * 3600 + 3600)
    let timing =
      trip.timing
      ?? TripTiming(
        homeZone: "Europe/Rome", departure: start, knots: 9, stay: 10800,
        deadline: start + 32400, stopZone: "Europe/Rome", origin: origin, stop: stop)
    func preview(_ plan: Personal) throws -> DeparturePreview {
      try DeparturePreview(
        plan, version: PassageVersion(plan.current!), timing: timing, areas: maps, board: board)
    }
    let row = try preview(book)
    let sea = try SeaPassage(row, series: area.forecasts, areas: maps, now: board.now)
    let pair = sea.pair(at: gate)
    print(
      cold ? "Cold" : "Live", "crossing", pair.out?.compact ?? "Gap", pair.back?.compact ?? "Gap",
      "stay samples", sea.stop.samples.count, row.schedule.marginLabel, "notice checks",
      board.navigationChecks.count, row.headline ?? "No block identified")
    for sample in [pair.out, pair.back, sea.stop.samples.first] {
      print(
        "Passage readings", sample?.time as Any,
        sample?.readings.keys.map(\.rawValue).sorted() ?? [])
    }
    if let station = await queue.tides()[area.id]?.stations.first, let time = row.schedule.arrival,
      let height = Harmonics.height(station, at: time)
    {
      print(
        "Separate station at visit", station.name, time, TideDay.reading(height), TideDay.reference,
        station.distance(from: stop), "NM from stop")
    } else {
      print("UNVERIFIED station")
    }
    if cold {
      guard trip.revisions.last?.landmark?.point == gate else { throw CoastError.invalid }
      book.openPassage(trip.id, .out)
      try book.change([origin, Point(8.96, 44.23), stop])
      let new = try preview(book)
      let diversion = try SeaPassage(new, series: area.forecasts, areas: maps, now: board.now)
      print(
        "Interior diversion", diversion.out.samples.first(where: { $0.turn })?.compact ?? "gap",
        new.headline ?? "No block identified")
    } else {
      try await queue.savePersonal(book)
      book = try await queue.use(row, landmark: Landmark(gate, home: false))
      for side in [Course.home, .out] {
        book.openPassage(book.passageID, side)
        try await queue.savePersonal(book)
        let check = try PassageResult(book, areas: maps, board: await queue.warnings())
        book = try await queue.approvePassage(check)
      }
    }
  }
}
