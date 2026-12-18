import Foundation
import Testing

@testable import Coast

@Test func tideVisitBasin() {
  let gauge = TideStation(
    id: "a", name: "A", point: Point(8.925, 44.410), zone: "Europe/Rome", waves: [:],
    basis: .greenwichUTCHarmonicZero)
  let point = Point(8.920, 44.410)
  let box = Bounds(point, Point(8.924, 44.412))
  #expect(gauge.relevant(to: box))
  #expect(!box.contains(gauge.point))
  #expect(!gauge.connected(to: point, features: []))
  let water = Feature(
    id: "sea", kind: "water",
    paths: [
      [
        Point(8.90, 44.4), Point(8.93, 44.4), Point(8.93, 44.42), Point(8.90, 44.42),
        Point(8.90, 44.4),
      ]
    ])
  #expect(gauge.connected(to: point, features: [water]))
  let barrier = Feature(
    id: "wall", kind: "coastline", paths: [[Point(8.922, 44.409), Point(8.922, 44.411)]])
  #expect(!gauge.connected(to: point, features: [water, barrier]))
  #expect(abs(gauge.distance(from: point) - 0.2145) < 0.001)
}

@Test func tideVisitClock() throws {
  let clock = TideClock("Europe/Rome")
  let iso = ISO8601DateFormatter()
  let repeated = try #require(iso.date(from: "2026-10-25T02:30:00Z"))
  let choices = clock.instants(for: repeated)
  #expect(choices == [repeated - 7200, repeated - 3600])
  #expect(clock.label(choices.first ?? repeated).contains("+02:00"))
  #expect(clock.label(choices.last ?? repeated).contains("+01:00"))
  #expect(clock.day(repeated).duration == 90000)
  let gap = try #require(iso.date(from: "2026-03-29T02:30:00Z"))
  #expect(clock.instants(for: gap).isEmpty)
  #expect(clock.day(gap).duration == 82800)
  #expect(TideClock("uncertain").label(gap) == gap.chartTime)
  #expect(clock.wall(repeated - 3600) == repeated)
}

@Test func tideVisitSelection() throws {
  let p = Point(8.920, 44.410)
  let at = Date(timeIntervalSince1970: 1_797_552_000)
  var chart = Snapshot()
  chart.area = Bounds(Point(8.91, 44.405), Point(8.924, 44.415))
  chart.request = RequestWindow(at)
  chart.features = [
    Feature(
      id: "sea", kind: "water",
      paths: [
        [
          Point(8.90, 44.4), Point(8.93, 44.4), Point(8.93, 44.42), Point(8.90, 44.42),
          Point(8.90, 44.4),
        ]
      ]),
    Feature(id: "wall", kind: "coastline", paths: [[Point(8.919, 44.409), Point(8.919, 44.411)]]),
  ]
  let area = SavedArea(id: UUID(), name: "A", chart: chart)
  let waves = Dictionary(
    uniqueKeysWithValues: "M2 K1 N2 O1 P1 Q1 K2 S2".split(separator: " ").map {
      (String($0), TideWave(amplitude: 0.05, lag: 60))
    })
  func gauge(_ id: String, _ lon: Double) -> TideStation {
    TideStation(
      id: id, name: id, point: Point(lon, 44.410), zone: nil, waves: waves,
      basis: .greenwichUTCHarmonicZero)
  }
  let other = gauge("across", 8.918)
  let edge = gauge("edge", 8.925)
  let near = gauge("near", 8.923)
  let invalid = TideStation(
    id: "surge", name: "Combined", point: p, zone: nil, waves: [:], basis: .greenwichUTCHarmonicZero
  )
  let second = SavedArea(id: UUID(), name: "B", chart: chart)
  let options = TideOptions(point: p, sources: [(area, [edge, invalid, other]), (second, [near])])
  #expect(options.local.map(\.station.id) == ["near", "edge"])
  #expect(options.local.last?.outside == true)
  #expect(options.saved.contains { $0.station == other })
  let chosen = try #require(options.local.last)
  #expect(options.match(chosen)?.area == area.id)
  let lost = TideOptions(point: p, sources: [(second, [near])])
  #expect(lost.match(chosen) == nil)
  let gap = TideOptions(point: p, sources: [(area, [other])])
  #expect(gap.local.isEmpty && gap.saved.count == 1)
  let visit = TideDay(station: edge, date: at + 3 * 86400)
  #expect(visit.height != nil)
  #expect(visit.samples.count == 97)
  #expect(visit.next.count == 2)
  #expect(TideDay(station: edge, date: Harmonics.range.upperBound).height == nil)
}

#if DEBUG
  @MainActor @Test func tideVisitPanel() async throws {
    let station = TideLayer.training.stations[0]
    let now = Date(timeIntervalSince1970: 1_797_552_000)
    let p = station.point
    var chart = Snapshot()
    chart.center = Point(8.921, 44.408)
    chart.span = 0.03
    chart.area = Bounds(Point(8.91, 44.40), Point(8.93, 44.42))
    chart.request = RequestWindow(now - 86400)
    let a = SavedArea(id: UUID(), name: "A", chart: chart)
    var announcements = [String]()
    let panel = TidePanel(point: chart.center, original: .inspection, now: now) {
      announcements.append($0)
    }
    panel.reload([(a, [station])])
    await panel.wait()
    #expect(panel.reading == nil)
    let separate = try #require(panel.options?.saved.first)
    panel.choose(separate, from: .list)
    await panel.wait()
    #expect(panel.focus(chart).center == p)
    #expect(panel.separate == .list)
    #expect(panel.reading?.height != nil)
    panel.restoreGap()
    #expect(panel.focus(chart) == chart)
    #expect(panel.reading == nil)
    #expect(announcements.count == 3)

    let current = TidePanel(point: p, original: .collapsed, now: now) { announcements.append($0) }
    current.reload([(a, [station])])
    await current.wait()
    let expected = try #require(current.reading)
    #expect(expected.station == station)
    let start = try #require(chart.request?.start)
    current.select(start)
    current.select(expected.day.end - 60)
    current.select(expected.day.end + 900)
    current.tick(now + 3600)
    await current.wait()
    #expect(current.reading?.date == expected.day.end + 900)
    #expect(announcements.count == 4)
    current.select(now, now: true)
    current.tick(now + 7200)
    await current.wait()
    #expect(current.reading?.date == now + 7200)
    current.reload([(a, [])])
    await current.wait()
    #expect(current.reading == nil)
    #expect(current.chosen?.station == station)
    #expect(announcements.count == 5)
    #expect(TideDay.reading(-0.034, spoken: true) == "minus 0.03 metres")
  }

  @MainActor @Test func tideVisitMidnight() async throws {
    let station = TideLayer.training.stations[0]
    let now = Date(timeIntervalSince1970: 1_801_349_100)
    let day = TideDay(station: station, date: now)
    #expect(day.day.end == now + 900)
    #expect(day.next.first(where: { $0.high })?.reliable == false)
    #expect(day.next.contains { $0.date >= day.day.end })
    let next = TideDay(station: station, date: day.day.end)
    #expect(next.day.start == day.day.end)
    #expect(Set(next.turns).isDisjoint(with: day.turns))
    let other = TideStation(
      id: "test", name: "B", point: Point(8.926, 44.410), zone: nil, waves: station.waves,
      basis: .greenwichUTCHarmonicZero)
    var chart = Snapshot()
    chart.area = Bounds(Point(8.91, 44.40), Point(8.924, 44.42))
    chart.features = [
      Feature(
        id: "sea", kind: "water",
        paths: [
          [
            Point(8.90, 44.4), Point(8.93, 44.4), Point(8.93, 44.42), Point(8.90, 44.42),
            Point(8.90, 44.4),
          ]
        ])
    ]
    let a = SavedArea(id: UUID(), name: "Test", chart: chart)
    let panel = TidePanel(point: chart.area!.center, original: .collapsed, now: now) { _ in }
    panel.reload([(a, [station, other])])
    await panel.wait()
    let chosen = try #require(panel.options?.local.last)
    #expect(chosen.station == other)
    panel.select(now + 900)
    panel.choose(chosen)
    await panel.wait()
    #expect(panel.reading?.station == other)
    #expect(panel.reading?.date == now + 900)
    panel.reload([(a, [station])])
    await panel.wait()
    #expect(panel.reading == nil)
    panel.choose(try #require(panel.options?.local.first))
    await panel.wait()
    #expect(panel.reading?.station == station)
    #expect(panel.reading?.date == now + 900)
    let direct = TideOptions(point: station.point, sources: [(a, [station, other])], direct: a.id)
    #expect(direct.local.map(\.station) == [station])
  }

  @Test func tideVisitRejectsUnsupportedSeries() {
    let known = TideLayer.training.stations[0]
    for basis in [TideBasis.unknownReference, .unknownClock, .surgeAndTide, .modelSeaLevel] {
      let station = TideStation(
        id: known.id, name: known.name, point: known.point, zone: known.zone, waves: known.waves,
        basis: basis)
      #expect(Harmonics.height(station, at: Harmonics.range.lowerBound) == nil)
      #expect(
        Ticon.select([.init(station: known, span: 1000), .init(station: station, span: 2000)])
          == nil)
    }
  }

#endif

#if DEBUG
  @Test func tideVisitCurveActions() {
    let gauge = TideLayer.training.stations[0]
    for (unix, count) in [(1774785600.0, 93), (1792929600.0, 101)] {
      let day = TideDay(station: gauge, date: Date(timeIntervalSince1970: unix))
      #expect(day.samples.count == count)
      for (i, sample) in day.samples.enumerated() {
        let tap = day.sample(at: Double(i) / Double(count - 1))
        #expect(tap?.date == sample.date)
        #expect(tap?.metres == sample.metres)
      }
    }
    let edge = TideDay(station: gauge, date: Harmonics.range.lowerBound)
    #expect(edge.sample(at: 0)?.metres == nil)
    #expect(edge.sample(at: 0.5)?.metres != nil)
    #expect(edge.sample(at: 1)?.date == edge.day.end)
    #expect(edge.sample(at: .nan) == nil)
  }
#endif
