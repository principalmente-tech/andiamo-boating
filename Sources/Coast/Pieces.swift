import Foundation

public struct Estimate: Sendable, Codable, Hashable {
  public let low, high, peak, requests, retained, additional, cost: Int
  public init(
    bounds: Bounds, retained: Int, extraBytes: Int = 0, extraRequests: Int = 0,
    reuse: Int = 0, weight: Int = 1, forecast: Estimate? = nil
  ) {
    // Phase 1 measured 46–182 MB for 56–88 public cells, including the 13 MB
    // footer. The row groups are shared, so a small selection still has a floor.
    let cells = bounds.cells.count
    let extra = min(Int.max / 8, max(0, extraBytes))
    let saved = max(0, reuse)
    low = max(0, 13_000_000 + cells * 400_000 + extra - saved)
    // Places share the tag scan. Allow additional geometry pages and
    // space for original records, aliases, role keys and the journal.
    high = max(0, 25_000_000 + cells * 2_750_000 + extra - saved)
    requests = 10 + cells + (cells + 7) / 8 + min(1_000_000_000, max(0, extraRequests))
    cost =
      requests * min(1_000_000, max(1, weight)) + (forecast?.cost ?? 0) - (forecast?.requests ?? 0)
    self.retained = min(Int.max / 8, max(0, retained))
    // Compressed checkpoints, largest raw group, decoded chunks and indexes,
    // plus room for the transaction journal. Existing shared bytes counted once.
    additional =
      high + (40 << 20) + cells * 260_000 + extra
      + max(0, (forecast?.additional ?? 0) - 2 * (forecast?.high ?? 0))
    peak = self.retained + additional
  }
}

public enum TransferLink: Sendable, Equatable { case wifi, mobile, constrained, offline }
public enum PieceError: Error, Sendable {
  case overrun, restart, mobile, constrained, space, quota, offline, rateLimited
}

public struct PieceStats: Codable, Sendable, Hashable {
  public fileprivate(set) var bytes = 0, requests = 0, required = 0, projected = 0
  public fileprivate(set) var remainingRequests = 0, reused = 0, cost = 0
  public fileprivate(set) var retryAfter: Date?
  public init() {}
}

// Captures response payload even when the delegate rejects an interrupted piece.
final class ResponseMeter: @unchecked Sendable {
  private let lock = NSLock()
  private var received = 0
  private var retry: Date?
  var bytes: Int { lock.withLock { received } }
  var retryAfter: Date? { lock.withLock { retry } }
  func receive(_ count: Int) { lock.withLock { received += count } }
  func rateLimited(_ value: String?) {
    guard let value else { return }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
    let date =
      Int(value).map { Date().addingTimeInterval(TimeInterval($0)) } ?? formatter.date(from: value)
    lock.withLock { retry = date }
  }
}

private struct ArchivePin: Codable, Equatable {
  let url: URL
  let validator: String
  let size: Int
  let media: String
}

private struct Ledger: Codable {
  var pins = [ArchivePin]()
  var stats = PieceStats()
  // A killed process can leave an unknown partial response. Reserve the whole
  // request against agreement until a measured completion supersedes it.
  var pending = 0
}

private func seal(_ bytes: Data, context: String) -> Data {
  Data(digest(Data(context.utf8) + bytes).utf8) + bytes
}
private func unseal(_ bytes: Data, context: String) throws -> Data {
  let payload = bytes.dropFirst(44)
  guard bytes.prefix(44) == Data(digest(Data(context.utf8) + payload).utf8) else {
    throw PieceError.restart
  }
  return Data(payload)
}

public actor Pieces: RangeTransport {
  private let directory: URL
  private let transport: any RangeTransport
  private let limit: Int
  private let mobile: Bool
  private let quota: Int?
  private let weight: Int
  private let link: @Sendable () -> TransferLink
  private let available: @Sendable () -> Int
  private var ledger = Ledger()
  private var loaded = false
  private var verified = false
  private var busy = false
  private var file: URL { directory.appendingPathComponent("ranges") }

  public init(
    directory: URL, transport: any RangeTransport, limit: Int, mobile: Bool,
    quota: Int? = nil, weight: Int = 1, link: @escaping @Sendable () -> TransferLink = { .wifi },
    available: @escaping @Sendable () -> Int = { Int.max }
  ) {
    self.directory = directory
    self.transport = transport
    self.limit = limit
    self.mobile = mobile
    self.quota = quota
    self.weight = weight
    self.link = link
    self.available = available
  }

  public func stats() -> PieceStats { ledger.stats }

  // Readers can replace the cold estimate with the directory's actual byte
  // ranges. An upper projection is informational until a piece needs approval.
  func project(bytes: Int, requests: Int) {
    ledger.stats.projected = ledger.stats.bytes + ledger.pending + bytes
    ledger.stats.remainingRequests = requests
  }

  func skip(bytes: Int, requests: Int) {
    ledger.stats.projected = max(ledger.stats.bytes, ledger.stats.projected - bytes)
    ledger.stats.remainingRequests = max(0, ledger.stats.remainingRequests - requests)
  }

  private static func read(_ directory: URL) throws -> Ledger? {
    let file = directory.appendingPathComponent("ranges")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 65536 else {
      throw PieceError.restart
    }
    let data = try Data(contentsOf: file)
    return try JSONDecoder().decode(
      Ledger.self, from: unseal(data, context: directory.lastPathComponent))
  }

  public static func savedStats(directory: URL) throws -> PieceStats? {
    try read(directory)?.stats
  }

  private func load() throws {
    guard !loaded else { return }
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    #if os(iOS)
      var root = directory
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try root.setResourceValues(values)
      try fm.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: root.path)
    #endif
    if let saved = try Self.read(directory) {
      ledger = saved
      ledger.stats.reused = 0
      ledger.stats.required = 0
      ledger.stats.remainingRequests = 0
      ledger.stats.projected = 0
    } else if try fm.contentsOfDirectory(atPath: directory.path).contains(where: {
      $0.hasSuffix(".piece")
    }) {
      throw PieceError.restart
    }
    verified = ledger.pins.isEmpty
    loaded = true
  }

  private func save() throws {
    do {
      try seal(JSONEncoder().encode(ledger), context: directory.lastPathComponent).write(
        to: file, options: .atomic)
    } catch { throw PieceError.space }
  }

  public func validate() async throws {
    guard !busy else { throw CoastError.invalid }
    busy = true
    defer { busy = false }
    try load()
    verified = false
    for pin in ledger.pins {
      let query = RangeQuery(
        url: pin.url, range: "bytes=0-0", validator: pin.validator, limit: 1, media: [pin.media])
      _ = try await request(query, pin: pin)
    }
    verified = true
  }

  private func preflight(_ length: Int) throws {
    try Task.checkCancellation()
    if let retry = ledger.stats.retryAfter, retry > Date() { throw PieceError.rateLimited }
    switch link() {
    case .offline: throw PieceError.offline
    case .constrained: throw PieceError.constrained
    case .mobile where !mobile: throw PieceError.mobile
    default: break
    }
    let spent = ledger.stats.bytes + ledger.pending
    guard limit >= length, spent <= limit - length else {
      // The next explicit resume probes each pinned archive before this piece.
      ledger.stats.required = spent + length + ledger.pins.count
      throw PieceError.overrun
    }
    guard weight > 0, (quota ?? Int.max) >= weight, ledger.stats.cost <= (quota ?? Int.max) - weight
    else {
      throw PieceError.quota
    }
    guard available() >= length + 65536 else { throw PieceError.space }
  }

  private func request(_ query: RangeQuery, pin: ArchivePin?) async throws -> (
    RangeReply, ArchivePin
  ) {
    try preflight(query.limit)
    let meter = ResponseMeter()
    var outgoing = query
    outgoing.meter = meter
    outgoing.mobileAllowed = mobile
    ledger.stats.requests += 1
    ledger.stats.cost += weight
    ledger.pending += query.limit
    try save()
    let response: RangeReply
    do {
      response = try await transport.fetch(outgoing)
    } catch {
      ledger.stats.bytes += meter.bytes
      ledger.pending -= query.limit
      if error as? CoastError == .rateLimited {
        ledger.stats.retryAfter = meter.retryAfter ?? Date().addingTimeInterval(60)
      }
      try save()
      try Task.checkCancellation()
      switch error as? CoastError {
      case .rateLimited: throw PieceError.rateLimited
      case .offline: throw PieceError.offline
      case .expired, .mixed: throw PieceError.restart
      default: throw error
      }
    }
    ledger.pending -= query.limit
    ledger.stats.bytes += response.body.count
    if response.status == 429 { ledger.stats.retryAfter = Date().addingTimeInterval(60) }
    try save()
    try Task.checkCancellation()
    let size: Int
    do {
      size = try response.validate(query)
    } catch CoastError.expired { throw PieceError.restart } catch CoastError.mixed {
      throw PieceError.restart
    } catch CoastError.offline { throw PieceError.offline } catch CoastError.rateLimited {
      throw PieceError.rateLimited
    }
    guard let tag = response.strongValidator else { throw PieceError.restart }
    let identity = ArchivePin(
      url: query.url, validator: tag, size: size, media: response.media.lowercased())
    guard pin == nil || pin == identity else { throw PieceError.restart }
    guard response.body.count == query.limit else { throw CoastError.invalid }
    if pin == nil {
      ledger.pins.append(identity)
      try save()
    }
    return (response, identity)
  }

  private func key(_ query: RangeQuery, pin: ArchivePin) -> String {
    let value =
      "\(directory.lastPathComponent)\n\(pin.url.absoluteString)\n\(pin.validator)\n\(pin.size)\n\(query.range)"
    return digest(Data(value.utf8)).replacingOccurrences(of: "/", with: "_") + ".piece"
  }

  public func fetch(_ query: RangeQuery) async throws -> RangeReply {
    guard !busy, (1...(16 << 20)).contains(query.limit) else { throw CoastError.invalid }
    busy = true
    defer { busy = false }
    try Task.checkCancellation()
    try load()
    guard verified else { throw PieceError.restart }
    let pin = ledger.pins.first { $0.url.host == query.url.host }
    if let pin {
      guard query.url == pin.url, query.validator == nil || query.validator == pin.validator,
        query.media.contains(pin.media)
      else { throw PieceError.restart }
      let id = key(query, pin: pin)
      let path = directory.appendingPathComponent(id)
      if FileManager.default.fileExists(atPath: path.path) {
        guard try path.resourceValues(forKeys: [.fileSizeKey]).fileSize == query.limit + 44 else {
          throw PieceError.restart
        }
        let data = try unseal(Data(contentsOf: path), context: id)
        guard data.count == query.limit else { throw PieceError.restart }
        let start = Int(query.range.dropFirst(6).prefix { $0 != "-" }) ?? pin.size - data.count
        guard start >= 0, start <= pin.size - data.count else { throw PieceError.restart }
        let reply = RangeReply(
          status: 206, media: pin.media,
          contentRange: "bytes \(start)-\(start+data.count-1)/\(pin.size)", length: data.count,
          validator: pin.validator, body: data)
        _ = try reply.validate(query)
        ledger.stats.reused += data.count
        skip(bytes: data.count, requests: 1)
        return reply
      }
    }
    let pinned = RangeQuery(
      url: query.url, range: query.range, validator: pin?.validator ?? query.validator,
      limit: query.limit, media: query.media)
    let (reply, identity) = try await request(pinned, pin: pin)
    skip(bytes: 0, requests: 1)
    let id = key(query, pin: identity)
    do {
      try seal(reply.body, context: id).write(
        to: directory.appendingPathComponent(id), options: .atomic)
    } catch { throw PieceError.space }
    return reply
  }
}

extension Estimate {
  init(tideBytes: Int, retained: Int) {
    low = tideBytes
    high = tideBytes
    self.retained = retained
    requests = tideBytes > 0 ? 1 : 0
    cost = requests
    // The archive remains compressed on disk. Allow for base64 framing,
    // an atomic replacement and the area's small station receipt.
    additional = tideBytes * 2 + (64 << 10)
    peak = retained + additional
  }
}

extension PieceStats {
  func including(_ tide: TideAttempt?) -> Self {
    guard let tide else { return self }
    var copy = self
    copy.bytes += tide.bytes
    copy.requests += tide.requests
    copy.cost += tide.requests
    if let retry = tide.retryAfter { copy.retryAfter = retry }
    if tide.reused { copy.reused += Ticon.bytes }
    return copy
  }
}

extension Estimate {
  public init(seabed bounds: Bounds, retained: Int = 0) {
    requests = bounds.cells.count
    cost = requests
    low = requests * SeabedTile.bytes
    high = low
    self.retained = retained
    additional = high * 3 + (128 << 10)
    peak = retained + additional
  }
}
extension PieceStats {
  func includingGrid(_ attempt: SeabedAttempt?) -> Self {
    guard let attempt else { return self }
    var copy = self
    copy.bytes += attempt.bytes
    copy.requests += attempt.sent
    copy.cost += attempt.sent
    return copy
  }
}

extension Estimate {
  init(forecasts batches: [MeteoBatch], retained: Int) {
    requests = batches.count
    cost = batches.reduce(0) { $0 + $1.weight }
    high = batches.reduce(0) { $0 + $1.estimate }
    low = high / 2
    self.retained = retained
    additional = high * 4 + retained + (256 << 10)
    peak = retained + additional
  }
}

extension PieceStats {
  func includingForecast(_ attempt: ForecastAttempt?) -> Self {
    guard let attempt else { return self }
    var copy = self
    copy.bytes += attempt.bytes
    copy.requests += attempt.requests
    copy.cost += attempt.spent
    return copy
  }
}
