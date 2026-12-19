import Foundation

public enum RefreshReason: Sendable {
  case visible, beforeStart, manual
}

enum RefreshLayer: Double {
  case warning = 600
  case forecast = 3600
  case map = 86400

  func due(last: Date?, at now: Date, expiry: Date? = nil) -> Bool {
    guard let last else { return true }
    return now >= last + rawValue || (expiry.map { last < $0 && $0 <= now } ?? false)
  }
}

struct RefreshScope: Equatable {
  let trip: PassageVersion?
  let timing: TripTiming?
  let area: UUID?
  let installed: [UUID: Date?]
  let link: TransferLink
  var guided: [Point]?
  var areaOnly = false

  func includes(_ saved: SavedArea) -> Bool {
    guard let box = saved.chart.area else { return false }
    if area == saved.id { return true }
    let paths = guided.map { [$0] } ?? trip.map { [$0.out, $0.back] } ?? []
    for path in paths {
      for (a, b) in zip(path, path.dropFirst()) {
        let points = Geodesic(a, b)?.vertices ?? [a, b]
        if zip(points, points.dropFirst()).contains(where: { box.interval($0, $1) != nil }) {
          return true
        }
      }
    }
    return false
  }
}

struct RefreshState {
  var enabled = true
  var task: Task<Void, Never>?
  var manual = false
  var scope: RefreshScope?
  var ticket = UUID()
  var next = Date.distantPast
  var status = [String]()
}

extension Downloads {
  private var preference: RecordFile<Bool> {
    RecordFile(url: store.directory.appendingPathComponent("automatic-refresh"))
  }

  func loadRefreshPreference() {
    do { polling.enabled = try preference.read() ?? true } catch { polling.enabled = false }
  }

  public var automaticRefresh: Bool { polling.enabled }
  public var refreshStatus: [String] { polling.status }
  public var refreshing: Bool { polling.task != nil }

  public func setAutomaticRefresh(_ enabled: Bool) throws {
    if !enabled && !polling.manual { cancelRefresh() }
    polling.enabled = enabled
    do { try preference.write(enabled) } catch {
      polling.enabled = false
      throw error
    }
  }

  public func cancelRefresh() {
    polling.task?.cancel()
    polling.task = nil
    polling.scope = nil
    polling.status = []
    polling.ticket = UUID()
    polling.next = .distantPast
  }

  /// Called from the visible clock. Only the work for the current scope can
  /// publish. A foreground return drains once, even after a long absence.
  public func refreshVisible(
    _ reason: RefreshReason, row: DeparturePreview? = nil,
    area: UUID? = nil, areaOnly: Bool = false, guided: [Point]? = nil
  ) async {
    let manual = reason == .manual
    guard opened else { return }
    if !automaticRefresh && !manual {
      if polling.task == nil
        && (polling.scope?.timing != row?.timing || polling.scope?.area != area)
      {
        polling.status = []
      }
      return
    }
    var path =
      areaOnly || guided != nil ? nil : row?.version ?? personal.current.map { PassageVersion($0) }
    // Local fuel edits must not restart an in-flight weather request.
    path?.boat = TripBoat()
    let scope = RefreshScope(
      trip: path, timing: row?.timing ?? path?.timing, area: area,
      installed: Dictionary(uniqueKeysWithValues: areas.map { ($0.id, $0.chart.downloaded) }),
      link: link(), guided: guided, areaOnly: areaOnly)
    if scope != polling.scope {
      cancelRefresh()
    }
    if let task = polling.task {
      if !manual || polling.manual {
        if reason != .visible { await task.value }
        return
      }
      cancelRefresh()
    }
    guard manual || now() >= polling.next || reason == .beforeStart else { return }
    polling.scope = scope
    if scope.link == .offline {
      polling.status = ["Offline · Checks deferred"]
      return
    }
    guard !areas.isEmpty else {
      polling.status = manual ? ["Download map detail to check this crossing."] : []
      return
    }
    let token = UUID()
    polling.ticket = token
    polling.manual = manual
    let task = Task {
      await poll(scope, preview: row, force: manual)
      if polling.ticket == token { polling.task = nil }
    }
    polling.task = task
    if reason != .visible { await task.value }
  }

  private func poll(_ scope: RefreshScope, preview: DeparturePreview?, force: Bool) async {
    let activeAreas = areas.filter(scope.includes)
    guard !activeAreas.isEmpty else {
      polling.status = ["Outside saved detail · Checks unavailable"]
      polling.next = now() + 600
      return
    }
    var messages = [String]()
    if warningsEnabled {
      let due = activeAreas.filter { saved in
        let checks = warningLog.checks.filter {
          $0.area == saved.id && $0.bounds == saved.chart.area
        }
        return force || checks.count < WarningFamily.allCases.count
          || checks.contains {
            RefreshLayer.warning.due(last: $0.attempted, at: now(), expiry: $0.until)
          }
      }
      await checkActiveWarnings(due)
      guard !Task.isCancelled else { return }
    }
    if forecastsEnabled {
      let row =
        scope.trip == nil
        ? nil : preview ?? (try? PassageResult(personal, areas: areas, board: warnings()))?.preview
      if let row {
        messages.append(await refreshForecasts(row, area: nil, force: force))
      }
      guard !Task.isCancelled else { return }
      if scope.guided != nil {
        messages.append(
          await refreshForecasts(
            nil, area: scope.area, force: force,
            guided: scope.guided))
      } else if conserving && !force && !scope.areaOnly {
        messages.append("Wider forecasts deferred · Power saving")
      } else if let area = scope.area {
        if link() == .constrained {
          messages.append("Wider forecasts deferred · Low Data Mode")
        } else {
          messages.append(await refreshForecasts(nil, area: area, force: force))
        }
      }
    }
    guard !Task.isCancelled else { return }
    if activeAreas.contains(where: {
      $0.release.supported && (force || RefreshLayer.map.due(last: $0.release.attempted, at: now()))
    }) {
      if conserving && !force {
        messages.append("Map check deferred · Power saving")
      } else if link() == .constrained {
        messages.append("Map check deferred · Low Data Mode")
      } else {
        await checkReleases()
      }
    }
    guard !Task.isCancelled else { return }
    let ids = Set(activeAreas.map(\.id))
    let time = now()
    let current = areas.filter { ids.contains($0.id) }
    polling.status = messages.filter { !$0.isEmpty }
    var dates = [time + RefreshLayer.warning.rawValue]
    for check in warningLog.checks where ids.contains(check.area) {
      if let date = check.attempted { dates.append(date + RefreshLayer.warning.rawValue) }
      if let date = check.until { dates.append(date) }
    }
    for area in current {
      if let date = area.release.attempted { dates.append(date + RefreshLayer.map.rawValue) }
      for series in area.forecasts {
        dates.append((series.lastAttempt ?? series.retrieved) + RefreshLayer.forecast.rawValue)
        dates.append(series.validUntil)
      }
    }
    polling.next = dates.filter { $0 > time }.min() ?? time + 600
  }
}
