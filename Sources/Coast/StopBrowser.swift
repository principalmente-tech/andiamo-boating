import Foundation

#if canImport(Darwin)
  import Observation
#endif
#if canImport(Darwin)
  @Observable
#endif
@MainActor public final class StopBrowser {
  public private(set) var index: StopIndex?
  public private(set) var symbols = [StopSymbol]()
  public private(set) var hits = [StopHit]()
  public private(set) var scope: Bounds?
  public private(set) var coverage = ""
  public private(set) var busy = false
  public var anchor: String?
  public var query = "" {
    didSet {
      if query != oldValue {
        anchor = nil
        search()
      }
    }
  }
  private var building: Task<Void, Never>?
  private var filtering: Task<Void, Never>?

  public init() {}

  public func capture(_ projection: ChartProjection) {
    scope = projection.footprint
    anchor = nil
    search()
  }

  public func changed(_ projection: ChartProjection) -> Bool { scope != projection.footprint }

  public func replace(_ snapshot: Snapshot, gems: [Gem]) {
    building?.cancel()
    filtering?.cancel()
    hits = []
    symbols = []
    index = nil
    busy = true
    let task = Task.detached(priority: .userInitiated) {
      let next = StopIndex(snapshot: snapshot, gems: gems)
      let markers = next.stops.compactMap { stop -> StopSymbol? in
        guard !stop.reference, !stop.overview, !Task.isCancelled else { return nil }
        let marine =
          !Set(stop.roles).isDisjoint(with: [
            "Marina", "Anchorage", "Mooring buoy", "Marine service",
          ]) || stop.feature?.marineFuel == true
        guard stop.gem != nil || stop.feature?.plainListing == true else { return nil }
        return StopSymbol(id: stop.id, point: stop.point, marine: marine, personal: stop.gem != nil)
      }
      return (next, markers)
    }
    building = Task {
      let (next, markers) = await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled else { return }
      index = next
      symbols = markers
      search()
    }
  }

  private func search() {
    filtering?.cancel()
    hits = []
    coverage = ""
    guard let scope, let index else {
      busy = index == nil
      return
    }
    busy = true
    let input = query
    let task = Task.detached(priority: .userInitiated) {
      (index.search(query: input, bounds: scope), index.coverage(scope))
    }
    filtering = Task {
      let (rows, message) = await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled else { return }
      hits = rows
      coverage = message
      busy = false
    }
  }

  func settled() async {
    await building?.value
    await filtering?.value
  }
}
