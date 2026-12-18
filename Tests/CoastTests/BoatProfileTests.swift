import Foundation
import Testing

@testable import Coast

struct BoatProfileTests {
  @Test func legacyAndPartialBoats() throws {
    let legacy = Data(
      #"{"plans":[],"waypoints":[],"notes":[],"recordings":[],"incidents":[]}"#.utf8)
    var book = try JSONDecoder().decode(Personal.self, from: legacy)
    #expect(book.boats.isEmpty)
    try book.start("North", points: [])
    let copy = book.passageID
    let first = BoatProfile()
    let second = BoatProfile(beam: 3)
    try book.saveBoat(first)
    try book.saveBoat(second)
    #expect(first.displayName != second.displayName)
    #expect(book.boats == [first, second])
    #expect(book.current?.width == PassageWidth())
    #expect(book.passageID == copy)
    var edit = BoatEditor(second)
    edit.fields[.beam] = ""
    edit.fields[.length] = "12,5"
    edit.fields[.loadedDraft] = "1.2"
    edit.fields[.airDraft] = "3"
    edit.fields[.engineCount] = "2"
    edit.fields[.power] = "90"
    edit.fields[.capacity] = "180"
    edit.fields[.label] = " Azur "
    edit.fields[.propulsion] = "Diesel"
    edit.fields[.make] = "Volvo"
    edit.fields[.model] = "D3"
    #expect(edit.error(.power) != nil)
    edit.unit = .kW
    let updated = try #require(edit.profile)
    #expect(updated.id == second.id)
    #expect(updated.displayName == "Azur")
    #expect(updated.length == 12.5 && updated.beam == nil)
    #expect(updated.rate == nil && updated.speed == nil)
    #expect(updated.engineCount == 2 && updated.power == 90 && updated.unit == .kW)
    #expect(book.boats.last == second)
    try book.saveBoat(updated)
    #expect(book.boats == [first, updated])
    #expect(BoatEditor(updated).profile == updated)
    var cleared = BoatEditor(updated)
    cleared.fields = [:]
    #expect(cleared.profile == BoatProfile(id: second.id))
    book.deleteBoat(first.id)
    #expect(book.boats == [updated])
  }

  @Test func invalidBoatFields() {
    for field in BoatField.allCases where field.numeric {
      var edit = BoatEditor()
      edit.unit = .hp
      for text in ["-1", "0", "1,2.3", "1e400", "NaN", "inf", "0x1p4"] {
        edit.fields[field] = text
        let permitted =
          text == "0"
          && [.keelMargin, .overheadMargin, .windLimit, .gustLimit, .waveLimit].contains(field)
        #expect((edit.error(field) == nil) == permitted)
        #expect((edit.profile != nil) == permitted)
      }
      edit.fields[field] = "2,5"
      #expect((edit.profile == nil) == (field == .engineCount))
      edit.fields[field] = " "
      #expect(edit.profile != nil)
    }
    var book = Personal()
    #expect(throws: PlotError.self) { try book.saveBoat(BoatProfile(speed: .nan)) }
    #expect(throws: PlotError.self) { try book.saveBoat(BoatProfile(engineCount: 0)) }
    #expect(book.boats.isEmpty)
  }

  private struct Denied: RangeTransport {
    func fetch(_ request: RangeQuery) async throws -> RangeReply {
      Issue.record("Boat library must stay offline")
      throw CoastError.offline
    }
  }

  @Test func boatTransactions() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      try? files.removeItem(at: root)
    }
    let id = UUID()
    var area = Snapshot()
    area.area = Bounds(Point(11, 40), Point(11.1, 40.1))
    area.revisions = ["map", "coast"]
    area.downloaded = Date()
    let store = LocalStore(directory: root)
    try store.promote(area, id: id, name: "Bay", pinned: false)
    let queue = Downloads(directory: root, transport: Denied(), link: { .offline })
    try await queue.open()
    let first = BoatProfile(label: "Private test boat", speed: 9, rate: 24, engineCount: 2)
    let second = BoatProfile(beam: 3.5)
    _ = try await queue.changeBoat(from: nil, to: first)
    _ = try await queue.changeBoat(from: nil, to: second)
    var revised = first
    revised.rate = 36
    _ = try await queue.changeBoat(from: first, to: revised)
    await #expect(throws: PlotError.self) { try await queue.changeBoat(from: first, to: nil) }
    try store.promote(area, id: id, name: "Updated", pinned: false)
    try await queue.remove(id)
    let url = root.appendingPathComponent("personal")
    let durable = try Data(contentsOf: url)
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    await #expect(throws: (any Error).self) { try await queue.changeBoat(from: second, to: nil) }
    #expect(try Data(contentsOf: url) == durable)
    #expect(await queue.personal.boats == [revised, second])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    let reopen = Downloads(directory: root, transport: Denied(), link: { .offline })
    try await reopen.open()
    #expect(await reopen.personal.boats == [revised, second])
    let removed = try await reopen.changeBoat(from: revised, to: nil)
    #expect(removed.boats == [second])
    #expect(try RecordFile<Personal>(url: url).read()?.boats == [second])
  }
}
