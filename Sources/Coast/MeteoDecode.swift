import Foundation

private struct MeteoLocation: Decodable {
  enum CodingKeys: String, CodingKey {
    case latitude, longitude, hourly
    case locationID = "location_id"
    case utcOffsetSeconds = "utc_offset_seconds"
    case hourlyUnits = "hourly_units"
  }
  let latitude, longitude: Double
  let locationID: Int?
  let utcOffsetSeconds: Int
  let hourlyUnits: [String: String]
  let hourly: [String: [Double?]]
}

extension MeteoBatch {
  func decode(_ packet: WarningPacket, at now: Date) throws -> [ForecastSeries] {
    guard product.permitted, !packet.noStore, (0..<3600).contains(packet.age), packet.status == 200,
      packet.media == "application/json",
      packet.data.count <= Self.maxBytes, (2...32).contains(cells.count),
      (1...384).contains(hours), Set(cells).count == cells.count,
      cells.allSatisfy({ Bounds.basin.contains($0) && Self.cell($0) == $0 })
    else { throw WarningGap.invalid }
    if let date = packet.date {
      guard date <= now + 120, now.timeIntervalSince(date) < 3600, (0..<3600).contains(packet.age)
      else {
        throw WarningGap.stale
      }
    }
    let items = try JSONDecoder().decode([MeteoLocation].self, from: packet.data)
    guard items.count == cells.count else { throw WarningGap.invalid }
    let revision = "\(MeteoProduct.evidence)/\(digest(packet.data))"
    var output = [ForecastSeries]()
    for (index, item) in items.enumerated() {
      try Task.checkCancellation()
      // The first response omits location_id when zero. Do not assign by
      // proximity, as two requested cells can yield the same actual grid.
      guard (item.locationID ?? 0) == index, item.utcOffsetSeconds == 0,
        item.hourlyUnits["time"] == "unixtime", let times = item.hourly["time"],
        times.count == hours,
        times.enumerated().allSatisfy({ offset, time in
          time == start.timeIntervalSince1970 + Double(offset) * 3600
        })
      else { throw WarningGap.invalid }
      let cell = cells[index]
      let grid = Point(item.longitude, item.latitude)
      guard grid.valid else { throw WarningGap.invalid }
      // Sea selection can reach beyond the nearest cell near a coast.
      // Discard isolated displaced returns without sacrificing other locations.
      guard abs(grid.lon - cell.lon) < 0.1, abs(grid.lat - cell.lat) < 0.1 else { continue }
      for field in product.fields {
        let key = field.rawValue
        guard field.permitted, item.hourlyUnits[key] == field.unit, let values = item.hourly[key],
          values.count == hours
        else { continue }
        let valid = values.map { value in value.flatMap { field.accepts($0) ? $0 : nil } }
        guard let last = valid.lastIndex(where: { $0 != nil }) else { continue }
        var series = ForecastSeries(
          field: field, cell: cell, grid: grid, start: start, values: valid,
          retrieved: packet.downloaded ?? now,
          issue: nil,
          expiry: start + Double(last) * 3600, revision: revision,
          coarse: abs(grid.lon - cell.lon) > 0.05 || abs(grid.lat - cell.lat) > 0.05)
        series.lastAttempt = now
        series.lastSuccess = now
        series.outcome = valid.contains(nil) ? .partial : .checked
        output.append(series)
      }
    }
    return output
  }
}
