import Foundation

enum RequestPolicy {
  @TaskLocal static var validator: String?
  @TaskLocal static var modified: String?
  @TaskLocal static var constrained = false
}

// Only share complete GETs with identical representation semantics. Range
// reads keep their separate per-archive If-Match and byte-count checks.
actor CheckHTTP {
  private struct Key: Hashable {
    let url: URL
    let cache: Bool
  }

  private struct Flight {
    let id: UUID
    let task: Task<WarningPacket, Error>
    var observers: Set<UUID>
  }

  private struct Limit: Codable {
    let until: Date
    let failures: Int
  }

  private let file: RecordFile<[String: Limit]>
  private let now: @Sendable () -> Date
  private let jitter: @Sendable () -> Double
  private var limits: [String: Limit]?
  private var flights = [Key: Flight]()
  private var cache = [Key: WarningPacket]()
  private var cacheGeneration = UUID()

  init(
    directory: URL, now: @escaping @Sendable () -> Date,
    jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }
  ) {
    file = RecordFile(url: directory.appendingPathComponent("limits"))
    self.now = now
    self.jitter = jitter
  }

  func invalidate() {
    cache.removeAll()
    cacheGeneration = UUID()
  }

  func fetch(
    _ url: URL, limit: Int, mobile: Bool, transport: @escaping WarningTransport,
    cache: Bool, charge: @escaping @Sendable () async throws -> Void = {}
  ) async throws -> WarningPacket {
    try Task.checkCancellation()
    guard url.scheme == "https", let host = url.host, limit > 0 else { throw WarningGap.invalid }
    let key = Key(url: url, cache: cache)
    let observer = UUID()
    let flight: Flight
    if var current = flights[key] {
      current.observers.insert(observer)
      flight = current
    } else {
      if limits == nil { limits = try file.read() ?? [:] }
      guard (limits?[host]?.until ?? .distantPast) <= now() else { throw WarningGap.limited }
      let id = UUID()
      let task = Task {
        try Task.checkCancellation()
        try await charge()
        return try await transfer(
          key, host: host, limit: limit, mobile: mobile, transport: transport)
      }
      flight = Flight(id: id, task: task, observers: [observer])
    }
    flights[key] = flight
    defer { if flights[key]?.id == flight.id { flights[key] = nil } }
    return try await withTaskCancellationHandler {
      let result = try await flight.task.value
      try Task.checkCancellation()
      guard result.data.count <= limit else { throw WarningGap.limited }
      return result
    } onCancel: {
      Task { await self.cancel(key, observer: observer) }
    }
  }

  private func cancel(_ key: Key, observer: UUID) {
    guard var current = flights[key], current.observers.remove(observer) != nil else { return }
    if current.observers.isEmpty {
      current.task.cancel()
      flights[key] = nil
    } else {
      flights[key] = current
    }
  }

  private func account(_ host: String, status: Int, retry: String?) throws {
    let time = now()
    let old = limits?[host]
    let wait: TimeInterval
    let failures = min(8, (old?.failures ?? 0) + 1)
    if let retry {
      let seconds = Double(retry) ?? httpDate(retry)?.timeIntervalSince(time)
      if let seconds, seconds.isFinite {
        wait = min(
          Date.distantFuture.timeIntervalSince(time),
          max(status == 401 || status == 403 ? 86400 : 1, seconds))
      } else {
        wait = 600
      }
    } else if status == 401 || status == 403 {
      wait = 86400
    } else if status == 429 {
      wait = 600
    } else if status == 408 || status >= 500 {
      wait = min(3600, 30 * pow(2, Double(failures - 1)) * (1 + max(0, min(1, jitter()))))
    } else {
      guard let old, old.until <= time else { return }
      wait = 0
    }
    limits?[host] =
      wait == 0
      ? nil : Limit(until: max(time + wait, old?.until ?? .distantPast), failures: failures)
    try FileManager.default.createDirectory(
      at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try file.write(limits ?? [:])
  }

  private func transfer(
    _ key: Key, host: String, limit: Int, mobile: Bool,
    transport: WarningTransport
  ) async throws -> WarningPacket {
    try Task.checkCancellation()
    let time = now()
    let generation = cacheGeneration
    cache = cache.filter { _, packet in
      guard let date = packet.downloaded else { return false }
      return (0..<3600).contains(time.timeIntervalSince(date))
    }
    let existing = cache[key].flatMap { $0.data.count <= limit ? $0 : nil }
    let modified = existing?.modified.map { date in
      let parser = DateFormatter()
      parser.locale = Locale(identifier: "en_US_POSIX")
      parser.timeZone = TimeZone(secondsFromGMT: 0)
      parser.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
      return parser.string(from: date)
    }
    var packet: WarningPacket
    do {
      packet = try await RequestPolicy.$validator.withValue(existing?.etag) {
        try await RequestPolicy.$modified.withValue(modified) {
          try await transport(key.url, limit, mobile)
        }
      }
    } catch {
      if !Task.isCancelled, error is URLError || error as? WarningGap == .timeout {
        try account(host, status: 503, retry: nil)
      }
      throw error
    }
    try account(host, status: packet.status, retry: packet.retry)
    try Task.checkCancellation()
    guard packet.data.count <= limit else { throw WarningGap.limited }
    if packet.noStore { cache[key] = nil }
    if packet.status == 304 {
      guard let prior = existing, generation == cacheGeneration, packet.data.isEmpty,
        packet.etag == nil || prior.etag == packet.etag,
        prior.etag != nil
          || (prior.modified != nil
            && (packet.modified == nil || packet.modified == prior.modified))
      else { throw WarningGap.stale }
      packet = WarningPacket(
        status: 200, media: prior.media, data: prior.data, date: packet.date,
        modified: prior.modified, age: packet.age, disposition: prior.disposition,
        etag: prior.etag, cacheControl: packet.cacheControl ?? prior.cacheControl,
        revalidated: true,
        downloaded: prior.downloaded, varies: packet.varies ?? prior.varies)
    } else if packet.status == 200 {
      packet.downloaded = now()
    }
    guard generation == cacheGeneration else { return packet }
    if packet.status == 200 { cache[key] = nil }
    guard key.cache, packet.status == 200, !packet.noStore,
      packet.etag != nil || packet.modified != nil,
      !packet.data.isEmpty, packet.data.count <= 2 << 20,
      packet.varies == nil || packet.varies?.lowercased() == "accept-encoding"
    else { return packet }
    if cache.count >= 32,
      let first = cache.min(by: {
        ($0.value.downloaded ?? .distantPast) < ($1.value.downloaded ?? .distantPast)
      })
    {
      cache[first.key] = nil
    }
    cache[key] = packet
    return packet
  }
}
