import CSQLite
import Foundation

#if os(Linux)
  import COpenSSL
#else
  import CryptoKit
#endif

public protocol ChartStore: Sendable {
  func read() throws -> Snapshot
  func write(_ snapshot: Snapshot) throws
}

package func digest(_ data: Data) -> String {
  #if os(Linux)
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = data.withUnsafeBytes {
      SHA256($0.bindMemory(to: UInt8.self).baseAddress, data.count, &bytes)
    }
  #else
    let bytes = SHA256.hash(data: data)
  #endif
  return Data(bytes).base64EncodedString()
}

struct Section: Codable {
  let bounds: Bounds
  let chunks: [String]
}
private struct Manifest: Codable {
  let schema: Int
  let view: Snapshot
  let sections: [Section]
}

// SQLite connections live for a single transaction, never across suspension.
final class Database {
  let handle: OpaquePointer
  func text(_ sql: String) throws -> String? {
    guard let data = try get(sql) else { return nil }
    guard let value = String(data: data, encoding: .utf8) else { throw CoastError.invalid }
    return value
  }
  func decode<T: Decodable>(_ key: String, as: T.Type = T.self) throws -> T {
    guard let data = try block(key), let item = try? JSONDecoder().decode(T.self, from: data) else {
      throw CoastError.invalid
    }
    return item
  }
  func rows(_ sql: String) throws -> [[String]] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw CoastError.storage
    }
    defer { sqlite3_finalize(stmt) }
    var result = [[String]]()
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        result.append(
          (0..<sqlite3_column_count(stmt)).map { i in
            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
          })
      default: throw CoastError.storage
      }
    }
  }
  init(_ directory: URL, legacy: Bool = false) throws {
    var root = directory
    let files = FileManager.default
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    #if os(iOS)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try root.setResourceValues(values)
      try files.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: root.path)
    #endif
    var db: OpaquePointer?
    let path = root.appendingPathComponent("chart.sqlite").path
    let fresh = !files.fileExists(atPath: path)
    guard sqlite3_open(path, &db) == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw CoastError.storage
    }
    handle = db
    sqlite3_busy_timeout(db, 5_000)
    if fresh && !legacy { try execute("PRAGMA auto_vacuum=FULL") }
    #if os(iOS)
      try files.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: path)
    #endif
    try execute(
      """
      PRAGMA foreign_keys=ON;
      CREATE TABLE IF NOT EXISTS blocks(id TEXT PRIMARY KEY, data BLOB NOT NULL);
      CREATE TABLE IF NOT EXISTS active(slot INTEGER PRIMARY KEY, hash TEXT NOT NULL REFERENCES blocks(id));
      """)
  }
  deinit { sqlite3_close(handle) }
  func execute(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw CoastError.storage }
  }
  func get(_ sql: String) throws -> Data? {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw CoastError.storage
    }
    defer { sqlite3_finalize(stmt) }
    switch sqlite3_step(stmt) {
    case SQLITE_DONE: return nil
    case SQLITE_ROW:
      guard let bytes = sqlite3_column_blob(stmt, 0) else { throw CoastError.invalid }
      return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
    default: throw CoastError.storage
    }
  }
  func block(_ id: String) throws -> Data? {
    guard id.count == 44, Data(base64Encoded: id)?.count == 32,
      let data = try get("SELECT data FROM blocks WHERE length(data)<=67108864 AND id='\(id)'"),
      digest(data) == id
    else { return nil }
    return data
  }
  func put<T: Encodable>(_ item: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(item)
    guard data.count <= 64 << 20 else { throw CoastError.invalid }
    let key = digest(data)
    var stmt: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        handle,
        "INSERT INTO blocks VALUES('\(key)',?) ON CONFLICT(id) DO UPDATE SET data=excluded.data WHERE data != excluded.data",
        -1, &stmt, nil) == SQLITE_OK
    else { throw CoastError.storage }
    defer { sqlite3_finalize(stmt) }
    try data.withUnsafeBytes { bytes in
      guard sqlite3_bind_blob64(stmt, 1, bytes.baseAddress, UInt64(data.count), nil) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_DONE
      else { throw CoastError.storage }
      sqlite3_clear_bindings(stmt)
    }
    guard try block(key) == data else { throw CoastError.storage }
    return key
  }
}

public struct LocalStore: ChartStore {
  public let directory: URL
  public init(directory: URL) { self.directory = directory }

  public func writeLegacy(_ snapshot: Snapshot) throws {
    let db = try Database(directory, legacy: true)
    try db.execute("BEGIN IMMEDIATE")
    guard
      try db.get("SELECT 1 FROM active UNION SELECT 1 FROM sqlite_master WHERE name='areas'") == nil
    else { throw CoastError.storage }
    defer { try? db.execute("ROLLBACK") }
    var view = snapshot
    view.features = []
    let missing = Set(snapshot.holes)
    let cells = (snapshot.area?.cells ?? []).filter { !missing.contains($0) }
    var index = [Bounds: [String]]()
    // Keep crossing objects intact and reference one immutable copy from each side.
    var groups = [[Bounds]: [Feature]]()
    for item in snapshot.features {
      guard let box = item.footprint else { throw CoastError.invalid }
      let refs = cells.filter(box.intersects)
      if !refs.isEmpty { groups[refs, default: []].append(item) }
    }
    for (refs, objects) in groups {
      try Task.checkCancellation()
      let id = try db.put(objects)
      for cell in refs { index[cell, default: []].append(id) }
    }
    let sections = try cells.map { cell in
      let section = Section(bounds: cell, chunks: (index[cell] ?? []).sorted())
      return Section(bounds: cell, chunks: [try db.put(section)])
    }
    let key = try db.put(Manifest(schema: 1, view: view, sections: sections))
    try db.execute("INSERT OR REPLACE INTO active VALUES(1,'\(key)')")
    let keep = Set(index.values.flatMap { $0 } + sections.flatMap(\.chunks) + [key])
    try db.execute(
      "DELETE FROM blocks WHERE id NOT IN (" + keep.map { "'\($0)'" }.joined(separator: ",") + ")")
    _ = try load(db)
    try Task.checkCancellation()
    try db.execute("COMMIT")
  }

  private func manifest(_ db: Database) throws -> (String, Manifest)? {
    guard let bytes = try db.get("SELECT CAST(hash AS BLOB) FROM active WHERE slot=1") else {
      return nil
    }
    let decoder = JSONDecoder()
    guard let key = String(data: bytes, encoding: .utf8), let payload = try db.block(key) else {
      throw CoastError.invalid
    }
    let manifest = try decoder.decode(Manifest.self, from: payload)
    guard manifest.schema == 1 else { throw CoastError.invalid }
    return (key, manifest)
  }
  func load(_ db: Database) throws -> Snapshot {
    guard let (_, manifest) = try manifest(db) else { return Snapshot() }
    let decoder = JSONDecoder()
    var chart = manifest.view
    var seen = Set<String>()
    for entry in manifest.sections {
      do {
        guard let key = entry.chunks.first, let data = try db.block(key) else {
          throw CoastError.invalid
        }
        let section = try decoder.decode(Section.self, from: data)
        guard section.bounds == entry.bounds else { throw CoastError.invalid }
        var verified = [String: [Feature]]()
        for id in section.chunks where !seen.contains(id) {
          guard let block = try db.block(id) else { throw CoastError.invalid }
          verified[id] = try decoder.decode([Feature].self, from: block)
        }
        for (id, items) in verified {
          seen.insert(id)
          chart.features += items
        }
      } catch CoastError.storage { throw CoastError.storage } catch {
        chart.holes.append(entry.bounds)
      }
    }
    if chart.holes.count > manifest.view.holes.count {
      chart.messages.insert("Incomplete · Saved detail missing", at: 0)
    }
    chart.features.sort { $0.id < $1.id }
    chart.validateView()
    return chart
  }
}
