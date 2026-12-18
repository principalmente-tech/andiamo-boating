#if DEBUG
  import Foundation
  import Testing

  @testable import Coast

  @Test func outingAcrossLaunch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let area = FreeTripCoordinator.detourArea
    for free in [false, true] {
      let outing = PublicOuting(center: Point(8.925, 44.4), scale: 0.001, boat: !free)
      let folder = root.appendingPathComponent(free ? "free" : "guided")
      let journal = TripJournal(directory: folder)
      let book = try outing.plan(area, board: WarningBoard())
      let id = try outing.outbound(book, area, WarningBoard(), journal, free: free)
      let saved = try outing.home(book, area, WarningBoard(), journal)
      #expect(saved.id == id)
      #expect(saved.stops.count == 1)
      #expect(!saved.gaps.isEmpty)
      #expect(saved.sections.count >= 2)
    }
  }
#endif

@Test func helmStackFootprint() {
  #expect(MemoryLayout<TripView>.stride < 2048)
  #expect(MemoryLayout<TripInput>.stride < 256)
  #expect(MemoryLayout<TripEvent>.stride < 256)
}
