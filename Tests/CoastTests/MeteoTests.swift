import Foundation
import Testing

@testable import Coast

struct MeteoTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let box = Bounds(west: 8.91234, south: 43.811, east: 9.09, north: 43.89)

  @Test func neighborsAndLimits() throws {
    var window = RequestWindow(now)
    window.end = now + 18 * 86400
    let batches = MeteoBatch.plan(box, window: window, now: now)
    #expect(batches.count == 2)
    let weather = try #require(batches.first { $0.product == .weather })
    #expect(weather.cells == [Point(8.95, 43.85), Point(9.05, 43.85)])
    #expect(!weather.url.absoluteString.contains("8.91234"))
    #expect(weather.end > (batches.first { $0.product == .marine }?.end ?? .distantFuture))
    #expect(weather.weight > weather.cells.count)
    #expect(!weather.product.allows(.redistribute))
    var quota = MeteoQuota()
    try quota.spend(599, at: now)
    #expect(throws: (any Error).self) { try quota.spend(1, at: now + 1) }
    #expect(quota.remaining(at: now + 61) == 599)
  }

  @Test func realWater() async throws {
    guard ProcessInfo.processInfo.environment["LIVE_METEO"] == "1" else { return }
    let retrieval = Date()
    for batch in MeteoBatch.plan(box, window: RequestWindow(retrieval), now: retrieval) {
      let packet = try await warningGET(batch.url, MeteoBatch.maxBytes, false)
      let series = try batch.decode(packet, at: Date())
      let fields = Set(series.filter { $0.values.contains { $0 != nil } }.map(\.field))
      print(
        batch.product, packet.status, packet.media, packet.data.count, batch.weight,
        fields.map(\.rawValue).sorted(), batch.start, batch.end,
        "Cells", Set(series.map(\.cell)).count, "ETag", packet.etag != nil,
        "Last-Modified", packet.modified != nil, "Cache-Control", packet.cacheControl ?? "absent")
      #expect(fields == Set(batch.product.fields))
    }
  }
}

extension MeteoTests {
  @Test func correspondenceAndFieldIsolation() throws {
    var window = RequestWindow(now)
    window.end = now + 3600
    let batch = try #require(MeteoBatch.plan(box, window: window, now: now).first)
    let first = Int(batch.start.timeIntervalSince1970)
    func packet(
      _ id: Int = 1, timeStep: Int = 3600, media: String = "application/json",
      displaced: Bool = false
    ) -> WarningPacket {
      let sites = batch.cells.enumerated().map { i, p in
        """
        {"latitude":\(p.lat),"longitude":\(p.lon + (displaced && i == 1 ? 0.4 : 0)),"location_id":\(i == 1 ? id : 0),"utc_offset_seconds":0,
        "hourly_units":{"time":"unixtime","wind_speed_10m":"kn","wind_gusts_10m":"mph","visibility":"m","pressure_msl":"hPa","wind_direction_10m":"°"},
        "hourly":{"time":[\(first),\(first+timeStep)],"wind_speed_10m":[12,null],"wind_gusts_10m":[3,4],"visibility":[1],"pressure_msl":[1009,-1],"wind_direction_10m":[361,359]}}
        """
      }
      return WarningPacket(
        status: 200, media: media, data: Data(("[" + sites.joined(separator: ",") + "]").utf8),
        date: now)
    }
    let rows = try batch.decode(packet(), at: now)
    #expect(rows.count == 6)
    #expect(rows.first { $0.field == .pressure }?.values == [1009, nil])
    #expect(rows.first { $0.field == .wind }?.values == [12, nil])
    #expect(rows.first { $0.field == .windDirection }?.values == [nil, 359])
    #expect(try batch.decode(packet(displaced: true), at: now).count == 3)
    #expect(throws: (any Error).self) { try batch.decode(packet(0), at: now) }
    #expect(throws: (any Error).self) { try batch.decode(packet(timeStep: 0), at: now) }
    #expect(throws: (any Error).self) { try batch.decode(packet(media: "text/html"), at: now) }
    var large = packet()
    large.data = Data(count: MeteoBatch.maxBytes + 1)
    #expect(throws: (any Error).self) { try batch.decode(large, at: now) }
  }

  @Test func originalWaterRequired() throws {
    let p = Point(8.92, 43.85)
    let grid = Point(8.95, 43.85)
    let row = ForecastSeries(
      field: .wave, cell: grid, grid: grid, start: now, values: [1], retrieved: now, issue: nil,
      expiry: now + 3600, revision: "A", coarse: false)
    var chart = Snapshot()
    chart.area = box
    func water() -> ForecastWater {
      ForecastWater([SavedArea(id: UUID(), name: "", chart: chart)], now: now)
    }
    #expect(!water().matches(row, at: p))
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(8.91, 43.88), Point(9.1, 43.88)]])
    ]
    #expect(water().matches(row, at: p))
    #expect(water().matches(row, at: grid))
    #expect(water().coarse(row, at: p))
    #expect(!water().matches(row, at: Point(8.92, 43.885)))
    #expect(!water().matches(row, at: Point(9.02, 43.85)))
    chart.holes = [Bounds(Point(8.93, 43.84), Point(8.94, 43.86))]
    #expect(!water().matches(row, at: p))
    chart.holes = []
    chart.features.append(
      Feature(
        id: "cape", kind: "land",
        paths: [[Point(8.93, 43.89), Point(8.94, 43.84), Point(8.945, 43.89), Point(8.93, 43.89)]]))
    #expect(!water().matches(row, at: p))
  }
}

extension MeteoTests {
  @Test func independentAge() throws {
    let point = MeteoBatch.cell(box.center)
    var wind = ForecastSeries(
      field: .wind, cell: point, grid: point, start: now, values: [11, 13], retrieved: now,
      issue: nil, expiry: now + 86400, revision: "A", coarse: false)
    #expect(!wind.stale(at: now + 21599))
    #expect(wind.stale(at: now + 21600))
    wind.cycle = 3600
    wind.lastSuccess = now + 7100
    #expect(!wind.stale(at: now + 7199))
    #expect(wind.stale(at: now + 7200))
    wind.useUntil = now + 3500
    #expect(wind.usable(at: now + 3499))
    #expect(!wind.usable(at: now + 3500))
    #expect(wind.reading(at: now + 3600) == nil)
    let wave = ForecastSeries(
      field: .wave, cell: point, grid: point, start: now, values: [1, 1], retrieved: now,
      issue: nil, expiry: now + 86400, revision: "A", coarse: false)
    let legacy = try JSONDecoder().decode(ForecastSeries.self, from: JSONEncoder().encode(wave))
    #expect(legacy.lastSuccess == nil && legacy.lastAttempt == nil)
    #expect(!legacy.stale(at: now + 7200))
  }
}

extension MeteoTests {
  @Test func dailyBudget() throws {
    for coast in [Point(8.95, 44.3), Point(22, 32.85)] {
      let dy = 1.0 / 3
      let dx = dy / cos(coast.lat * .pi / 180)
      let area = Bounds(
        Point(coast.lon - dx, coast.lat - dy), Point(coast.lon + dx, coast.lat + dy))
      var quota = MeteoQuota()
      let crossing = Set(
        [-0.2, -0.1, 0, 0.1, 0.2].map {
          MeteoBatch.cell(Point(coast.lon + $0, coast.lat))
        })
      var totals = [Int]()
      for hour in 0...25 {
        let instant = now + Double(min(hour, 24)) * 3600
        var cost = 0
        let batches = MeteoBatch.plan(area, window: RequestWindow(instant), now: instant)
        for full in batches {
          guard let batch = hour == 0 ? full : full.selecting(crossing) else { continue }
          #expect(batch.cells.count >= 2)
          #expect(batch.cells.allSatisfy { MeteoBatch.cell($0) == $0 })
          try quota.spend(batch.weight, at: instant)
          cost += batch.weight
        }
        #expect(cost > 0)
        totals.append(cost)
      }
      let total = totals.reduce(0, +)
      print(
        "Forecast budget", totals[0], totals[1...24].reduce(0, +), totals[25], total, total * 31)
      #expect(total < 10000 && total * 31 < 300000)
    }
  }
}
