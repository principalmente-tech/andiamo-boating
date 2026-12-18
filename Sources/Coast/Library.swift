import Foundation

private typealias NameIndex = [String: [String]]

private func folded(_ value: String) -> String {
  value.folding(
    options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
}

private func nameIndex(_ features: [Feature], schema: Int = 3) -> NameIndex {
  var result = NameIndex()
  for feature in features where feature.selectable {
    if schema == 2 {
      if let name = feature.name { result[folded(name), default: []].append(feature.id) }
      continue
    }
    for key in Set((feature.placeNames + feature.stopRoles).map(folded)) {
      result[key, default: []].append(feature.id)
    }
  }
  return result
}

public struct SavedArea: Sendable, Identifiable {
  public let id: UUID
  public let name: String
  public let chart: Snapshot
  public internal(set) var release: ChartRelease
  public let pinnedChart: Snapshot?
  var edition: String?
  var guidedEdition: String?
  var guidedChart: Snapshot?
  public let hasRecovery: Bool
  public let recoveryBytes, reclaimable: Int
  public internal(set) var forecasts = [ForecastSeries]()
  public internal(set) var forecastNotes = [String]()
  public internal(set) var forecastBytes = 0
  public internal(set) var forecastTransfer = 0
  public internal(set) var forecastRequests = 0
  public internal(set) var forecastRevision: UUID?
  var acquiredForecasts = Set<Date>()
  public internal(set) var forecastWindow: RequestWindow?
  private let names: [String: [String]]

  public init(
    id: UUID, name: String, chart: Snapshot, pinnedChart: Snapshot? = nil,
    hasRecovery: Bool = false, recoveryBytes: Int = 0, reclaimable: Int = 0
  ) {
    self.id = id
    self.name = name
    self.chart = chart
    release = ChartRelease(chart)
    self.pinnedChart = pinnedChart
    self.hasRecovery = hasRecovery
    self.recoveryBytes = recoveryBytes
    self.reclaimable = reclaimable
    names = nameIndex(chart.features)
  }

  public func lookup(_ name: String) -> [Feature] {
    let prefix = folded(name)
    let ids = Set(names.filter { $0.key.hasPrefix(prefix) }.values.joined())
    return chart.features.filter { ids.contains($0.id) }
  }
}

extension Bounds {
  // Include both neighbors when an object's edge lands exactly on a cell seam.
  fileprivate func cells(in area: Bounds, verified: Set<Bounds>) -> [Bounds] {
    var result = [Bounds]()
    for x in (Int(ceil(max(west, area.west) * 10)) - 1)...Int(floor(min(east, area.east) * 10)) {
      for y
        in (Int(ceil(max(south, area.south) * 10)) - 1)...Int(floor(min(north, area.north) * 10))
      {
        let cell = Bounds(
          west: Double(x) / 10, south: Double(y) / 10, east: Double(x + 1) / 10,
          north: Double(y + 1) / 10)
        if verified.contains(cell) && intersects(cell) { result.append(cell) }
      }
    }
    return result
  }
}

private struct Edition: Codable {
  let schema: Int
  let view: Snapshot
  let sections: [Section]
  let names: String
}

private struct Reading {
  var chart: Snapshot
  var damaged: Bool
}

func quoted(_ value: String) -> String {
  "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
}

private func camera(_ chart: Snapshot) -> Snapshot {
  var view = Snapshot()
  view.center = chart.center
  view.span = chart.span
  view.selectedID = chart.selectedID
  view.first = chart.first
  view.second = chart.second
  return view
}

private func checkedName(_ name: String) throws -> String {
  guard !name.contains("\0"), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
    throw CoastError.invalid
  }
  return quoted(name)
}

extension Database {
  fileprivate func readEdition(_ key: String) throws -> Reading {
    let manifest: Edition = try decode(key)
    var chart = manifest.view
    guard [2, 3].contains(manifest.schema), chart.features.isEmpty, let area = chart.area,
      area.supported
    else {
      throw CoastError.invalid
    }
    let holes = Set(chart.holes)
    let cells = area.cells.filter { !holes.contains($0) }
    guard cells == manifest.sections.map(\.bounds), holes.count + cells.count == area.cells.count
    else { throw CoastError.invalid }
    var features = [String: [Feature]]()
    var destinations = [String: Set<Bounds>]()
    var damaged = false
    for entry in manifest.sections {
      do {
        guard entry.chunks.count == 1 else { throw CoastError.invalid }
        let section: Section = try decode(entry.chunks[0])
        guard section.bounds == entry.bounds else { throw CoastError.invalid }
        var pending = [String: [Feature]]()
        for chunk in section.chunks where features[chunk] == nil {
          pending[chunk] = try decode(chunk, as: [Feature].self)
        }
        features.merge(pending) { current, _ in current }
        for key in section.chunks { destinations[key, default: []].insert(entry.bounds) }
      } catch CoastError.invalid {
        damaged = true
        chart.holes.append(entry.bounds)
      }
    }
    let verified = Set(cells).subtracting(chart.holes)
    for (chunk, items) in features {
      for item in items {
        guard let footprint = item.footprint, area.intersects(footprint),
          Set(footprint.cells(in: area, verified: verified)) == destinations[chunk]
        else { throw CoastError.invalid }
      }
    }
    chart.features = features.values.joined().sorted { $0.id < $1.id }
    if !damaged {
      do {
        let names: NameIndex = try decode(manifest.names)
        damaged = names != nameIndex(chart.features, schema: manifest.schema)
      } catch CoastError.invalid {
        // Rebuild lookup only from independently verified geometry.
        damaged = true
      }
    }
    if damaged {
      chart.messages.insert("Incomplete · Saved detail missing. Update to repair.", at: 0)
    }
    chart.validateView()
    return Reading(chart: chart, damaged: damaged)
  }

  fileprivate func build(_ snapshot: Snapshot) throws -> (revision: String, metadata: String) {
    guard let area = snapshot.area, area.supported else { throw CoastError.invalid }
    var view = snapshot
    view.features = []
    view.stretches = nil
    view.detail = nil
    view.names = nil
    let metadata = try put(view)
    let all = area.cells
    let missing = Set(snapshot.holes)
    guard missing.count == snapshot.holes.count, missing.isSubset(of: all) else {
      throw CoastError.invalid
    }
    let cells = all.filter { !missing.contains($0) }
    let verifiedCells = Set(cells)
    var groups = [[Bounds]: [Feature]]()
    var identities = Set<String>()
    let sorted = snapshot.features.sorted { $0.id < $1.id }
    for item in sorted {
      try Task.checkCancellation()
      guard let box = item.footprint, area.intersects(box), !item.id.isEmpty,
        identities.insert(item.id).inserted,
        item.paths.allSatisfy({ !$0.isEmpty })
      else { throw CoastError.invalid }
      let refs = box.cells(in: area, verified: verifiedCells)
      guard !refs.isEmpty else { throw CoastError.invalid }
      groups[refs, default: []].append(item)
    }
    var index = [Bounds: [String]]()
    var blocks: Set<String> = [metadata]
    for (refs, items) in groups {
      for start in stride(from: 0, to: items.count, by: 256) {
        let hash = try put(Array(items[start..<min(start + 256, items.count)]))
        blocks.insert(hash)
        for cell in refs { index[cell, default: []].append(hash) }
      }
    }
    let sections = try cells.map { cell in
      let section = Section(bounds: cell, chunks: (index[cell] ?? []).sorted())
      let hash = try put(section)
      blocks.insert(hash)
      return Section(bounds: cell, chunks: [hash])
    }
    let names = try put(nameIndex(sorted))
    blocks.insert(names)
    let key = try put(Edition(schema: 3, view: view, sections: sections, names: names))
    blocks.insert(key)
    for block in blocks {
      try execute("INSERT OR IGNORE INTO refs VALUES('\(key)','\(block)')")
    }
    let verified = try readEdition(key)
    guard !verified.damaged, verified.chart.features == sorted,
      verified.chart.holes == snapshot.holes,
      verified.chart.revisions == snapshot.revisions, verified.chart.area == area
    else { throw CoastError.invalid }
    return (key, metadata)
  }

  fileprivate func prepareGuidance() throws {
    try execute(
      """
      CREATE TABLE IF NOT EXISTS guided(
        area TEXT PRIMARY KEY REFERENCES areas(uuid),
        revision TEXT NOT NULL REFERENCES blocks(id), plan TEXT
      )
      """)
  }
  fileprivate func cleanup() throws {
    try execute(
      """
      DELETE FROM refs WHERE revision NOT IN (SELECT current FROM areas UNION SELECT previous FROM areas WHERE previous IS NOT NULL UNION SELECT pin FROM areas WHERE pin IS NOT NULL UNION SELECT revision FROM guided);
      DELETE FROM blocks WHERE id NOT IN (SELECT block FROM refs UNION SELECT hash FROM camera);
      """)
  }

  fileprivate func legacyID() throws -> UUID {
    guard let key = try text("SELECT hash FROM active WHERE slot=1"),
      let data = Data(base64Encoded: key), data.count == 32
    else { throw CoastError.invalid }
    // Repeating a failed migration must target the same area on retry.
    return UUID(uuid: data.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
  }

  fileprivate func migrate(_ old: Snapshot) throws {
    try execute(
      """
      CREATE TABLE areas(uuid TEXT PRIMARY KEY,name TEXT NOT NULL,current TEXT NOT NULL REFERENCES blocks(id),metadata TEXT NOT NULL REFERENCES blocks(id),previous TEXT REFERENCES blocks(id),pin TEXT REFERENCES blocks(id),recovered INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE refs(revision TEXT REFERENCES blocks(id),block TEXT REFERENCES blocks(id),PRIMARY KEY(revision,block));
      CREATE INDEX owners ON refs(block);
      CREATE TABLE camera(slot INTEGER PRIMARY KEY,hash TEXT NOT NULL REFERENCES blocks(id));
      INSERT INTO camera VALUES(1,'\(try put(camera(old)))');
      """)
    if let area = old.area {
      let built = try build(old)
      let name = area.suggestedName
      try execute(
        "INSERT INTO areas(uuid,name,current,metadata) VALUES('\(try legacyID())',\(try checkedName(name)),'\(built.revision)','\(built.metadata)')"
      )
    }
    try execute("DELETE FROM active; PRAGMA user_version=2")
    try prepareGuidance()
    try cleanup()
  }
}

extension LocalStore {
  private func transaction<T>(_ body: (Database) throws -> T) throws -> T {
    let db = try Database(directory)
    try db.execute("BEGIN IMMEDIATE")
    defer { try? db.execute("ROLLBACK") }
    switch try db.text("PRAGMA user_version") {
    case "0": try db.migrate(load(db))
    case "2": break
    default: throw CoastError.unsupported
    }
    try db.prepareGuidance()
    let result = try body(db)
    try Task.checkCancellation()
    try db.execute("COMMIT")
    return result
  }

  private func legacy<T>(_ failure: Error, _ read: (Database, Snapshot) throws -> T) throws -> T {
    let db = try Database(directory)
    try db.execute("BEGIN")
    defer { try? db.execute("ROLLBACK") }
    guard try db.text("PRAGMA user_version") == "0" else { throw failure }
    return try read(db, load(db))
  }

  public func view() throws -> Snapshot {
    do {
      return try transaction { db in
        guard let key = try db.text("SELECT hash FROM camera WHERE slot=1") else {
          throw CoastError.invalid
        }
        return try db.decode(key)
      }
    } catch { return try legacy(error) { _, old in camera(old) } }
  }

  public func updateView(_ snapshot: Snapshot) throws {
    try transaction { db in
      let key = try db.put(camera(snapshot))
      guard let old = try db.text("SELECT hash FROM camera WHERE slot=1"), old != key else {
        return
      }
      try db.execute(
        "UPDATE camera SET hash='\(key)' WHERE slot=1; DELETE FROM blocks WHERE id=\(quoted(old)) AND id NOT IN (SELECT block FROM refs WHERE block=\(quoted(old)))"
      )
    }
  }

  public func read() throws -> Snapshot {
    let saved = try library(now: .distantPast, permitted: true)
    let camera = try view()
    guard var chart = saved.first?.chart else { return camera }
    chart.span = camera.span
    chart.center = camera.center
    chart.first = camera.first
    chart.second = camera.second
    chart.selectedID = camera.selectedID
    chart.validateView()
    return chart
  }

  public func write(_ snapshot: Snapshot) throws {
    let db = try Database(directory)
    if try db.text("PRAGMA user_version") == "0" && db.get("SELECT 1 FROM active") == nil {
      try writeLegacy(snapshot)
    } else {
      try updateView(snapshot)
    }
  }

  public func promote(_ snapshot: Snapshot, id: UUID, name: String, pinned: Bool) throws {
    guard snapshot.revisions.count == 2, snapshot.revisions.allSatisfy({ !$0.isEmpty }),
      snapshot.downloaded != nil,
      let area = snapshot.area, snapshot.holes.count < area.cells.count
    else { throw CoastError.invalid }
    try transaction { db in
      let current = try db.text("SELECT current FROM areas WHERE uuid='\(id)'")
      let old = try current.flatMap { try db.readIfPresent($0) }
      let candidate = try db.build(snapshot.retainingRestrictions(from: old?.chart))
      let value = try checkedName(name)
      if current != nil {
        guard snapshot.holes.isEmpty else { throw CoastError.invalid }
        let previous = old?.damaged == false ? "current" : "previous"
        let pin = pinned ? "coalesce(pin,current)" : "pin"
        try db.execute(
          """
          UPDATE areas SET name=\(value),previous=\(previous),pin=\(pin),current='\(candidate.revision)',metadata='\(candidate.metadata)',recovered=0 WHERE uuid='\(id)'
          """)
      } else {
        try db.execute(
          "INSERT INTO areas(uuid,name,current,metadata) VALUES('\(id)',\(value),'\(candidate.revision)','\(candidate.metadata)')"
        )
      }
      try db.cleanup()
      guard try db.text("SELECT current FROM areas WHERE uuid='\(id)'") == candidate.revision,
        try db.block(candidate.revision) != nil
      else { throw CoastError.invalid }
    }
  }

  public func rename(_ id: UUID, name: String) throws {
    try transaction { db in
      try db.execute("UPDATE areas SET name=\(try checkedName(name)) WHERE uuid='\(id)'")
    }
  }

  func protectGuidance(in book: Personal) throws {
    try transaction { db in
      if let plan = try db.text("SELECT plan FROM guided WHERE plan IS NOT NULL LIMIT 1"),
        !book.plans.contains(where: { $0.id.uuidString == plan })
      {
        throw CoastError.invalid
      }
    }
  }
  public func releasePin(_ id: UUID) throws {
    try transaction { db in
      try db.execute("UPDATE areas SET pin=NULL WHERE uuid='\(id)'")
      try db.cleanup()
    }
  }

  public func remove(_ id: UUID, recoveryOnly: Bool, pinned: Bool) throws {
    try transaction { db in
      if recoveryOnly {
        try db.execute("UPDATE areas SET previous=NULL WHERE uuid='\(id)'")
      } else {
        guard !pinned,
          try db.text("SELECT revision FROM guided WHERE area='\(id)'") == nil,
          try db.text("SELECT pin FROM areas WHERE uuid='\(id)' AND pin IS NOT NULL") == nil
        else { throw CoastError.unsupported }
        try db.execute("DELETE FROM areas WHERE uuid='\(id)'")
      }
      try db.cleanup()
    }
    // Legacy databases have no pointer map. Compact only after the durable deletion.
    // A full disk may defer compaction, but SQLite can reuse those pages in place.
    if let db = try? Database(directory), (try? db.text("PRAGMA auto_vacuum")) == "0" {
      try? db.execute("PRAGMA auto_vacuum=FULL; VACUUM")
    }
  }

  public func library(now: Date, permitted: Bool) throws -> [SavedArea] {
    do {
      return try transaction { db in
        let rows = try db.rows(
          "SELECT uuid,name,current,metadata,previous,pin,recovered FROM areas ORDER BY rowid")
        var result = [SavedArea]()
        for row in rows {
          guard let id = UUID(uuidString: row[0]) else { throw CoastError.invalid }
          var recovered = row[6] == "1"
          var reading = try db.readIfPresent(row[2])
          let expired = (reading?.chart.expires ?? .distantFuture) <= now
          var previous = row[4]
          if permitted && (reading?.damaged != false || expired),
            let fallback = try db.readIfPresent(previous),
            !fallback.damaged, (fallback.chart.expires ?? .distantFuture) > now
          {
            var restored = fallback
            let latest = try? db.decode(row[3], as: Snapshot.self)
            if let layers = latest?.layers {
              restored.chart.layers = Supplement.resolve(
                previous: restored.chart.layers ?? [], updates: layers, now: now)
            }
            let replacement = try db.build(restored.chart)
            try db.execute(
              "UPDATE areas SET current='\(replacement.revision)',metadata='\(replacement.metadata)',previous=NULL,recovered=1 WHERE uuid='\(id)'"
            )
            try db.cleanup()
            reading = restored
            recovered = true
            previous = ""
          }
          var chart: Snapshot
          if let good = reading {
            chart = good.chart
          } else {
            chart = (try? db.decode(row[3], as: Snapshot.self)) ?? Snapshot()
            chart.holes = chart.area?.cells ?? []
            chart.messages = ["Incomplete · Update to repair missing detail"]
            chart.validateView()
          }
          if !permitted || (chart.expires ?? .distantFuture) <= now {
            chart.features = []
            chart.holes = chart.area?.cells ?? []
            chart.messages = [
              permitted ? CoastError.expired.rawValue : CoastError.unsupported.rawValue
            ]
            chart.validateView()
          } else if recovered {
            chart.messages.insert(
              "Recovered earlier map · Coverage may have changed. Update to repair.", at: 0)
          }
          if let layers = chart.layers {
            chart.layers = Supplement.resolve(previous: [], updates: layers, now: now)
          }
          var pinned: Snapshot?
          if permitted, let pin = try db.readIfPresent(row[5]), !pin.damaged,
            (pin.chart.expires ?? .distantFuture) > now
          {
            pinned = pin.chart
          }
          let binding = try db.text("SELECT revision FROM guided WHERE area='\(id)'")
          let sizes = try db.sizes(id)
          result.append(
            SavedArea(
              id: id, name: row[1], chart: chart, pinnedChart: pinned,
              hasRecovery: !previous.isEmpty,
              recoveryBytes: sizes.recovery, reclaimable: sizes.all))
          let index = result.count - 1
          if reading?.damaged == false, permitted {
            result[index].edition = try db.text("SELECT current FROM areas WHERE uuid='\(id)'")
          }
          result[index].guidedEdition = binding
          if permitted, let binding, binding != result[index].edition,
            let pin = try db.readIfPresent(binding), !pin.damaged, pin.chart.current(now)
          {
            result[index].guidedChart = pin.chart
          }
        }
        return result
      }
    } catch {
      return try legacy(error) { db, old in
        guard let area = old.area else { return [] }
        var chart = old
        if !permitted || (chart.expires ?? .distantFuture) <= now {
          chart.features = []
          chart.holes = area.cells
          chart.messages = [
            permitted ? CoastError.expired.rawValue : CoastError.unsupported.rawValue
          ]
          chart.validateView()
        }
        return [SavedArea(id: try db.legacyID(), name: area.suggestedName, chart: chart)]
      }
    }
  }
}

extension Database {
  fileprivate func readIfPresent(_ key: String) throws -> Reading? {
    guard !key.isEmpty else { return nil }
    do { return try readEdition(key) } catch CoastError.invalid { return nil }
  }
  fileprivate func sizes(_ id: UUID) throws -> (all: Int, recovery: Int) {
    func sum(_ exclude: String) throws -> Int {
      let sql = """
        WITH live AS (SELECT current AS k FROM areas WHERE uuid!='\(id)' UNION SELECT previous FROM areas WHERE uuid!='\(id)' UNION SELECT pin FROM areas UNION SELECT revision FROM guided \(exclude))
        SELECT coalesce(sum(length(data)),0) FROM blocks
          WHERE id IN (SELECT block FROM refs WHERE revision IN (SELECT current FROM areas WHERE uuid='\(id)' UNION SELECT previous FROM areas WHERE uuid='\(id)'))
          AND id NOT IN (SELECT block FROM refs JOIN live ON revision=k)
        """
      return Int(try text(sql) ?? "") ?? 0
    }
    return try (sum(""), sum("UNION SELECT current FROM areas WHERE uuid='\(id)'"))
  }
}
