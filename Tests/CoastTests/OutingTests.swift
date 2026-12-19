#if DEBUG
  import Foundation
  import Testing

  @testable import Coast

  @Test func fixDuringLoad() {
    let start = Date()
    let previous = TripFix(point: Point(8.922, 44.406), time: start, error: 6)
    let input = TripFix(point: PublicOuting.loadPoint, time: start + 0.7, error: 3)
    #expect(input.reliable(at: input.time, precise: true, after: previous))
    #expect(input.point != previous.point)
  }

  @Test func publicScaleResume() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let journal = TripJournal(directory: folder)
    var chart = Snapshot()
    chart.area = Bounds(Point(8.9, 44.1), Point(9.35, 44.35))
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(8.9, 44.349), Point(9.35, 44.349)]])
    ]
    chart.downloaded = Date()
    let area = SavedArea(id: UUID(), name: "Exercise", chart: chart)
    let outing = PublicOuting.coast(dense: true)
    let board = WarningBoard()
    let book = try outing.plan(area, board: board)
    let id = try outing.outbound(book, area, board, journal, free: true, pauseAtTurn: true)
    let trip = try outing.home(book, area, board, journal, divert: true)
    #expect(trip.id == id && trip.sections.count >= 3)
  }

  @Test func outingAcrossLaunch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let sample = FreeTripCoordinator.detourArea
    let store = LocalStore(directory: root)
    var chart = sample.chart
    chart.revisions = ["display", "original"]
    chart.downloaded = Date()
    try store.promote(chart, id: sample.id, name: "Coast", pinned: false)
    let area = try #require(try store.library(now: Date(), permitted: true).first)
    #expect(area.edition != nil)
    for free in [false, true] {
      let outing = PublicOuting(center: Point(8.925, 44.4), scale: 0.001, boat: !free)
      let folder = root.appendingPathComponent(free ? "free" : "guided")
      let journal = TripJournal(directory: folder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try FileManager.default.copyItem(
        at: root.appendingPathComponent("chart.sqlite"),
        to: folder.appendingPathComponent("chart.sqlite"))
      let book = try outing.plan(area, board: WarningBoard())
      let id = try outing.outbound(book, area, WarningBoard(), journal, free: free)
      let saved = try outing.home(book, area, WarningBoard(), journal)
      #expect(saved.id == id)
      #expect(saved.stops.count == 1)
      #expect(!saved.gaps.isEmpty)
      #expect(saved.sections.count >= 2)
      #expect(saved.alarmEvents.contains { $0.category == .hazard })
      #expect(saved.sections[0].route.path[0].lat != saved.sections[0].route.path[1].lat)
      let alternate = try PublicOuting.repeatJournal(in: folder, cold: false)
      let repeatID = try outing.outbound(
        book, area, WarningBoard(), alternate, free: true, pauseAtTurn: true)
      let cold = try PublicOuting.repeatJournal(in: folder, cold: true)
      let diverted = try outing.home(book, area, WarningBoard(), cold, divert: true)
      #expect(diverted.id == repeatID)
      #expect(diverted.sections.count >= 3)
      #expect(diverted.stops.count == 1)
    }
  }
#endif

@Test func helmStackFootprint() {
  #expect(MemoryLayout<TripView>.stride < 2048)
  #expect(MemoryLayout<TripInput>.stride < 256)
  #expect(MemoryLayout<TripEvent>.stride < 256)
}
