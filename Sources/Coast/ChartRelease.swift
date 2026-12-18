import Foundation

struct ReleaseIndex: Decodable {
  static let url = URL(string: "https://build-metadata.protomaps.dev/builds.json")!
  static let cap = 128 * 1024
  let key, uploaded, version: String
  let size: Int

  static func build(_ packet: WarningPacket, now: Date) throws -> String {
    guard !packet.noStore, packet.status == 200, packet.media == "application/json",
      packet.data.count <= cap, let date = packet.date,
      (-120..<86400).contains(now.timeIntervalSince(date)), (0..<86400).contains(packet.age)
    else { throw WarningGap.invalid }
    let records = try JSONDecoder().decode([Self].self, from: packet.data)
    // Check exactly the edition an explicit extractPM would request.
    let target = String((now - 2 * 86400).ISO8601Format().prefix(10)).replacingOccurrences(
      of: "-", with: "")
    let matches = records.filter { $0.key == target + ".pmtiles" }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard matches.count == 1, let build = matches.first,
      build.version.hasPrefix("4."), build.version.count <= 24, build.size > 127,
      let uploaded = parser.date(from: build.uploaded), uploaded <= now,
      now.timeIntervalSince(uploaded) < 7 * 86400
    else { throw WarningGap.missing }
    return target
  }
}

private struct ReleaseReceipt: Codable {
  var attempted, successful: Date?
  var build: String?
  var gap: WarningGap?
}

public struct ChartRelease: Sendable {
  private let installed: String?
  private let downloaded, issued, expires: Date?
  public internal(set) var attempted, successful: Date?
  public private(set) var updateAvailable = false
  private var gap: WarningGap?

  init(_ chart: Snapshot) {
    let parts = chart.revisions.first?.split(separator: "/") ?? []
    installed =
      parts.count >= 5 && parts[0] == "pm" && parts[1].hasPrefix("4.")
        && parts[2].count == 8 && Int(parts[2]) != nil && parts[3] == "z12" ? String(parts[2]) : nil
    downloaded = chart.downloaded
    issued = chart.issue
    expires = chart.expires
  }
  var supported: Bool { installed != nil }
  fileprivate mutating func apply(_ receipt: ReleaseReceipt) {
    guard let installed else { return }
    attempted = receipt.attempted
    successful = receipt.successful
    gap = receipt.gap
    updateAvailable = (receipt.build ?? "") > installed
  }

  var period: Date { max(successful ?? .distantPast, downloaded ?? .distantPast) }

  public func stale(at now: Date) -> Bool {
    period > now || now.timeIntervalSince(period) >= 7 * 86400 || (expires ?? .distantFuture) <= now
  }

  public func summary(at now: Date) -> String {
    let state =
      !supported
      ? "Edition check unavailable"
      : gap.map { "Edition check · " + $0.rawValue }
        ?? (successful == nil ? "Edition never checked" : "Display edition checked")
    let age = downloaded.map {
      now < $0 ? "Check device time" : "\(Int(now.timeIntervalSince($0) / 3600)) h ago"
    }
    return [
      "Installed " + (downloaded?.chartTime ?? "unknown")
        + (installed.map { " · Build " + $0 } ?? ""),
      "Issued " + (issued?.chartTime ?? "unknown") + " · Downloaded " + (age ?? "unknown"),
      "Valid for " + (expires.map { "use until " + $0.chartTime } ?? "unknown interval"),
      state + (stale(at: now) ? " · Stale detail" : ""),
      "Last attempt " + (attempted?.chartTime ?? "unknown"),
      "Last successful check " + (successful?.chartTime ?? "unknown"),
      updateAvailable ? "Map update available" : nil,
    ].compactMap { $0 }.joined(separator: "\n")
  }
}

extension Downloads {
  private var releaseFile: RecordFile<ReleaseReceipt> {
    RecordFile(url: store.directory.appendingPathComponent("display-release"))
  }
  func attachReleases(_ items: inout [SavedArea]) {
    guard let record = try? releaseFile.read() else { return }
    for i in items.indices { items[i].release.apply(record) }
  }
  func useReleaseTransport(_ transport: @escaping WarningTransport) { releaseTransport = transport }

  func checkReleases(_ transport: WarningTransport? = nil) async {
    guard opened, areas.contains(where: { $0.release.supported }) else { return }
    let id = UUID()
    releaseGeneration = id
    var receipt = (try? releaseFile.read()) ?? ReleaseReceipt()
    let started = now()
    guard (receipt.attempted ?? .distantPast) <= started else { return }
    receipt.attempted = started
    do {
      guard link() == .wifi || link() == .mobile else { throw WarningGap.offline }
      guard
        sources().contains(where: {
          $0.eligible(
            .basin, meaning: .display,
            interval: DateInterval(start: started, duration: 1), maximumStep: 2.2)
        })
      else { throw WarningGap.unsupported }
      let packet = try await checkHTTP.fetch(
        ReleaseIndex.url, limit: ReleaseIndex.cap, mobile: true,
        transport: transport ?? releaseTransport, cache: true)
      let build = try ReleaseIndex.build(packet, now: now())
      guard build >= (receipt.build ?? "") else { throw WarningGap.stale }
      receipt.build = build
      receipt.successful = now()
      receipt.gap = nil
    } catch { receipt.gap = error as? WarningGap ?? .failed }
    guard !Task.isCancelled, releaseGeneration == id,
      areas.contains(where: { $0.release.supported })
    else { return }
    do {
      try releaseFile.write(receipt)
      try refresh()
    } catch { return }
  }
}
