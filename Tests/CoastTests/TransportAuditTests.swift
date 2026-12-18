#if DEBUG
  import Foundation
  import Testing

  @testable import Coast

  @Test func deniedTransportControls() async throws {
    let audit = TransportAudit(denied: true)
    await TransportAudit.$override.withValue(audit) {
      #expect(await TransportAudit.probe())
      let result = audit.counts
      #expect(result.ranges == 1)
      #expect(result.feeds == 1)
      #expect(result.responses == 0)
      #expect(result.bytes == 0)
    }
  }

  @Test func allowedTransportAccounting() async throws {
    let audit = TransportAudit(denied: false)
    try audit.begin(.range)
    try audit.begin(.feed)
    audit.complete(response: true, bytes: 10)
    audit.complete(response: false, bytes: 2)
    let result = audit.counts
    #expect(result.ranges == 1)
    #expect(result.feeds == 1)
    #expect(result.responses == 1)
    #expect(result.bytes == 12)
  }
#endif
