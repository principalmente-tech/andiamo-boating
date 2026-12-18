import Foundation
import Testing

@testable import Coast

// Synthetic incidents. The production transport is never used by the reader.
@Test(.enabled(if: ProcessInfo.processInfo.environment["WARNING_REPLAY"] != nil))
func warningReplay() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["WARNING_REPLAY"]))
  let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
  let overlap = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
  let water = Bounds(Point(5.90, 43.08), Point(5.98, 43.12))
  let time = Date(timeIntervalSince1970: 1_790_000_000)
  let credit = "[PING](https://portail.ping-info-nautique.fr/) · Exercise"
  func closure(_ name: String) -> Notice {
    Notice(
      authority: "FR03", series: "AVURNAV TOULON", identifier: name, issued: time, start: time,
      end: time + 6000, kind: .closure, title: "Exercise", wording: "Synthetic closure",
      scope: "Training", credit: credit, shapes: [.point(water.center)])
  }
  if env["REPLAY_MODE"] == "write" {
    let maps = LocalStore(directory: root)
    var chart = Snapshot()
    chart.area = water
    chart.downloaded = time
    chart.revisions = ["a", "b"]
    for target in [id, overlap] {
      try maps.promote(chart, id: target, name: "Training", pinned: false)
    }
    let ledger = WarningStore(directory: root.appendingPathComponent("warnings"))
    var log = WarningLog()
    for target in [id, overlap] {
      log.apply(
        Bulletin(notices: [closure("A"), closure("B")]), family: .navigation, area: target,
        bounds: water, at: time)
    }
    try ledger.save(log, at: time)
    var cancel = closure("C")
    cancel.issued = time + 10
    cancel.start = time + 15
    cancel.action = .cancel
    cancel.references = ["A"]
    log.apply(
      Bulletin(notices: [cancel]), family: .navigation, area: id, bounds: water, at: time + 10)
    try ledger.save(log, at: time + 10)
    let warningDB = try Database(ledger.directory)
    try warningDB.execute(
      "CREATE TRIGGER stop BEFORE DELETE ON mirror BEGIN SELECT RAISE(ABORT,'interrupt'); END")
    #expect(throws: CoastError.storage) { try ledger.save(WarningLog(), at: time + 20) }
    try warningDB.execute("DROP TRIGGER stop")
    chart.downloaded = time + 20
    chart.features = [Feature(id: "light", kind: "light", name: "Fixture", paths: [[water.center]])]
    try maps.promote(chart, id: id, name: "Training", pinned: false)
    try maps.remove(overlap, recoveryOnly: false, pinned: false)
    let db = try Database(root)
    try db.execute(
      "UPDATE blocks SET data=x'00' WHERE id IN (SELECT json_extract(CAST(data AS TEXT),'$.names') FROM blocks JOIN areas ON current=blocks.id)"
    )
    return
  }
  let queue = Downloads(
    directory: root, now: { time + 50 }, warningsEnabled: true, link: { .offline })
  await queue.useWarningTransport { _, _, _ in
    Issue.record("Unexpected network")
    throw WarningGap.offline
  }
  try await queue.open()
  #expect(await queue.areas.count == 1)
  #expect(await queue.areas.first?.chart.downloaded == time)
  try await queue.refreshWarnings(id)
  try await queue.wait()
  let board = await queue.warnings()
  let result = board.summary([id])
  #expect(board.notice(closure("A").id)?.endedAt == time + 15)
  #expect(result.current.map(\.id) == [closure("B").id])
  #expect(result.current.first?.credit == credit)
  #expect(result.current.first?.shapes == [.point(water.center)])
  #expect(result.checks.first?.successful == time + 10)
  #expect(result.checks.first?.gap == .offline)
  #expect(result.checks.first?.attempted == time + 50)
}
