import Foundation
import Testing

@testable import Coast

struct PassageStateTests {
  let a = Point(11.1, 40.1)
  let b = Point(11.2, 40.1)
  let c = Point(11.3, 40.1)
  let d = Point(11.4, 40.1)
  let e = Point(11.5, 40.1)

  private var chart: Snapshot {
    var chart = Snapshot()
    chart.area = Bounds(Point(11, 40), Point(12, 41))
    chart.features = [
      Feature(id: "coast", kind: "coastline", paths: [[Point(11, 39), Point(11, 42)]])
    ]
    chart.revisions = ["map", "shore"]
    chart.downloaded = Date()
    return chart
  }

  private func result(_ book: Personal) throws -> PassageResult {
    return try PassageResult(
      book, areas: [SavedArea(id: UUID(), name: "Bay", chart: chart)], board: WarningBoard())
  }

  private func reopen(_ book: Personal) throws -> Personal {
    try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(book))
  }

  private func approve(_ book: inout Personal) throws {
    let review = try result(book)
    try book.approve(review, current: review)
  }

  @Test func generatedOriginsSurviveEditsAndReverse() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    try book.useSuggestion([a, b, c, e], generated: [1, 2])
    try approve(&book)
    book = try reopen(book)
    try book.change([a, d, b, c, e])
    #expect(book.current?.generated(.out) == [2, 3])
    try book.change([a, d, c, b, e], reorderedFrom: 2)
    #expect(book.current?.generated(.out) == [2])
    try book.change([a, d, e, b, e])
    #expect(book.current?.generated(.out) == [])
    book = try reopen(book)
    book.undo()
    try book.change([a, c, b, e])
    #expect(book.current?.generated(.out) == [1])
    try book.addReturn(reverse: true)
    #expect(book.current?.generated(.home) == [2])
    #expect(try !result(book).reviewed)
    book.openPassage(book.passageID)
    book.discard()
    #expect(book.current?.generated(.out) == [1, 2])
    #expect(try result(book).reviewed)
  }

  @Test func useAndUndoBothDirections() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    try approve(&book)
    try book.useSuggestion([a, c, e], generated: [1])
    #expect(try !result(book).reviewed)
    try book.useSuggestion([e, d, a], generated: [1], newReturn: true)
    book = try reopen(book)
    #expect(book.direction == .home)
    #expect(book.path == [e, d, a])
    #expect(throws: PlotError.self) {
      try book.useSuggestion([e, b, a], generated: [1], newReturn: true)
    }
    book.undo()
    #expect(book.direction == .out)
    #expect(book.path == [a, c, e])
    #expect(book.current?.hasDraft(.home) == false)
    #expect(book.current?.generated(.out) == [1])
    book.undo()
    #expect(book.path == [a, e])
    #expect(try result(book).reviewed)
  }

  @Test func widthStagesBothAndRestoresPendingReview() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    let initial = try PassageWidth(beam: 2, extra: nil)
    let wider = try PassageWidth(beam: 2, extra: 1)
    try book.setWidth(initial)
    try approve(&book)
    try book.addReturn(reverse: true)
    try approve(&book)
    try book.setWidth(wider)
    #expect(book.current?.paired == true)
    #expect(try !result(book).reviewed)
    #expect(try result(book).active.width == wider)
    try approve(&book)
    #expect(book.current?.selectedWidth == initial)
    try book.useSuggestion([e, b, a], generated: [1])
    #expect(try !result(book).reviewed)
    book = try reopen(book)
    book.undo()
    #expect(try result(book).reviewed)
    book.openPassage(book.passageID)
    #expect(try result(book).readyToReplace)
    var copy = book
    copy.discard()
    #expect(copy.current?.width == initial)
    #expect(try result(copy).reviewed)
    copy = book
    copy.undo()
    #expect(copy.current?.width == initial)
    #expect(try result(copy).reviewed)
    try approve(&book)
    #expect(book.current?.selectedWidth == wider)
    #expect(book.current?.paired == false)
    #expect(try result(book).reviewed)
    book.openPassage(book.passageID, .home)
    #expect(try result(book).reviewed)
  }

  @Test func rejectedAnchorChangeDoesNotCreateDraft() throws {
    var book = Personal()
    try book.start("Bay", points: [a, b, e])
    try approve(&book)
    #expect(throws: PlotError.self) { try book.useSuggestion([a, e], generated: []) }
    #expect(throws: PlotError.self) { try book.useSuggestion([a, b, e], generated: [1]) }
    #expect(book.current?.hasDraft(.out) == false)
    #expect(try result(book).reviewed)
  }

  @Test func undoNewReturnRestoresIndependentWidthReview() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    try approve(&book)
    let width = try PassageWidth(beam: 3, extra: 1)
    try book.setWidth(width)
    try book.useSuggestion([e, b, a], generated: [1], newReturn: true)
    try approve(&book)
    #expect(book.current?.paired == true)
    #expect(book.current?.home == [])
    book.undo()
    #expect(book.direction == .out)
    #expect(book.current?.paired == false)
    try approve(&book)
    #expect(book.current?.selectedWidth == width)
  }

  @Test func returnReviewedFirstCommitsPassageWidth() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    let width = try PassageWidth(beam: 3, extra: 1)
    try book.setWidth(width)
    try book.addReturn(reverse: true)
    try approve(&book)
    book.openPassage(book.passageID)
    book.undo()
    #expect(book.current?.width == width)
    #expect(book.current?.selectedWidth == width)
  }

  private struct Denied: RangeTransport {
    func fetch(_ request: RangeQuery) async throws -> RangeReply {
      Issue.record("Unexpected transport while replacing a pair")
      throw CoastError.offline
    }
  }

  @Test func interruptedPairReplacement() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      try? files.removeItem(at: root)
    }
    try LocalStore(directory: root).promote(chart, id: UUID(), name: "Bay", pinned: false)
    let queue = Downloads(directory: root, transport: Denied(), link: { .offline })
    try await queue.open()
    var book = Personal()
    try book.start("Bay", points: [a, e])
    try approve(&book)
    try book.addReturn(reverse: true)
    try approve(&book)
    let width = try PassageWidth(beam: 3, extra: nil)
    try book.setWidth(width)
    try book.useSuggestion([e, d, a], generated: [1])
    try approve(&book)
    book.openPassage(book.passageID)
    try book.useSuggestion([a, b, e], generated: [1])
    try await queue.savePersonal(book)
    let last = try PassageResult(book, areas: await queue.areas, board: await queue.warnings())
    #expect(last.readyToReplace)
    let data = root.appendingPathComponent("personal")
    let old = try Data(contentsOf: data)
    let revision = await queue.revision
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    await #expect(throws: (any Error).self) { try await queue.approvePassage(last) }
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    #expect(await queue.revision == revision + 1)
    #expect(try Data(contentsOf: data) == old)
    #expect(await queue.personal.current?.outbound == [a, e])
    let fresh = Downloads(directory: root, transport: Denied(), link: { .offline })
    try await fresh.open()
    let pending = await fresh.personal
    #expect(pending.current?.home == [e, a])
    #expect(pending.current?.selectedWidth == PassageWidth())
    #expect(pending.current?.width == width)
    #expect(pending.current?.generated(.home) == [1])
    let replaced = try await fresh.approvePassage(last)
    #expect(replaced.current?.outbound == [a, b, e])
    #expect(replaced.current?.home == [e, d, a])
    #expect(replaced.current?.selectedWidth == width)
  }

  @Test func undoAfterOtherReviewStillNeedsJointReplacement() throws {
    var book = Personal()
    try book.start("Bay", points: [a, e])
    try approve(&book)
    try book.addReturn(reverse: true)
    try approve(&book)
    try book.setWidth(PassageWidth(beam: 3, extra: nil))
    try approve(&book)
    try book.useSuggestion([e, b, a], generated: [1])
    book.openPassage(book.passageID)
    try approve(&book)
    book.openPassage(book.passageID, .home)
    book.undo()
    #expect(try result(book).readyToReplace)
    #expect(try !result(book).reviewed)
    try approve(&book)
    #expect(book.current?.paired == false)
    #expect(try result(book).reviewed)
  }
}
