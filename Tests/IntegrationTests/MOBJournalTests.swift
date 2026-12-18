import Foundation
import Testing

@testable import Coast

struct MOBJournalTests {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var journal: TripJournal { TripJournal(directory: directory) }
  let trip = UUID()
  let original = Data([0, 255]), replacement = Data([0, 1])

  @Test func migrateAndReopen() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(original, to: trip, expectedCount: 0, finished: false)
    let db = try Database(directory.appendingPathComponent("trips"))
    try db.execute("DROP TABLE IF EXISTS mob; PRAGMA user_version=1")
    #expect(try journal.readMOB() == nil)
    #expect(try db.text("PRAGMA user_version") == "2")
    try journal.saveMOB(original, replacing: nil)
    #expect(throws: CoastError.storage) { try journal.saveMOB(replacement, replacing: nil) }
    #expect(try journal.readMOB() == original)
    #expect(try journal.readTrips() == [trip: [original]])
    #expect(throws: CoastError.storage) {
      try journal.append(original, to: UUID(), expectedCount: 0, finished: false)
    }
    try journal.saveMOB(replacement, replacing: original)
    #expect(try journal.readMOB() == replacement)
    try db.execute("UPDATE mob SET payload=x'1234'")
    #expect(throws: CoastError.storage) { _ = try journal.readMOB() }
    #expect(throws: CoastError.storage) { try journal.saveMOB(original, replacing: replacement) }
    try db.execute("DELETE FROM mob")
    #expect(throws: CoastError.storage) { _ = try journal.readMOB() }
  }

  @Test func deleteTripAndMarksTogether() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try journal.append(original, to: trip, expectedCount: 0, finished: false)
    try journal.saveMOB(original, replacing: nil)
    #expect(throws: CoastError.storage) {
      try journal.deleteTrip(trip, expectedCount: 1, mob: replacement, replacing: original)
    }
    try journal.append(replacement, to: trip, expectedCount: 1, finished: true)
    #expect(throws: CoastError.storage) {
      try journal.deleteTrip(trip, expectedCount: 2, mob: replacement, replacing: nil)
    }
    #expect(try journal.readMOB() == original)
    #expect(try journal.readTrips() == [trip: [original, replacement]])
    try journal.deleteTrip(trip, expectedCount: 2, mob: replacement, replacing: original)
    #expect(try journal.readTrips().isEmpty)
    #expect(try journal.readMOB() == replacement)
  }
}
