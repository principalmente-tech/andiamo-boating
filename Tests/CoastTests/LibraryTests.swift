import CSQLite
import Foundation
import Testing

@testable import Coast

private struct LibraryFixture {
  let store = LocalStore(
    directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
  let id = UUID()
  var chart: Snapshot {
    var s = Snapshot()
    s.area = Bounds(Point(8.94, 44.31), Point(9.15, 44.38))
    s.holes = [s.area!.cells.last!]
    s.downloaded = Date(timeIntervalSince1970: 10)
    s.features = [
      Feature(
        id: "p", kind: "pier", name: "Μώλος", paths: [[Point(8.98, 44.33), Point(9.02, 44.34)]])
    ]
    s.revisions = ["display", "original"]
    s.center = s.features[0].position
    s.span = 0.02
    s.selectedID = "p"
    return s
  }
  var next: Snapshot {
    var s = chart
    s.holes = []
    s.downloaded = Date(timeIntervalSince1970: 20)
    s.features += [Feature(id: "z", kind: "light", name: "Lanterna", paths: [[Point(9.13, 44.36)]])]
    return s
  }
  func execute(_ sql: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard
      sqlite3_open(store.directory.appendingPathComponent("chart.sqlite").path, &db) == SQLITE_OK,
      sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    else { throw CoastError.storage }
  }
  func library() throws -> [SavedArea] {
    try store.library(now: Date(), permitted: true)
  }
  func cleanup() { try? FileManager.default.removeItem(at: store.directory) }
}

@Test func verifyLibraryMigration() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.writeLegacy(f.chart)
  try f.execute(
    "CREATE TRIGGER interrupt BEFORE DELETE ON active BEGIN SELECT RAISE(ABORT,'interrupt'); END")
  #expect(try f.store.read() == f.chart)
  #expect(throws: CoastError.storage) { try f.store.updateView(Snapshot()) }
  try f.execute("DROP TRIGGER interrupt")
  let first = try #require(try f.library().first)
  #expect(first.chart == f.chart)
  #expect(first.lookup("μωλ") == f.chart.features)
  try f.store.rename(first.id, name: "D'Αθήνα")
  try f.store.promote(f.next, id: f.id, name: "B", pinned: false)
  let all = try f.library()
  #expect(all.count == 2)
  #expect(all.first?.name == "D'Αθήνα" && all.first?.id == first.id)
  #expect(try f.store.view().selectedID == "p")
}

@Test func verifyLibraryRollbackAndRecovery() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.promote(f.chart, id: f.id, name: "A", pinned: false)
  try f.execute(
    "CREATE TRIGGER interrupt BEFORE UPDATE ON areas BEGIN SELECT RAISE(ABORT,'interrupt'); END")
  #expect(throws: CoastError.storage) {
    try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  }
  #expect(try f.library().first?.chart == f.chart)
  try f.execute("DROP TRIGGER interrupt")
  try f.store.promote(f.next, id: f.id, name: "A", pinned: true)
  #expect(try f.library().first?.pinnedChart == f.chart)
  #expect(throws: CoastError.self) { try f.store.remove(f.id, recoveryOnly: false, pinned: true) }
  try f.store.releasePin(f.id)
  #expect(try f.library().first!.recoveryBytes > 0)
  try f.execute(
    "UPDATE blocks SET data=x'00' WHERE id IN (SELECT json_extract(CAST(data AS TEXT),'$.names') FROM blocks JOIN areas ON current=blocks.id)"
  )
  for _ in 0..<2 {
    let recovered = try #require(try f.library().first)
    #expect(recovered.chart.downloaded == f.chart.downloaded)
    #expect(recovered.chart.holes == f.chart.holes)
    #expect(!recovered.hasRecovery)
    #expect(recovered.chart.messages.first?.contains("Recovered") == true)
  }
}

@Test func verifyLibrarySharedChunkAndRemoval() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  let second = UUID()
  try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  try f.store.promote(f.next, id: second, name: "B", pinned: false)
  #expect(try f.library().allSatisfy { $0.reclaimable == 0 })
  try f.execute("UPDATE blocks SET data=x'00' WHERE CAST(data AS TEXT) LIKE '[{%\"id\":\"p\"%'")
  for saved in try f.library() {
    #expect(saved.chart.holes.count == 2)
    #expect(saved.chart.selectedID == nil)
    #expect(saved.lookup("μωλ").isEmpty)
    #expect(saved.chart.features.map(\.id) == ["z"])
  }
  try f.execute(
    "CREATE TRIGGER interrupt BEFORE DELETE ON blocks BEGIN SELECT RAISE(ABORT,'interrupt'); END")
  try f.store.remove(f.id, recoveryOnly: false, pinned: false)
  #expect(throws: CoastError.storage) {
    try f.store.remove(second, recoveryOnly: false, pinned: false)
  }
  #expect(try f.library().first!.reclaimable > 0)
  try f.execute("DROP TRIGGER interrupt")
  try f.store.remove(second, recoveryOnly: false, pinned: false)
  #expect(try f.library().isEmpty)
}

@Test func verifyLibraryCorruptCandidateAndExpiredRecovery() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  var old = f.chart
  old.expires = Date(timeIntervalSince1970: 100)
  try f.store.promote(old, id: f.id, name: "A", pinned: false)
  try f.execute(
    "CREATE TRIGGER corrupt AFTER UPDATE ON areas BEGIN UPDATE blocks SET data=x'00' WHERE id=NEW.current; END"
  )
  #expect(throws: CoastError.invalid) {
    try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  }
  try f.execute("DROP TRIGGER corrupt")
  try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  try f.execute("UPDATE blocks SET data=x'00' WHERE CAST(data AS TEXT) LIKE '[{%\"id\":\"z\"%'")
  let saved = try #require(try f.library().first)
  #expect(saved.chart.downloaded == f.next.downloaded)
  #expect(saved.chart.holes == f.chart.holes)
  #expect(saved.chart.features == f.chart.features)
  #expect(try f.store.library(now: Date(), permitted: false).first!.chart.features.isEmpty)
}

@Test func verifyLibraryOptionalRecovery() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.promote(f.chart, id: f.id, name: "A", pinned: false)
  var latest = f.next
  latest.layers = [
    Supplement(subject: "Forecast", bounds: latest.area!, downloaded: latest.downloaded!)
  ]
  try f.store.promote(latest, id: f.id, name: "A", pinned: false)
  try f.execute("UPDATE blocks SET data=x'00' WHERE id=(SELECT current FROM areas)")
  for _ in 0..<2 {
    let saved = try #require(try f.library().first)
    #expect(saved.chart.downloaded == f.chart.downloaded)
    #expect(saved.chart.layers == latest.layers)
  }
}

@Test func verifyLibraryPinOutlivesRecovery() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.promote(f.chart, id: f.id, name: "A", pinned: false)
  try f.store.promote(f.next, id: f.id, name: "A", pinned: true)
  var fresh = f.next
  fresh.downloaded = Date(timeIntervalSince1970: 50)
  try f.store.promote(fresh, id: f.id, name: "A", pinned: true)
  try f.store.remove(f.id, recoveryOnly: true, pinned: true)
  let area = try #require(try f.library().first)
  #expect(!area.hasRecovery)
  #expect(area.chart.downloaded == fresh.downloaded)
  #expect(area.pinnedChart == f.chart)
  #expect(throws: CoastError.unsupported) {
    try f.store.remove(f.id, recoveryOnly: false, pinned: false)
  }
  try f.store.releasePin(f.id)
  try f.store.remove(f.id, recoveryOnly: false, pinned: false)
  #expect(try f.library().isEmpty)
}

@Test func verifyLibraryCorruptBackup() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.promote(f.chart, id: f.id, name: "A", pinned: false)
  try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  try f.execute("UPDATE blocks SET data=x'00' WHERE id=(SELECT previous FROM areas)")
  #expect(try f.library().first?.chart == f.next)
  try f.execute("UPDATE blocks SET data=x'00' WHERE CAST(data AS TEXT) LIKE '[{%\"id\":\"z\"%'")
  let area = try #require(try f.library().first)
  #expect(area.chart.downloaded == f.next.downloaded)
  #expect(area.chart.features == f.chart.features)
  #expect(area.chart.holes == f.chart.holes)
}

@Test func verifyLibraryInvalidProposal() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.promote(f.next, id: f.id, name: "A", pinned: false)
  var invalid = f.next
  invalid.features.append(invalid.features.first!)
  #expect(throws: CoastError.invalid) {
    try f.store.promote(invalid, id: f.id, name: "A", pinned: false)
  }
  invalid = f.next
  invalid.revisions.removeLast()
  #expect(throws: CoastError.invalid) {
    try f.store.promote(invalid, id: f.id, name: "A", pinned: false)
  }
  invalid = f.next
  invalid.holes = [Bounds(Point(8.956, 44.31), Point(9.023, 44.34))]
  #expect(throws: CoastError.invalid) {
    try f.store.promote(invalid, id: UUID(), name: "A", pinned: false)
  }
  #expect(throws: CoastError.invalid) {
    try f.store.promote(f.chart, id: f.id, name: "A", pinned: false)
  }
  #expect(try f.library().first?.chart == f.next)
}

@Test func verifyLibraryFallbackIdentity() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  try f.store.writeLegacy(f.chart)
  try f.execute(
    "CREATE TRIGGER interrupt BEFORE DELETE ON active BEGIN SELECT RAISE(ABORT,'interrupt'); END")
  let fallback = try #require(try f.library().first)
  #expect(fallback.chart == f.chart)
  #expect(try f.store.view().selectedID == f.chart.selectedID)
  try f.execute("DROP TRIGGER interrupt")
  try f.store.rename(fallback.id, name: "Saved")
  let saved = try #require(try f.library().first)
  #expect(saved.id == fallback.id)
  #expect(saved.name == "Saved")
}

@Test func verifyLibraryReturnsDiskSpace() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  var chart = f.next
  let path = (0..<10_000).map { Point(8.95 + Double($0) / 100_000, 44.34) }
  chart.features.append(Feature(id: "long", kind: "coastline", paths: [path]))
  try f.store.promote(chart, id: f.id, name: "A", pinned: false)
  let db = f.store.directory.appendingPathComponent("chart.sqlite")
  // URL resource values can cache the first size on Darwin. Stat the file
  // independently on each side of the committed deletion.
  func bytes() throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: db.path)
    return try #require(attributes[.size] as? NSNumber).intValue
  }
  let total = try bytes()
  let saved = try #require(try f.library().first)
  #expect(saved.reclaimable > 100_000)
  try f.store.remove(f.id, recoveryOnly: false, pinned: false)
  let remaining = try bytes()
  #expect(remaining < total - 100_000)
}

@Test func rawPlaceIndex() throws {
  let f = LibraryFixture()
  defer { f.cleanup() }
  var chart = f.next
  let place = Feature(
    id: "z2", kind: "restaurant", name: "Καφέ", paths: [[chart.center]],
    tags: ["alt_name": "Auberge;Café"])
  chart.features.append(place)
  try f.store.promote(chart, id: f.id, name: "A", pinned: false)
  let first = try #require(try f.library().first)
  #expect(first.lookup("cafe") == [place])
  #expect(first.lookup("restaurant") == [place])
  #expect(first.chart.listingsIncomplete)
}
