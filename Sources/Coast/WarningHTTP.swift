import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct WarningPacket: Sendable {
  public let status: Int
  public let media: String
  public var data: Data
  public let date: Date?
  var modified: Date? = nil
  var age: Double = 0
  var retry: String? = nil
  var disposition: String? = nil
  var etag: String? = nil
  var cacheControl: String? = nil
  var revalidated = false
  var downloaded: Date? = nil
  var varies: String? = nil
  var noStore: Bool {
    cacheControl?.lowercased().contains("no-store") == true
  }
}
public typealias WarningTransport = @Sendable (URL, Int, Bool) async throws -> WarningPacket

func httpDate(_ value: String?) -> Date? {
  let parser = DateFormatter()
  parser.locale = Locale(identifier: "en_US_POSIX")
  parser.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
  return value.flatMap(parser.date)
}

// A single serial delegate queue for all checks. Bound the decoded body even without
// Content-Length. Neither redirects nor system caches may replay other data.
private final class WarningHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  static let shared = WarningHTTP()
  private final class Transfer {
    var received = 0
    let limit: Int
    var packet: WarningPacket?
    let continuation: CheckedContinuation<WarningPacket, Error>
    init(_ limit: Int, _ continuation: CheckedContinuation<WarningPacket, Error>) {
      self.limit = limit
      self.continuation = continuation
    }
  }
  private let lock = NSLock()
  private var transfers = [Int: Transfer]()
  func start(
    _ task: URLSessionDataTask, _ limit: Int,
    _ continuation: CheckedContinuation<WarningPacket, Error>
  ) {
    lock.withLock { transfers[task.taskIdentifier] = Transfer(limit, continuation) }
    #if os(Linux)
      if ProcessInfo.processInfo.environment["ANDIAMO_DENY_NETWORK"] == "1" {
        fatalError("Offline replay attempted a transfer")
      }
    #endif
    task.resume()
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard let t = lock.withLock({ transfers[dataTask.taskIdentifier] }),
      let http = response as? HTTPURLResponse
    else { return completionHandler(.cancel) }
    t.packet = WarningPacket(
      status: http.statusCode, media: http.mimeType?.lowercased() ?? "", data: Data(),
      date: httpDate(http.value(forHTTPHeaderField: "Date")),
      modified: httpDate(http.value(forHTTPHeaderField: "Last-Modified")),
      age: Double(http.value(forHTTPHeaderField: "Age") ?? "0") ?? .infinity,
      retry: http.value(forHTTPHeaderField: "Retry-After"),
      disposition: http.value(forHTTPHeaderField: "Content-Disposition"),
      etag: http.value(forHTTPHeaderField: "ETag"),
      cacheControl: http.value(forHTTPHeaderField: "Cache-Control"),
      varies: http.value(forHTTPHeaderField: "Vary"))
    completionHandler(
      http.statusCode == 200 && http.expectedContentLength <= t.limit ? .allow : .cancel)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard let t = lock.withLock({ transfers[dataTask.taskIdentifier] }) else { return }
    t.received += data.count
    guard let count = t.packet?.data.count, data.count <= t.limit - count else {
      t.packet = nil
      dataTask.cancel()
      return
    }
    t.packet?.data.append(data)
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
    if let packet = t.packet, error == nil || packet.status != 200 {
      t.continuation.resume(returning: packet)
    } else {
      t.continuation.resume(throwing: error ?? WarningGap.invalid)
    }
  }
}

private let warningSession: URLSession = {
  let config = URLSessionConfiguration.ephemeral
  config.urlCache = nil
  config.urlCredentialStorage = nil
  config.httpCookieStorage = nil
  config.timeoutIntervalForRequest = 15
  config.timeoutIntervalForResource = 30
  return URLSession(configuration: config, delegate: WarningHTTP.shared, delegateQueue: nil)
}()

public func warningGET(_ url: URL, _ limit: Int, _ mobile: Bool) async throws -> WarningPacket {
  #if DEBUG
    try TransportAudit.current.begin(.feed)
  #endif
  var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
  request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
  if let validator = RequestPolicy.validator {
    request.setValue(validator, forHTTPHeaderField: "If-None-Match")
  } else if let modified = RequestPolicy.modified {
    request.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
  }
  #if os(iOS)
    request.allowsCellularAccess = mobile
    request.allowsConstrainedNetworkAccess = RequestPolicy.constrained
  #endif
  let task = warningSession.dataTask(with: request)
  return try await withTaskCancellationHandler {
    try await withCheckedThrowingContinuation { continuation in
      WarningHTTP.shared.start(task, limit, continuation)
      if Task.isCancelled { task.cancel() }
    }
  } onCancel: {
    task.cancel()
  }
}

actor WarningSession {
  let bytes, requests: Int
  let mobile: Bool
  let link: @Sendable () -> TransferLink
  let now: @Sendable () -> Date
  let transport: WarningTransport
  private(set) var downloaded: Date?
  private(set) var retry: Date?
  private(set) var count = 0
  private(set) var used = 0
  private(set) var trace = [String]()
  init(
    bytes: Int, requests: Int, mobile: Bool, link: @escaping @Sendable () -> TransferLink,
    now: @escaping @Sendable () -> Date, transport: @escaping WarningTransport
  ) {
    self.bytes = bytes
    self.requests = requests
    self.mobile = mobile
    self.link = link
    self.now = now
    self.transport = transport
  }
  func fetch(_ url: URL) async throws -> WarningResponse {
    try Task.checkCancellation()
    guard url.scheme == "https", url.user == nil, url.password == nil, url.fragment == nil else {
      throw WarningGap.invalid
    }
    guard retry == nil, count < requests, used < bytes else { throw WarningGap.limited }
    let connection = link()
    guard connection == .wifi || (mobile && (connection == .mobile || connection == .constrained))
    else { throw WarningGap.offline }
    count += 1
    let response: WarningPacket
    do { response = try await transport(url, bytes - used, mobile) } catch let error as URLError {
      if error.code == .timedOut { throw WarningGap.timeout }
      if error.code == .cancelled { throw WarningGap.invalid }
      throw WarningGap.offline
    }
    try Task.checkCancellation()
    used += response.data.count
    trace.append(
      "\(url.host ?? "-") HTTP \(response.status) \(response.media) \(response.data.count) bytes")
    guard used <= bytes else { throw WarningGap.limited }
    let time = now()
    if response.status == 429 || response.retry != nil {
      retry =
        response.retry.flatMap(Double.init).map { time + max(1, $0) } ?? httpDate(response.retry)
        ?? time + 600
    }
    switch response.status {
    case 304: throw WarningGap.stale
    case 401, 403: throw WarningGap.unauthorized
    case 404, 410: throw WarningGap.missing
    case 429: throw WarningGap.limited
    case 200: break
    default: throw WarningGap.failed
    }
    guard let date = response.date, date <= time + 120, time.timeIntervalSince(date) < 1200,
      (0..<1200).contains(response.age)
    else { throw WarningGap.stale }
    if downloaded == nil || url.lastPathComponent.hasSuffix("CARTE_EXTERNE.json") {
      downloaded = response.downloaded ?? time
    }
    return WarningResponse(data: response.data, media: response.media, modified: response.modified)
  }
}
