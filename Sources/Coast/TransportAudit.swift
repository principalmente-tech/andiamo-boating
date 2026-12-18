#if DEBUG
  import Foundation
  import Synchronization

  /// Count attempts before a URLSession task exists. No URLs or payloads leave the transport.
  public final class TransportAudit: Sendable {
    public struct Counts: Sendable {
      public fileprivate(set) var ranges = 0, feeds = 0, responses = 0, bytes = 0
    }
    enum Path { case range, feed }
    private let totals = Mutex(Counts())
    public var counts: Counts { totals.withLock { $0 } }
    private let denied: Bool
    init(denied: Bool) { self.denied = denied }

    #if targetEnvironment(simulator)
      public static let shared = TransportAudit(
        denied: ProcessInfo.processInfo.environment["ANDIAMO_DENY_NETWORK"] == "1")
    #else
      public static let shared = TransportAudit(denied: false)
    #endif

    // Keep package tests independent while simulator launches use a process-wide policy.
    @TaskLocal static var override: TransportAudit?
    static var current: TransportAudit { override ?? shared }

    func begin(_ path: Path) throws {
      totals.withLock {
        switch path {
        case .range: $0.ranges += 1
        case .feed: $0.feeds += 1
        }
      }
      if denied {
        switch path {
        case .range: throw CoastError.offline
        case .feed: throw URLError(.notConnectedToInternet)
        }
      }
    }

    func complete(response: Bool, bytes: Int) {
      totals.withLock {
        if response { $0.responses += 1 }
        $0.bytes += bytes
      }
    }

    public static func probe() async -> Bool {
      guard current.denied, let url = URL(string: "https://control.invalid/") else { return false }
      let query = RangeQuery(url: url, range: "bytes=0-0", validator: nil, limit: 1, media: [])
      let before = current.counts
      do {
        _ = try await HTTPTransport().fetch(query)
        return false
      } catch CoastError.offline {
      } catch { return false }
      do {
        _ = try await warningGET(url, 1, false)
        return false
      } catch let error as URLError where error.code == .notConnectedToInternet {
        let after = current.counts
        return after.ranges > before.ranges && after.feeds > before.feeds && after.responses == 0
          && after.bytes == 0
      } catch { return false }
    }
  }
#endif
