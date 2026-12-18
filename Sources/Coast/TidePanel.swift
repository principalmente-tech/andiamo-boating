import Foundation

#if canImport(Darwin)
  import Observation
#endif

#if canImport(Darwin)
  @Observable
#endif
@MainActor
public final class TidePanel {
  public let point: Point
  public let original: StripPosition
  public private(set) var chosen: TideMatch?
  public private(set) var separate: StripPosition?
  public private(set) var options: TideOptions?
  public private(set) var reading: TideDay?
  public private(set) var instant: Date
  public private(set) var following = true
  private var generation = 0
  private var work: Task<Void, Never>?
  private var lastAnnouncement: String?

  private let announcement: @MainActor (String) -> Void
  private let direct: UUID?

  public init(
    point: Point, original: StripPosition, now: Date, direct: UUID? = nil,
    announcement: @escaping @MainActor (String) -> Void
  ) {
    self.announcement = announcement
    self.direct = direct
    self.point = point
    self.original = original
    instant = now
  }

  public func focus(_ chart: Snapshot) -> Snapshot {
    var copy = chart
    copy.center = separate == nil ? point : chosen?.station.point ?? point
    if separate != nil || direct != nil { copy.selectedID = nil }
    return copy
  }

  func wait() async {
    var ticket: Int
    repeat {
      ticket = generation
      await work?.value
    } while ticket != generation
  }

  public func cancel() {
    generation += 1
    work?.cancel()
  }

  public func reload(_ sources: [(SavedArea, [TideStation])]) {
    cancel()
    options = nil
    reading = nil
    let ticket = generation
    let origin = point
    let direct = self.direct
    work = Task {
      let search = Task.detached { TideOptions(point: origin, sources: sources, direct: direct) }
      let result = await withTaskCancellationHandler {
        await search.value
      } onCancel: {
        search.cancel()
      }
      guard !Task.isCancelled, generation == ticket else { return }
      options = result
      if separate != nil {
        if !result.saved.contains(where: { $0 == chosen }) { separate = nil }
      } else if chosen == nil {
        chosen = result.local.first
      }
      calculate()
    }
  }

  public func choose(_ match: TideMatch, from level: StripPosition? = nil) {
    separate = level
    chosen = match
    calculate()
  }

  public func restoreGap() {
    separate = nil
    chosen = nil
    calculate()
  }

  public func select(_ date: Date, now: Bool = false) {
    instant = date
    following = now
    if options != nil { calculate() }
  }

  public func tick(_ date: Date, force: Bool = false) {
    guard following,
      force || floor(date.timeIntervalSince1970 / 60) != floor(instant.timeIntervalSince1970 / 60)
    else { return }
    instant = date
    if options != nil { calculate() }
  }

  private func calculate() {
    cancel()
    reading = nil
    guard let options else { return }
    let current = separate == nil ? options.match(chosen) : options.saved.first { $0 == chosen }
    guard let current else {
      announce(chosen == nil ? "Local tide unavailable" : "Selected station unavailable")
      return
    }
    chosen = current
    let station = current.station
    let date = instant
    let ticket = generation
    work = Task {
      let job = Task.detached { TideDay(station: station, date: date) }
      let result = await withTaskCancellationHandler {
        await job.value
      } onCancel: {
        job.cancel()
      }
      guard !Task.isCancelled, ticket == generation else { return }
      reading = result
      announce(
        station.name
          + (result.height == nil ? " · Prediction unavailable" : " · Station prediction"))
    }
  }

  private func announce(_ message: String) {
    if message != lastAnnouncement { announcement(message) }
    lastAnnouncement = message
  }
}

#if DEBUG
  extension TideLayer {
    // Eight lines from the Genova reference case in docs/harmonics.json.
    public static let training = TideLayer(
      stations: [
        TideStation(
          id: "genova-gen-ita-ispra", name: "Genova", point: Point(8.925, 44.41),
          zone: "Europe/Rome",
          waves: [
            "M2": TideWave(amplitude: 0.085, lag: 222.146),
            "K1": TideWave(amplitude: 0.03432, lag: 186.202),
            "N2": TideWave(amplitude: 0.01736, lag: 211.865),
            "O1": TideWave(amplitude: 0.01553, lag: 107.249),
            "P1": TideWave(amplitude: 0.01149, lag: 178.463),
            "Q1": TideWave(amplitude: 0.0022, lag: 26.449),
            "K2": TideWave(amplitude: 0.00974, lag: 235.513),
            "S2": TideWave(amplitude: 0.03303, lag: 239.054),
          ], basis: .greenwichUTCHarmonicZero)
      ], retrieved: Date(timeIntervalSince1970: 1_797_552_000), message: "Training",
      attempted: true, bytes: 0, requests: 0)
  }
#endif
