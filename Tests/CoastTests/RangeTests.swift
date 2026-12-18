import Foundation
import Testing

@testable import Coast

struct Transport: RangeTransport {
  let reply: RangeReply
  func fetch(_ query: RangeQuery) async throws -> RangeReply { reply }
}
@Test func rejectMalformed() async throws {
  for reply in [
    RangeReply(
      status: 200, media: "x", contentRange: "bytes 0-1/10", length: 2, validator: "\"a\"",
      body: Data()),
    RangeReply(
      status: 206, media: "x", contentRange: "bytes 1-2/10", length: 2, validator: "\"a\"",
      body: Data([0, 1])),
  ] {
    let archive = RangeArchive(
      url: URL(string: "https://example.org")!, transport: Transport(reply: reply), media: ["x"])
    await #expect(throws: CoastError.self) { try await archive.read(offset: 0, length: 2) }
  }
}

@Test func headersBeforeBody() throws {
  let query = RangeQuery(
    url: URL(string: "https://example.org")!, range: "bytes=1-2", validator: nil, limit: 2,
    media: ["x"])
  for (status, media, length, range) in [
    (200, "x", 2, "bytes 1-2/4"), (206, "wrong", 2, "bytes 1-2/4"), (206, "x", 3, "bytes 1-2/4"),
    (206, "x", 2, "bytes 1-2/2"),
  ] {
    let h = RangeReply(
      status: status, media: media, contentRange: range, length: length, validator: nil,
      body: Data())
    #expect(throws: CoastError.self) {
      _ = try h.validate(query)
      Issue.record("Attempted to start body stream for invalid header")
    }
  }
}

@Test func truncatedOrWeak() async {
  for (tag, body) in [("W/\"x\"", Data([1, 2])), ("\"x\"", Data([1])), ("\"x y\"", Data([1, 2]))] {
    let response = RangeReply(
      status: 206, media: "x", contentRange: "bytes 0-1/10", length: 2, validator: tag, body: body)
    let archive = RangeArchive(
      url: URL(string: "https://example.org")!, transport: Transport(reply: response), media: ["x"])
    await #expect(throws: CoastError.invalid) { try await archive.read(offset: 0, length: 2) }
  }
}
