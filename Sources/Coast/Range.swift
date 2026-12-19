import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum CoastError: String, LocalizedError, Sendable {
  case invalid = "Invalid detail. Try downloading again."
  case mixed = "Map changed during download. Try again."
  case offline = "Offline or unreachable. Saved charts remain available."
  case rateLimited = "Too many requests. Try later."
  case unsupported = "Outside supported coverage or detail unavailable."
  case expired = "Map expired. Download again."
  case storage = "Unable to save chart. Check available space."
  public var errorDescription: String? { rawValue }
}

public struct RangeQuery: Sendable {
  public let url: URL
  public let range: String
  public let validator: String?
  public let limit: Int
  public let media: Set<String>
  var mobileAllowed = false
  var meter: ResponseMeter?
}
public struct RangeReply: Sendable {
  public let status: Int
  public let media, contentRange: String
  public let length: Int
  public let validator: String?
  public let body: Data

  var strongValidator: String? {
    guard let tag = validator, tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
      tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) })
    else { return nil }
    return tag
  }

  func validate(_ query: RangeQuery) throws -> Int {
    switch status {
    case 412: throw CoastError.mixed
    case 429: throw CoastError.rateLimited
    case 404, 410: throw CoastError.expired
    case 500...599: throw CoastError.offline
    case 206: break
    default: throw CoastError.invalid
    }
    guard query.media.contains(media.lowercased()), length == query.limit,
      contentRange.hasPrefix("bytes "),
      let total = Int(contentRange.split(separator: "/").last ?? ""), total >= length
    else { throw CoastError.invalid }
    let start =
      query.range.hasPrefix("bytes=-")
      ? total - length : Int(query.range.dropFirst(6).prefix(while: { $0 != "-" })) ?? -1
    guard start >= 0, start <= total - length,
      contentRange == "bytes \(start)-\(start+length-1)/\(total)"
    else { throw CoastError.invalid }
    if let pinned = query.validator, pinned != validator { throw CoastError.mixed }
    return total
  }
}
public protocol RangeTransport: Sendable {
  func fetch(_ request: RangeQuery) async throws -> RangeReply
}

public actor RangeArchive {
  let url: URL, transport: any RangeTransport, media: Set<String>, immutable: Bool
  public private(set) var size: Int?
  public private(set) var validator: String?
  private var failed = false
  public init(url: URL, transport: any RangeTransport, media: Set<String>, immutable: Bool = false)
  {
    self.url = url
    self.transport = transport
    self.media = media
    self.immutable = immutable
  }
  public func read(offset: Int, length: Int) async throws -> Data {
    guard offset >= 0, length > 0, offset <= Int.max - length, offset + length <= size ?? Int.max
    else { throw CoastError.invalid }
    return try await load("bytes=\(offset)-\(offset+length-1)", length)
  }
  public func tail(length: Int) async throws -> Data { try await load("bytes=-\(length)", length) }
  private func load(_ range: String, _ length: Int) async throws -> Data {
    guard length > 0, length <= 16 << 20, !failed else { throw CoastError.invalid }
    try Task.checkCancellation()
    let request = RangeQuery(
      url: url, range: range, validator: validator, limit: length, media: media)
    do {
      let reply = try await transport.fetch(request)
      try Task.checkCancellation()
      let total = try reply.validate(request)
      guard !failed,
        size == nil
          || (size == total && (immutable && validator == nil || validator == reply.validator))
      else { throw CoastError.mixed }
      guard media.contains(reply.media.lowercased()), reply.body.count == length else {
        throw CoastError.invalid
      }
      if let tag = reply.strongValidator {
        validator = tag
      } else if !immutable {
        throw CoastError.invalid
      }
      size = total
      return reply.body
    } catch let e as CoastError {
      if e == .mixed || e == .invalid { failed = true }
      throw e
    }
  }
}

public final class HTTPTransport: Sendable, RangeTransport {
  private let session: URLSession
  private let delegate = RangeDelegate()
  public init() {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 150
    config.timeoutIntervalForResource = 240
    config.httpMaximumConnectionsPerHost = 6
    session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
  }
  deinit { session.invalidateAndCancel() }
  public func fetch(_ query: RangeQuery) async throws -> RangeReply {
    guard query.url.scheme == "https" else { throw CoastError.invalid }
    #if DEBUG
      try TransportAudit.current.begin(.range)
    #endif
    var request = URLRequest(url: query.url)
    #if os(iOS)
      request.allowsCellularAccess = query.mobileAllowed
      request.allowsConstrainedNetworkAccess = false
    #endif
    request.setValue(query.range, forHTTPHeaderField: "Range")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue(query.validator, forHTTPHeaderField: "If-Match")
    let task = session.dataTask(with: request)
    #if os(iOS)
      if ProcessInfo.processInfo.isLowPowerModeEnabled {
        task.priority = URLSessionTask.lowPriority
      }
    #endif
    try Task.checkCancellation()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        delegate.start(task, query, continuation)
      }
    } onCancel: {
      self.delegate.cancel(task)
    }
  }
}

// Only the serial delegate queue touches headers and body after registration.
private final class RangeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private final class Transfer {
    var received = 0
    let query: RangeQuery, completion: CheckedContinuation<RangeReply, any Error>
    var header: RangeReply?, failure: Error?, body = Data()
    init(_ query: RangeQuery, _ completion: CheckedContinuation<RangeReply, any Error>) {
      self.query = query
      self.completion = completion
    }
  }
  private let lock = NSLock()
  private var transfers = [Int: Transfer]()
  func start(
    _ task: URLSessionDataTask, _ query: RangeQuery,
    _ continuation: CheckedContinuation<RangeReply, any Error>
  ) {
    lock.withLock { transfers[task.taskIdentifier] = Transfer(query, continuation) }
    #if os(Linux)
      if ProcessInfo.processInfo.environment["ANDIAMO_DENY_NETWORK"] == "1" {
        fatalError("Offline replay attempted a transfer")
      }
    #endif
    task.resume()
    if Task.isCancelled { task.cancel() }
  }
  func cancel(_ task: URLSessionTask) {
    // A cancellation before registration is handled by start after resume.
    if transfer(task) != nil { task.cancel() }
  }
  private func transfer(_ task: URLSessionTask) -> Transfer? {
    lock.withLock { transfers[task.taskIdentifier] }
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard let t = transfer(dataTask), let http = response as? HTTPURLResponse else {
      return completionHandler(.cancel)
    }
    if http.statusCode == 429 {
      t.query.meter?.rateLimited(http.value(forHTTPHeaderField: "Retry-After"))
    }
    let header = RangeReply(
      status: http.statusCode, media: http.mimeType ?? "",
      contentRange: http.value(forHTTPHeaderField: "Content-Range") ?? "",
      length: Int(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? -1,
      validator: http.value(forHTTPHeaderField: "ETag"), body: Data())
    do {
      _ = try header.validate(t.query)
      guard (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity") == "identity" else {
        throw CoastError.invalid
      }
      t.header = header
      completionHandler(.allow)
    } catch {
      t.failure = error
      completionHandler(.cancel)
    }
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard let t = transfer(dataTask), t.failure == nil else { return }
    t.received += data.count
    t.query.meter?.receive(data.count)
    guard t.header != nil, data.count <= t.query.limit - t.body.count else {
      t.failure = CoastError.invalid
      dataTask.cancel()
      return
    }
    t.body.append(data)
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let t = lock.withLock({ transfers.removeValue(forKey: task.taskIdentifier) }) else {
      return
    }
    #if DEBUG
      TransportAudit.shared.complete(response: task.response != nil, bytes: t.received)
    #endif
    #if os(Linux)
      auditTransfer(task, bytes: t.received)
    #endif
    if let failure = t.failure { return t.completion.resume(throwing: failure) }
    #if os(iOS)
      if let reason = (error as? URLError)?.networkUnavailableReason {
        switch reason {
        case .cellular: return t.completion.resume(throwing: PieceError.mobile)
        case .constrained: return t.completion.resume(throwing: PieceError.constrained)
        default: break
        }
      }
    #endif
    guard error == nil, let h = t.header else {
      return t.completion.resume(throwing: CoastError.offline)
    }
    t.completion.resume(
      returning: RangeReply(
        status: h.status, media: h.media, contentRange: h.contentRange, length: h.length,
        validator: h.validator, body: t.body))
  }
}

#if os(Linux)
  // Count all completed requests, including rejected headers, partial bodies and retries.
  func auditTransfer(_ task: URLSessionTask, bytes: Int) {
    guard ProcessInfo.processInfo.environment["ANDIAMO_AUDIT"] == "1" else { return }
    let response = task.response as? HTTPURLResponse
    print(
      "Transport", task.originalRequest?.url?.host ?? "-", response?.statusCode ?? 0,
      response?.mimeType ?? "-", bytes)
  }
#endif
