import CSQLite
import Foundation

public protocol TripStorage: Sendable {
  func appendBound(
    _ data: Data, to id: UUID, expectedCount: Int, finished: Bool, editions: [UUID: String],
    plan: UUID?) throws
  func readTrips() throws -> [UUID: [Data]]
  func append(_ data: Data, to id: UUID, expectedCount: Int, finished: Bool) throws
  func deleteTrip(_ id: UUID, expectedCount: Int) throws
  func readMOB() throws -> Data?
  func saveMOB(_ data: Data, replacing: Data?) throws
  func deleteTrip(_ id: UUID, expectedCount: Int, mob: Data, replacing: Data?) throws
}

extension TripStorage {
  public func appendBound(
    _ data: Data, to id: UUID, expectedCount: Int, finished: Bool, editions: [UUID: String],
    plan: UUID?
  ) throws {
    try append(data, to: id, expectedCount: expectedCount, finished: finished)
  }

  public func readMOB() throws -> Data? { nil }
  public func saveMOB(_ data: Data, replacing: Data?) throws { throw CoastError.storage }
  public func deleteTrip(_ id: UUID, expectedCount: Int, mob: Data, replacing: Data?) throws {
    throw CoastError.storage
  }
}

/// A separate protected database keeps chart eviction and personal snapshot saves
/// independent of the log. Legacy coordinate lists stay in their original record.
public struct TripJournal: TripStorage {
  private let directory: URL

  public init(directory: URL) {
    self.directory = directory.appendingPathComponent("trips")
  }

  private func transaction<T>(charts: Bool = false, _ body: (Database) throws -> T) throws -> T {
    // SQLite treats zero length as a new file, even after a torn write.
    let file = directory.appendingPathComponent("chart.sqlite")
    if FileManager.default.fileExists(atPath: file.path),
      try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0
    {
      throw CoastError.storage
    }
    let db = try Database(directory)
    if charts {
      let file = directory.deletingLastPathComponent().appendingPathComponent("chart.sqlite")
      guard FileManager.default.fileExists(atPath: file.path) else { throw CoastError.storage }
      try db.execute("ATTACH DATABASE \(quoted(file.path)) AS library")
    }
    try db.execute("PRAGMA secure_delete=ON; BEGIN IMMEDIATE")
    defer { try? db.execute("ROLLBACK") }
    switch try db.text("PRAGMA user_version") {
    case "0":
      try db.execute(
        """
        CREATE TABLE trips(
          id TEXT PRIMARY KEY, count INTEGER NOT NULL CHECK(count>0),
          finished INTEGER NOT NULL CHECK(finished IN (0,1))
        );
        CREATE UNIQUE INDEX unfinished ON trips(finished) WHERE finished=0;
        CREATE TABLE events(
          trip TEXT NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL, payload BLOB NOT NULL, checksum TEXT NOT NULL,
          PRIMARY KEY(trip,ordinal)
        ) WITHOUT ROWID;
        """)
      fallthrough
    case "1":
      try db.execute(
        """
        CREATE TABLE IF NOT EXISTS mob(
          slot INTEGER PRIMARY KEY CHECK(slot=1),
          payload BLOB NOT NULL, checksum TEXT NOT NULL
        );
        INSERT OR IGNORE INTO mob VALUES(1,x'00','empty');
        PRAGMA user_version=2;
        """)
    case "2": break
    default: throw CoastError.storage
    }
    let result = try body(db)
    try db.execute("COMMIT")
    return result
  }

  private func checksum(_ id: UUID, _ ordinal: Int, _ finished: Bool, _ data: Data) -> String {
    digest(Data("\(id.uuidString)/\(ordinal)/\(finished)/".utf8) + data)
  }

  // Keep identifiers and location payloads out of SQLite diagnostic SQL.
  private func statement(
    _ db: Database, _ id: UUID, _ sql: String, run: (OpaquePointer) throws -> Void
  ) throws {
    try id.uuidString.withCString { value in
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db.handle, sql, -1, &statement, nil) == SQLITE_OK, let statement
      else {
        throw CoastError.storage
      }
      defer { sqlite3_finalize(statement) }
      guard sqlite3_bind_text(statement, 1, value, -1, nil) == SQLITE_OK else {
        throw CoastError.storage
      }
      try run(statement)
    }
  }

  private func edit(_ db: Database, _ id: UUID, _ sql: String) throws {
    try statement(db, id, sql) { stmt in
      guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db.handle) == 1 else {
        throw CoastError.storage
      }
    }
  }

  public func readTrips() throws -> [UUID: [Data]] {
    try transaction { db in
      guard try db.rows("PRAGMA foreign_key_check").isEmpty else { throw CoastError.storage }
      var trips = [UUID: [Data]]()
      for row in try db.rows("SELECT id,count,finished FROM trips") {
        guard let id = UUID(uuidString: row[0]), let count = Int(row[1]), count > 0,
          ["0", "1"].contains(row[2])
        else { throw CoastError.storage }
        let sql = "SELECT ordinal,payload,checksum FROM events WHERE trip=? ORDER BY ordinal"
        try statement(db, id, sql) { stmt in
          var events = [Data]()
          for index in 0..<count {
            guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int64(stmt, 0) == index,
              let bytes = sqlite3_column_blob(stmt, 1), let hash = sqlite3_column_text(stmt, 2)
            else { throw CoastError.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            let final = row[2] == "1" && index == count - 1
            guard String(cString: hash) == checksum(id, index, final, data) else {
              throw CoastError.storage
            }
            events.append(data)
          }
          guard sqlite3_step(stmt) == SQLITE_DONE else { throw CoastError.storage }
          trips[id] = events
        }
      }
      return trips
    }
  }

  public func append(_ data: Data, to id: UUID, expectedCount: Int, finished: Bool) throws {
    try write(
      data, to: id, expectedCount: expectedCount, finished: finished, editions: nil, plan: nil)
  }

  public func appendBound(
    _ data: Data, to id: UUID, expectedCount: Int, finished: Bool, editions: [UUID: String],
    plan: UUID?
  ) throws {
    try write(
      data, to: id, expectedCount: expectedCount, finished: finished, editions: editions, plan: plan
    )
  }

  // Use SQLite's multi-file rollback journal so a torn attachment can never
  // publish a leg without retaining the exact chart blocks used to check it.
  private func write(
    _ data: Data, to id: UUID, expectedCount: Int, finished: Bool, editions: [UUID: String]?,
    plan: UUID?
  ) throws {
    guard !data.isEmpty else { throw CoastError.storage }
    try transaction(charts: editions != nil) { db in
      if let editions {
        try db.execute("DELETE FROM library.guided")
        for (area, key) in editions {
          guard try db.text("SELECT current FROM library.areas WHERE uuid='\(area)'") == key else {
            throw PlotError.stale
          }
          try db.execute(
            "INSERT INTO library.guided VALUES('\(area)',\(quoted(key)),\(plan.map { quoted($0.uuidString) } ?? "NULL"))"
          )
        }
        try db.execute(
          """
          DELETE FROM library.refs WHERE revision NOT IN
            (SELECT current FROM library.areas UNION SELECT previous FROM library.areas WHERE previous IS NOT NULL
             UNION SELECT pin FROM library.areas WHERE pin IS NOT NULL UNION SELECT revision FROM library.guided);
          DELETE FROM library.blocks WHERE id NOT IN (SELECT block FROM library.refs UNION SELECT hash FROM library.camera);
          """)
      }
      if expectedCount == 0 {
        guard !finished else { throw CoastError.storage }
        try edit(db, id, "INSERT INTO trips VALUES(?,1,0)")
      } else {
        try edit(
          db, id,
          """
          UPDATE trips SET count=count+1,finished=\(finished ? 1 : 0)
          WHERE id=? AND finished=0 AND count=\(expectedCount)
          """)
      }
      let hash = checksum(id, expectedCount, finished, data)
      try data.withUnsafeBytes { bytes in
        try statement(db, id, "INSERT INTO events VALUES(?,\(expectedCount),?,'\(hash)')") { stmt in
          guard
            sqlite3_bind_blob64(stmt, 2, bytes.baseAddress, UInt64(data.count), nil) == SQLITE_OK,
            sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db.handle) == 1
          else { throw CoastError.storage }
        }
      }
    }
  }

  private func readMOB(_ db: Database) throws -> Data? {
    guard let hash = try db.text("SELECT checksum FROM mob WHERE slot=1"),
      let data = try db.get("SELECT payload FROM mob WHERE slot=1")
    else { throw CoastError.storage }
    // Only the initial row represents no incidents. A missing row is corruption.
    if hash == "empty" && data == Data([0]) { return nil }
    guard digest(data) == hash else { throw CoastError.storage }
    return data
  }

  public func readMOB() throws -> Data? {
    try transaction { try readMOB($0) }
  }

  private func saveMOB(_ db: Database, _ data: Data, replacing: Data?) throws {
    guard !data.isEmpty, try readMOB(db) == replacing else { throw CoastError.storage }
    let sql = "UPDATE mob SET payload=?,checksum='\(digest(data))' WHERE slot=1"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db.handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw CoastError.storage
    }
    defer { sqlite3_finalize(stmt) }
    try data.withUnsafeBytes { bytes in
      guard sqlite3_bind_blob64(stmt, 1, bytes.baseAddress, UInt64(data.count), nil) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db.handle) == 1
      else { throw CoastError.storage }
      sqlite3_clear_bindings(stmt)
    }
  }

  public func saveMOB(_ data: Data, replacing: Data?) throws {
    try transaction { try saveMOB($0, data, replacing: replacing) }
  }

  private func deleteTrip(_ db: Database, _ id: UUID, expectedCount: Int) throws {
    try edit(db, id, "DELETE FROM trips WHERE id=? AND finished=1 AND count=\(expectedCount)")
  }

  public func deleteTrip(_ id: UUID, expectedCount: Int) throws {
    try transaction { try deleteTrip($0, id, expectedCount: expectedCount) }
  }

  public func deleteTrip(_ id: UUID, expectedCount: Int, mob: Data, replacing: Data?) throws {
    try transaction { db in
      try deleteTrip(db, id, expectedCount: expectedCount)
      try saveMOB(db, mob, replacing: replacing)
    }
  }
}
