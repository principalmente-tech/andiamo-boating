import Foundation

// Use a separate protected database so map recovery and garbage collection
// never select a different generation of the incident ledger.
struct WarningStore: Sendable {
  let directory: URL
  func load() throws -> WarningLog {
    let db = try Database(directory)
    guard let key = try db.text("SELECT hash FROM active WHERE slot=1") else { return WarningLog() }
    let bytes: Data
    let damaged: Bool
    if let primary = try db.block(key) {
      bytes = primary
      damaged = false
    } else {
      // The mirror is the same committed generation. Never fall back to an older
      // generation that may predate a cancellation.
      guard let mirror = try db.get("SELECT data FROM mirror WHERE length(data)<=67108864"),
        digest(mirror) == key
      else { throw CoastError.invalid }
      bytes = mirror
      damaged = true
    }
    var log = try JSONDecoder().decode(WarningLog.self, from: bytes)
    guard log.version == 1 else { throw CoastError.invalid }
    log.compromised = damaged
    return log
  }
  func save(_ log: WarningLog, at now: Date) throws {
    var snapshot = log
    snapshot.purge(at: now, online: false, permitted: { _ in true })
    let db = try Database(directory)
    try db.execute("PRAGMA secure_delete=ON; BEGIN IMMEDIATE")
    defer { try? db.execute("ROLLBACK") }
    let key = try db.put(snapshot)
    try db.execute(
      """
      CREATE TABLE IF NOT EXISTS mirror(data BLOB NOT NULL);
      DELETE FROM mirror;
      INSERT INTO mirror SELECT data FROM blocks WHERE id='\(key)';
      INSERT OR REPLACE INTO active VALUES(1,'\(key)');
      DELETE FROM blocks WHERE id!='\(key)';
      """)
    let verified: WarningLog = try db.decode(key)
    guard verified.version == 1, try db.get("SELECT data FROM mirror") == db.block(key) else {
      throw CoastError.storage
    }
    try db.execute("COMMIT")
  }
}
extension WarningLog {
  @discardableResult mutating func purge(at time: Date, online: Bool, permitted: (Notice) -> Bool)
    -> Bool
  {
    var removed = Set<WarningFamily>()
    events.removeAll { event in
      if permitted(event) && (event.retainUntil.map { $0 > time } ?? online) { return false }
      removed.insert(event.family)
      return true
    }
    for i in checks.indices where removed.contains(checks[i].family) { checks[i].gap = .online }
    return !removed.isEmpty
  }
}
