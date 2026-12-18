import Foundation
import Testing

@testable import Coast

struct TripJournalTests {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var journal: TripJournal { TripJournal(directory: directory) }
  let first = UUID(), second = UUID()
  let start = Data([0, 255]), end = Data([1])

  @Test func staleWriterAndDeletion() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(start, to: first, expectedCount: 0, finished: false)
    #expect(throws: CoastError.storage) {
      try journal.append(start, to: second, expectedCount: 0, finished: false)
    }
    #expect(throws: CoastError.storage) {
      try journal.append(end, to: first, expectedCount: 0, finished: true)
    }
    #expect(throws: CoastError.storage) { try journal.deleteTrip(first, expectedCount: 1) }
    try journal.append(end, to: first, expectedCount: 1, finished: true)
    #expect(throws: CoastError.storage) {
      try journal.append(start, to: first, expectedCount: 2, finished: false)
    }
    try journal.append(start, to: second, expectedCount: 0, finished: false)
    #expect(throws: CoastError.storage) { try journal.deleteTrip(first, expectedCount: 1) }
    #expect(try journal.readTrips() == [first: [start, end], second: [start]])
    try journal.deleteTrip(first, expectedCount: 2)
    #expect(try journal.readTrips() == [second: [start]])
  }

  @Test func failedEventRollsBackStream() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(start, to: first, expectedCount: 0, finished: false)
    let db = try Database(directory.appendingPathComponent("trips"))
    try db.execute(
      "CREATE TRIGGER full BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'full'); END")
    #expect(throws: CoastError.storage) {
      try journal.append(end, to: first, expectedCount: 1, finished: true)
    }
    #expect(try journal.readTrips() == [first: [start]])
    try db.execute("DROP TRIGGER full")
    try journal.append(end, to: first, expectedCount: 1, finished: true)
    #expect(try journal.readTrips() == [first: [start, end]])
  }

  @Test func truncatedDatabaseCannotBecomeANewLibrary() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(start, to: first, expectedCount: 0, finished: false)
    let file = directory.appendingPathComponent("trips/chart.sqlite")
    try Data().write(to: file)
    #expect(throws: CoastError.storage) { _ = try journal.readTrips() }
    #expect(throws: CoastError.storage) {
      try journal.append(start, to: second, expectedCount: 0, finished: false)
    }
  }

  @Test func unreadableAndNewerVersionsFailClosed() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(start, to: first, expectedCount: 0, finished: false)
    let db = try Database(directory.appendingPathComponent("trips"))
    try db.execute("PRAGMA user_version=99")
    #expect(throws: CoastError.storage) { _ = try journal.readTrips() }
    #expect(throws: CoastError.storage) {
      try journal.append(end, to: first, expectedCount: 1, finished: true)
    }
    try db.execute("PRAGMA user_version=1")
    #expect(try journal.readTrips() == [first: [start]])
    try db.execute("UPDATE events SET payload='Ag=='")
    #expect(throws: CoastError.storage) { _ = try journal.readTrips() }
  }

  @Test func independentOfOldLibraryAndAreaRemoval() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let map: ChartEngine.Extractor = { cells, _, _ in
      Layer(revision: "chart", features: [], covered: cells)
    }
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let queue = Downloads(
      directory: directory, now: { date }, available: { Int.max }, display: map, original: map)
    try await queue.open()
    let region = Bounds(west: 8.9, south: 44.39, east: 8.96, north: 44.42)
    try await queue.enqueue(region, window: RequestWindow(date))
    try await queue.wait()
    let area = try #require(await queue.areas.first)
    var old = Personal()
    old.recordings[first] = [Point(8.92, 44.4)]
    old.incidents[first] = end
    try await queue.savePersonal(old)
    #expect(try journal.readTrips().isEmpty)
    try journal.append(start, to: first, expectedCount: 0, finished: false)
    old.plans.append(Voyage(name: "Kept", outbound: [], home: []))
    let edited = old
    async let saving: Void = queue.savePersonal(edited)
    try journal.append(end, to: first, expectedCount: 1, finished: true)
    try await saving
    try await queue.remove(area.id)
    #expect(try journal.readTrips() == [first: [start, end]])
    try journal.deleteTrip(first, expectedCount: 2)
    let reopened = Downloads(directory: directory, link: { .offline })
    try await reopened.open()
    let records = await reopened.personal
    #expect(records.plans.first?.name == "Kept")
    #expect(records.incidents == old.incidents)
    #expect(records.recordings == old.recordings)
  }
}
