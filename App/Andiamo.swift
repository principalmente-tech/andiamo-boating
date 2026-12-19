import Coast
import Network
import SwiftUI

private final class Connection: Sendable {
  let monitor = NWPathMonitor()
  init() { monitor.start(queue: DispatchQueue(label: "Andiamo.connection")) }
  var current: TransferLink {
    let path = monitor.currentPath
    if path.status == .unsatisfied { return .offline }
    if path.isConstrained { return .constrained }
    return path.isExpensive || path.usesInterfaceType(.cellular) ? .mobile : .wifi
  }
}

@main
struct Andiamo: App {
  var body: some Scene {
    WindowGroup {
      #if DEBUG && targetEnvironment(simulator)
        if let scenario = ProcessInfo.processInfo.environment["ANDIAMO_PROFILE"],
          ["Liguria", "Cyrenaica"].contains(scenario)
        {
          ProgressView().task { await SimulatorProfile.run(scenario) }
        } else {
          Helm()
        }
      #else
        Helm()
      #endif
    }
  }
}

@MainActor @Observable
final class ChartModel {
  let recording = Recording()
  private let directory = FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Andiamo")

  func frameTrip(_ center: Point, span: Double = 0.035) {
    snapshot.center = center
    snapshot.span = span
    warningScope = nil
  }

  private var freeArea: UUID? {
    areas.first {
      $0.chart.hasDetail(
        at: recording.view.currentBoat?.point ?? recording.view.active?.last.point
          ?? snapshot.center)
    }?.id
  }

  func beforeFreeTrip() {
    guard !sample else { return }
    let area = freeArea
    let route =
      recording.view.waitingRoute ?? recording.view.offer?.check.route
      ?? recording.view.active?.guidance?.route
    Task {
      await queue.refreshVisible(.beforeStart, area: area, areaOnly: true, guided: route?.path)
    }
  }

  private(set) var gridLayers = [UUID: SeabedLayer]()
  private var exploreCamera: (center: Point, span: Double, level: StripPosition)?
  var exploring: Bool { exploreCamera != nil }
  func explore() {
    guard tool == .chart, !exploring else { return }
    exploreCamera = (snapshot.center, snapshot.span, strip.position)
    _ = strip.show(.inspection)
    UIAccessibility.post(
      notification: .announcement, argument: "Seabed overview · For context only")
  }
  func leaveExplore() {
    guard let camera = exploreCamera else { return }
    exploreCamera = nil
    _ = strip.show(camera.level)
    UIAccessibility.post(notification: .announcement, argument: "Previous chart view restored")
  }
  var bays: BayViewState?
  var comparingBays: Bool {
    bays != nil && !selection.editing && inspection == nil && !expanded && !library
      && overlap == nil
  }
  let finder = StopBrowser()
  var stopPanel: StopPanel? {
    willSet {
      if stopPanel == nil { newValue?.refreshArea = openArea }
    }
  }
  var tool = PlotTool.chart
  var showingFuel = false
  var departures: DeparturePanel? {
    didSet { if oldValue !== departures { showingFuel = false } }
  }
  private(set) var automaticRefresh = true
  private(set) var checkingTrip = false
  private(set) var checkResults = [String]()
  private var visible = false
  var choosingBoat = false
  var comparisonOffer: ComparisonSave?
  var saveMessage: String?

  private var openArea: UUID? {
    // Looking up a stop must not redirect existing automatic weather checks.
    if let bays { return bays.refreshArea }
    if let stopPanel { return stopPanel.refreshArea }
    return departures == nil ? areas.first { $0.chart.hasDetail(at: snapshot.center) }?.id : nil
  }

  private(set) var cooling = false

  func powerChanged() async {
    let process = ProcessInfo.processInfo
    let hot = process.thermalState == .serious || process.thermalState == .critical
    cooling = hot
    await queue.setPower(low: process.isLowPowerModeEnabled, hot: hot)
    if loadedPersonal { jobs = await queue.progress() }
  }

  func foreground(_ active: Bool) async {
    visible = active
    guard !sample else { return }
    if !active {
      await queue.cancelRefresh()
    } else {
      await powerChanged()
      if loadedPersonal { await refresh() }
    }
  }

  func automatic(_ value: Bool) {
    guard !sample else { return }
    automaticRefresh = value
    perform { try await $0.setAutomaticRefresh(value) }
  }

  #if DEBUG
    private var trainingUpdate: SavedArea?
  #endif
  var canRefresh: Bool {
    #if DEBUG
      if trainingUpdate != nil { return true }
    #endif
    return !sample
  }
  func refreshTrip() {
    #if DEBUG
      if let trainingUpdate {
        areas = [trainingUpdate]
        self.trainingUpdate = nil
        departures?.reload(areas, board: board)
        return
      }
    #endif
    guard !sample, let row = departures?.current else { return }
    checkingTrip = true
    Task {
      await queue.refreshVisible(.manual, row: row)
      await refresh()
    }
  }

  func proposeComparison(fuelOnly: Bool = false) {
    saveMessage = nil
    guard let panel = departures, !failedSave, !savingReview else { return }
    do {
      let request = try fuelOnly ? panel.fuelCorrection() : panel.comparisonSave()
      if request.summary == nil { saveComparison(request) } else { comparisonOffer = request }
    } catch {
      saveMessage = "Check the selected trip and renew any affected route reviews before saving."
    }
  }

  func saveComparison(_ request: ComparisonSave) {
    comparisonOffer = nil
    guard !sample, let panel = departures, panel.stillMatches(request),
      !failedSave, !savingReview
    else {
      saveMessage = "Comparison changed · Check the latest readings before saving."
      return
    }
    savingReview = true
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave, departures === panel, panel.stillMatches(request) else {
        saveMessage = "Comparison changed · Review and confirm again."
        return
      }
      do {
        let updated = try await queue.saveComparison(request)
        guard departures === panel else {
          await refresh()
          return
        }
        personal = updated
        panel.adopt(personal)
        saveMessage =
          request.fuelOnly
          ? "Fuel saved · Forecast unchanged" : "Comparison saved · Previous version in history"
      } catch PlotError.stale {
        saveMessage = "Comparison changed · Check the latest readings and reviews before saving."
        await refresh()
        panel.reload(areas, board: board)
      } catch {
        saveMessage = "Couldn’t save this comparison. Previous version kept."
      }
    }
  }
  var crossing = Crossing.back
  var stretch: Int?
  var restoreStretch: Int?
  private var previousCrossing: (WarningFocus, StripPosition, Crossing)?

  var ruler = Ruler()
  var editPoint: PointEdit = .append
  var plotMessage: String?
  var failedSave = false
  var savingReview = false
  var workingName = ""
  var seed = [Point]()
  var coordinate = ""
  var original: Point?
  var waypoint: Feature?
  var previousTool = PlotTool.chart
  var proposed: [Point]?
  var stopMove: StopMove?
  private var reorderedPoint: Int?
  private var searchTask: Task<Suggestion, Error>?
  private var searchID = UUID()
  private(set) var suggestion: Suggestion?
  private(set) var failure: SuggestionFailure?
  private(set) var showingSuggestion = false
  var searching: Bool { searchTask != nil }
  var displayed: PassageResult? {
    guard let suggestion else { return result }
    return suggestion.line(suggested: showingSuggestion)
  }
  var comparisonID: String {
    if departures != nil { return stretch == nil ? "Departures" : "Crossing" }
    if searching { return "Search" }
    if suggestion != nil { return showingSuggestion ? "Suggestion" : "Original" }
    return failure == nil ? "" : "Retry"
  }
  var issueIndex: Int?
  private(set) var result: PassageResult?
  private var checkTask: Task<PassageResult, Error>?
  private var checkEpoch = 0
  var focusReturn: Int?
  var issueListOpen = false
  private var issueCamera: (WarningFocus, StripPosition)?
  private var repairOrigin: (index: Int, camera: (WarningFocus, StripPosition), focus: Int?)?
  private var personalWrite: Task<Void, Never>?
  private var editToken = 0
  private var loadedPersonal = false
  var hidden = Set<ChartLayer>()
  private var engine = ChartEngine()
  private var recordSample = false
  private(set) var ready = false
  let queue: Downloads
  private var epoch = -1
  private(set) var tideLayers = [UUID: TideLayer]()
  private(set) var tideEstimate: Estimate?
  private(set) var tide: TidePanel?

  private func loadStations() {
    tide?.reload(areas.map { ($0, tideLayers[$0.id]?.stations ?? []) })
  }

  func openTide(_ point: Point, direct: UUID? = nil) {
    tide = TidePanel(point: point, original: strip.position, now: Date(), direct: direct) {
      UIAccessibility.post(notification: .announcement, argument: $0)
    }
    _ = strip.show(.inspection)
    loadStations()
  }

  func closeTide() {
    guard let tide else { return }
    if let previous = tide.separate {
      _ = strip.show(previous)
      tide.restoreGap()
    } else {
      tide.cancel()
      _ = strip.show(tide.original)
      self.tide = nil
      UIAccessibility.post(notification: .announcement, argument: "Previous chart view restored")
    }
  }

  // An incident camera is ephemeral. A draft, warning or distant preview keeps its own focus.
  var incidentCamera: Snapshot?
  func frameIncident() {
    let state = recording.view
    guard let point = state.selectedMOB?.fix?.point else {
      if incidentCamera == nil { incidentCamera = presentedChart }
      return
    }
    var frame = snapshot
    let area = Bounds(point, state.currentBoat?.point ?? point)
    frame.center = area.center
    frame.span = max(
      0.003, ChartProjection(center: area.center, span: 1, width: 440, height: 110).fit(area) * 1.3)
    incidentCamera = frame
  }

  var presentedChart: Snapshot {
    if let incidentCamera { return incidentCamera }
    if let camera = exploreCamera {
      var frame = Snapshot()
      frame.center = camera.center
      frame.span = camera.span
      return frame
    }
    return tide?.focus(snapshot) ?? snapshot
  }

  private(set) var areas = [SavedArea]()
  private(set) var jobs = [Download]()
  private(set) var personal = Personal() {
    didSet { if recording.ready { navigationChanged() } }
  }

  func navigationChanged() {
    recording.send(.navigation(personal, areas, board))
  }

  func returnToHelm() {
    recording.closeAlarm()
    recording.selected = nil
    endComparison()
    leaveBulletin()
    library = false
    snapshot.selectedID = nil
    enter(.chart)
  }

  func follow(_ route: FollowRoute) {
    guard !failedSave, !savingReview else { return }
    returnToHelm()
    navigationChanged()
    recording.send(.follow(route, recording.access))
  }
  private(set) var free = 0
  private(set) var estimate: Estimate?
  private(set) var link = TransferLink.wifi
  var window = RequestWindow(Date())
  var library = false
  var replacing: UUID?
  var pendingRemoval: SavedArea?
  var releaseOnly = false
  var impact = [String]()
  private var urgent = [String]()
  private var previewTask: Task<Void, Never>?
  init() {
    let connection = Connection()
    queue = Downloads(
      directory: directory, warningsEnabled: true, tidesEnabled: true,
      seabedEnabled: true, forecastsEnabled: true,
      link: { connection.current })
  }
  private var writing: Task<Void, Never>?
  private var generation = 0
  private(set) var snapshot = Snapshot()
  private(set) var selection = ChartSelection()
  private(set) var strip = StripState()
  private(set) var overview = [Feature]()
  private(set) var warning: String?
  private(set) var sample = false
  private(set) var sampleLargest = false
  private(set) var fixedAppearance: Appearance?
  var expanded = false
  private(set) var board = WarningBoard()
  private(set) var warningScope: Set<UUID>?
  private(set) var inspection: Inspection?
  private(set) var overlap: Bounds?
  var overlapStops = [String]()
  private var bulletinRevision = 0
  var selectedNotice: Notice? { inspection.flatMap { board.notice($0.id) } }
  var canFrameWarning: Bool {
    guard let notice = selectedNotice else { return false }
    return notice.kind != .regional && !notice.shapes.isEmpty
      && (notice.endedAt ?? .distantFuture) > board.now
  }

  func open() async {
    defer {
      ready = true
      if sample || !loadedPersonal { finder.replace(snapshot, gems: personal.gems) }
    }
    guard !ready else { return }
    overview = await Task.detached { Overview.features }.value
    #if DEBUG
      let args = ProcessInfo.processInfo.arguments
      if let index = args.firstIndex(of: "--busy"), args.count > index + 3 {
        sample = true
        sampleLargest =
          args[index + 2] == "largest" && !args.contains("-UIPreferredContentSizeCategoryName")
        fixedAppearance = Appearance(rawValue: args[index + 1])
        strip = StripState(StripPosition(rawValue: args[index + 3]) ?? .collapsed)
        if args.contains("--record") || args.contains("--reopen") {
          recordSample = true
          engine = ChartEngine(
            directory: FileManager.default.urls(
              for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "UITestChart"))
          if args.contains("--reopen") {
            snapshot = await engine.restore()
            return
          }
        }
        if args.contains("--clearance"),
          let scene = try? ClearanceExercise(args.contains("--return") ? .home : .out)
        {
          snapshot = scene.area.chart
          board = scene.board
          areas = [scene.area]
          personal = scene.book
          tool = .passage
          refreshRoute()
          return
        }
        if args.contains("--refresh"), let exercise = try? RefreshExercise() {
          snapshot = exercise.first.chart
          snapshot.span = 0.004
          board = exercise.board
          areas = [exercise.first]
          trainingUpdate = exercise.second
          personal = exercise.book
          tool = .passage
          startComparison()
          return
        }
        if let flag = args.firstIndex(of: "--departures"), args.indices.contains(flag + 1),
          let minute = Int(args[flag + 1]),
          let exercise = try? DepartureExercise(
            minute: minute, diverging: args.contains("--diverging"), fuel: args.contains("--fuel"))
        {
          snapshot = exercise.area.chart
          board = exercise.board
          areas = [exercise.area]
          personal = exercise.book
          tool = .passage
          startComparison(chooseBoat: args.contains("--choose-boat"))
          if args.contains("--changed-rate") { departures?.rate = "24.03" }
          return
        }
        snapshot = busyScene()
        if args.contains("--bays") {
          var marks = snapshot.features.filter { ["pier", "marina"].contains($0.kind) }
          let point = Point(8.926, 44.4033)
          marks += [
            Feature(id: "bay-a", kind: "anchorage", name: "Cala Levante", paths: [[point]]),
            Feature(
              id: "bay-b", kind: "mooring_buoy", paths: [[Point(8.924, 44.4033)]],
              tags: ["maxlength": "10 m"]),
            Feature(id: "bay-c", kind: "mooring_buoy", paths: [[Point(8.925, 44.404)]]),
            Feature(
              id: "bay-d", kind: "restaurant", name: "La Dársena", paths: [[Point(8.925, 44.405)]]),
          ]
          guard let exercise = try? DepartureExercise(minute: 0, diverging: true, additional: marks)
          else { return }
          snapshot = exercise.area.chart
          areas = [exercise.area]
          personal = exercise.book
          board = exercise.board
          tool = .passage
          let level = strip.position
          let view = ChartProjection(
            center: snapshot.center, span: snapshot.span, width: 390, height: 260)
          compareStops(view)
          stopHeight(level)
          return
        }
        if args.contains("--stops") {
          let cafe = Feature(
            id: "cafe", kind: "restaurant", name: "La Dársena",
            paths: [[Point(8.923, 44.4056)]],
            tags: [
              "amenity": "restaurant", "opening_hours": "Mo-Sa 18:00-22:00", "name:el": "Ταβέρνα",
            ])
          snapshot.features.removeAll { $0.kind == "land" }
          snapshot.features += [
            cafe,
            Feature(
              id: "edge", kind: "coastline", paths: [[Point(8.914, 44.408), Point(8.934, 44.408)]]),
          ]
          for i in 0..<32 {
            snapshot.features.append(
              Feature(
                id: "berth-" + String(i), kind: "marina", name: "Darsena",
                paths: [[Point(8.926 + Double(i) / 100000, 44.406)]]))
          }
          snapshot.center = Point(8.923, 44.405)
          snapshot.span = 0.011
          snapshot.selectedID = cafe.id
          areas = [SavedArea(id: UUID(), name: "Harbor", chart: snapshot)]
          let panel = StopPanel()
          let view = ChartProjection(
            center: snapshot.center, span: snapshot.span, width: 390, height: 240)
          finder.capture(view)
          finder.query = "darsena"
          finder.anchor = cafe.id
          panel.fromResults = true
          panel.selected = await Task.detached { [scene = snapshot] in
            StopIndex(snapshot: scene, gems: []).stops.first { $0.id == cafe.id }
          }.value
          panel.page = .aim
          panel.aim(Point(8.922, 44.4044))
          stopPanel = panel
          return
        }
        if args.contains("--leg") || args.contains("--suggest") {
          snapshot.selectedID = nil
          snapshot.features.removeAll { $0.id == "sample-land" }
          snapshot.features += [
            Feature(
              id: "shore", kind: "coastline", paths: [[Point(8.914, 44.408), Point(8.934, 44.408)]]),
            Feature(
              id: "outer", kind: "pier", paths: [[Point(8.92, 44.405), Point(8.92, 44.408)]]),
            Feature(
              id: "inner", kind: "pier", paths: [[Point(8.924, 44.405), Point(8.924, 44.408)]]),
          ]
          if args.contains("--suggest") {
            snapshot.center = Point(8.925, 44.4055)
            snapshot.holes = args.contains("--gap") ? snapshot.holes : []
            snapshot.features.removeAll {
              ["pier", "inner", "breakwater", "sample-water"].contains($0.id)
            }
            snapshot.features.append(
              Feature(
                id: "pm/training", kind: "water",
                paths: [
                  [
                    Point(8.914, 44.401), Point(8.934, 44.401), Point(8.934, 44.408),
                    Point(8.927, 44.408), Point(8.926, 44.405), Point(8.923, 44.404),
                    Point(8.922, 44.408), Point(8.914, 44.408), Point(8.914, 44.401),
                  ]
                ]))
            snapshot.features.append(
              Feature(
                id: "cape", kind: "land",
                paths: [
                  [
                    Point(8.922, 44.408), Point(8.923, 44.404), Point(8.926, 44.405),
                    Point(8.927, 44.408), Point(8.922, 44.408),
                  ]
                ]))
          }
          areas = [SavedArea(id: UUID(), name: "Training chart", chart: snapshot)]
          do {
            try personal.start(
              "Porto Antico", points: [Point(8.919, 44.406), Point(8.932, 44.406)])
            tool = .passage
            refreshRoute()
          } catch { plotMessage = "Training scene unavailable" }
        }
        if args.contains("--tide") || args.contains("--tide-gap") {
          let date = Date(timeIntervalSince1970: 1_801_349_100)
          snapshot.request = RequestWindow(date)
          board = .busy(at: snapshot.center, now: date)
          if let id = board.areas.keys.first, let station = TideLayer.training.stations.first {
            areas = [SavedArea(id: id, name: "Porto Antico", chart: snapshot)]
            tideLayers = [id: .training]
            let previous = strip.position
            openTide(args.contains("--tide-gap") ? snapshot.center : station.point)
            tide?.select(date)
            _ = strip.show(previous)
          }
        }
        if args.contains("--warnings") || args.contains("--warning-overlap") {
          board = .busy(at: snapshot.center, now: snapshot.downloaded ?? Date())
          if let (id, bounds) = board.areas.first {
            snapshot.area = bounds
            areas = [SavedArea(id: id, name: "Porto Antico", chart: snapshot)]
          }
          if args.contains("--warnings") {
            expanded = true
            warningScope = Set(board.areas.keys)
            if strip.position == .inspection,
              let closure = board.summary(Set(board.areas.keys)).current.first
            {
              inspection = Inspection(id: closure.id, focus: WarningFocus(snapshot), level: .list)
            }
          }
        }
        if let index = args.firstIndex(of: "--trip"), args.indices.contains(index + 1) {
          await recording.scene(args[index + 1])
        }
        if recordSample { snapshot.holes = [] }
        if args.contains("--update") {
          await previewFailure()
        }
        return
      }
    #endif
    do {
      try await queue.open()
      personal = await queue.personal
      loadedPersonal = true
      let saved = try await queue.view()
      if generation == 0 {
        snapshot = saved
        snapshot.first = nil
        snapshot.second = nil
      }
      await refresh()
      if personal.current != nil {
        enter(.passage)
      }
    } catch {
      plotMessage = "Library unavailable. Reopen to retry."
      snapshot = await engine.restore()
      warning = "Saved changes unavailable. Reopen to retry."
    }
  }

  #if DEBUG
    var incidentLoad: String?
    private func incidentExercise() async {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let features = snapshot.features
      let extract: ChartEngine.Extractor = { cells, _, _ in
        try await Task.sleep(for: .milliseconds(350))
        return Layer(revision: "Training", features: features, covered: cells)
      }
      let downloads = Downloads(directory: folder, display: extract, original: extract)
      let bounds = Bounds(west: 8.9, south: 44.39, east: 8.96, north: 44.42)
      do {
        try await downloads.open()
        let training = try await Task.detached { try RefreshExercise() }.value
        for i in 0..<30 {
          try Task.checkCancellation()
          let target = await downloads.areas.first?.id
          try await downloads.enqueue(bounds, window: RequestWindow(Date()), replacing: target)
          let area = i.isMultiple(of: 2) ? training.first : training.second
          if !ProcessInfo.processInfo.arguments.contains("--guided") { areas = [area] }
          departures?.reload(areas, board: board)
          #if targetEnvironment(simulator)
            if i > 0 { recording.loadFix() }
          #endif
          incidentLoad = "Simulated alarm · Download and forecast refresh \(i + 1)"
          _ = try await Task.detached {
            try PassageResult(training.book, areas: [area], board: training.board)
          }.value
          try await downloads.wait()
        }
        incidentLoad = "Simulated alarm · Exercise complete"
      } catch { incidentLoad = "Exercise stopped" }
    }
  #endif

  func monitor() async {
    await open()
    #if DEBUG
      let args = ProcessInfo.processInfo.arguments
      if sample, let i = args.firstIndex(of: "--guided"), args.indices.contains(i + 1) {
        snapshot.selectedID = nil
        snapshot.span = 0.012
        if ["alarms", "alarm-return"].contains(args[i + 1]) {
          areas = [FreeTripCoordinator.detourArea]
          board = FreeTripCoordinator.alarmBoard(home: args[i + 1] == "alarm-return")
          tool = .chart
        }
        if ["detour", "divert-home"].contains(args[i + 1]) {
          areas = [FreeTripCoordinator.detourArea]
        }
        var stay: StayExercise?
        if args[i + 1].hasPrefix("stay") {
          let name = args[i + 1]
          stay = try? await Task.detached { try StayExercise(name) }.value
          if let stay {
            areas = [stay.area]
            board = stay.board
            tool = .chart
          }
        }
        recording.guidedScene(args[i + 1], chart: self, stay: stay)
        if args.contains("--mob-load") { await incidentExercise() }
      }
      if sample, let i = args.firstIndex(of: "--mob"), args.indices.contains(i + 1) {
        if args.contains("--distant") { frameTrip(Point(15, 40)) }
        recording.exerciseMOB(args[i + 1], chart: self)
        if args.contains("--mob-load") { await incidentExercise() }
      }
    #endif
    if !sample {
      recording.open(self, directory: directory)
      navigationChanged()
    }
    while !Task.isCancelled && !sample {
      try? await Task.sleep(for: .milliseconds(jobs.isEmpty || recording.pressure ? 1500 : 400))
      if visible { await refresh() }
    }
  }

  func updateBulletin() async {
    guard !sample else { return }
    bulletinRevision += 1
    let ticket = bulletinRevision
    let next = await queue.warnings()
    guard ticket == bulletinRevision else { return }
    let old = selectedNotice
    let oldTime = board.now
    let coverageChanged = areas.contains { area in
      [area.chart.issue, area.chart.expires].compactMap { $0 }.contains {
        ($0 <= oldTime) != ($0 <= next.now)
      }
    }
    if coverageChanged { epoch = -1 }
    let changed =
      coverageChanged || departures?.expires(between: oldTime, and: next.now) == true
      || !board.sameNavigation(as: next)
      || [personal.current?.timing?.departure, departures?.timing.departure].compactMap { $0 }
        .contains { oldTime <= $0 && next.now > $0 }
      || areas.contains { area in
        area.release.stale(at: oldTime) != area.release.stale(at: next.now)
      }
    let expiration =
      bays != nil
      && areas.contains { area in
        area.forecasts.contains {
          $0.usable(at: oldTime) != $0.usable(at: next.now)
            || $0.stale(at: oldTime) != $0.stale(at: next.now)
        }
      }
    board = next
    if changed { navigationChanged() }
    if changed || expiration { reloadBays() }
    if changed {
      departures?.reload(areas, board: board)
      refreshRoute()
    }
    if let old, !recording.showingIncident, recording.view.active == nil {
      if let updated = selectedNotice {
        if let change = updated.announcement(after: old, from: oldTime, to: board.now) {
          UIAccessibility.post(notification: .announcement, argument: change)
        }
      } else {
        UIAccessibility.post(notification: .announcement, argument: "Warning details unavailable")
      }
    }
  }

  private func refresh() async {
    tide?.tick(Date())
    await updateBulletin()
    let current = await queue.progress()
    let transitions = current.compactMap { job -> String? in
      guard let old = jobs.first(where: { $0.id == job.id }), old.state != job.state else {
        return nil
      }
      return job.name + " · " + job.state.rawValue
    }
    if !transitions.isEmpty && !recording.showingIncident && recording.view.active == nil {
      UIAccessibility.post(
        notification: .announcement, argument: transitions.joined(separator: ". "))
    }
    jobs = current
    if let message = await queue.notice { warning = message }
    urgent = await queue.restrictions()
    free = await queue.freeSpace()
    link = await queue.connection()
    automaticRefresh = await queue.automaticRefresh
    if visible && loadedPersonal
      && (recording.view.active != nil || departures == nil || departures?.current != nil)
    {
      if recording.view.active != nil || recording.view.status == .waiting {
        await queue.refreshVisible(
          .visible, area: freeArea, areaOnly: true,
          guided: (recording.view.waitingRoute ?? recording.view.active?.guidance?.route)?.path)
      } else {
        await queue.refreshVisible(.visible, row: departures?.current, area: openArea)
      }
    }
    checkingTrip = await queue.refreshing
    checkResults = await queue.refreshStatus
    let version = await queue.revision
    guard epoch != version else { return }
    let saved = await queue.areas
    let grids = await queue.seabed()
    let layers = await queue.tides()
    let cost = await queue.tideEstimate()
    let ticket = generation
    var chart = await queue.chart(snapshot)
    chart.validateGemSelection(personal.gems)
    guard await queue.revision == version, ticket == generation, epoch < version else { return }
    let changedForecasts = saved.map(\.forecastRevision) != areas.map(\.forecastRevision)
    let changedCharts =
      saved.map(\.chart) != areas.map(\.chart) || saved.map(\.id) != areas.map(\.id)
    let changedRelease = saved.map(\.release.successful) != areas.map(\.release.successful)
    let invalidated = epoch < 0
    epoch = version
    areas = saved
    if changedCharts || changedRelease || changedForecasts || invalidated { navigationChanged() }
    gridLayers = grids
    tideLayers = layers
    tideEstimate = cost
    loadStations()
    if !selection.editing && tide == nil { selection = ChartSelection() }
    if let pendingRemoval {
      self.pendingRemoval = saved.first { $0.id == pendingRemoval.id }
      if self.pendingRemoval == nil { replacing = nil }
    }
    if invalidated || changedCharts {
      finder.replace(chart, gems: personal.gems)
    }
    snapshot = chart
    if invalidated || changedCharts || changedRelease || changedForecasts {
      reloadBays()
      departures?.reload(areas, board: board)
    }
    if changedCharts || changedRelease || result == nil && !searching && suggestion == nil {
      refreshRoute()
    }
    preview()
  }

  func perform(_ operation: @escaping @Sendable (Downloads) async throws -> Void) {
    guard !sample else { return }
    warning = nil
    Task {
      do { try await operation(queue) } catch {
        warning = (error as? CoastError ?? .storage).rawValue
      }
      await refresh()
    }
  }

  func preview() {
    let bounds = snapshot.selection
    let target = replacing
    let saved = areas
    let local = personal
    let dates = window
    estimate = nil
    previewTask?.cancel()
    guard selection.editing || pendingRemoval != nil else {
      impact = []
      snapshot.stretches = nil
      return
    }
    previewTask = Task {
      let worker = Task.detached {
        Impact(areas: saved, personal: local, proposal: bounds, replacing: target)
      }
      let result = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      var cost: Estimate?
      if let bounds, snapshot.canDownload { cost = await queue.estimate(bounds, window: dates) }
      guard !Task.isCancelled else { return }
      impact = result.lines
      snapshot.stretches = selection.editing || pendingRemoval != nil ? result.stretches : nil
      estimate = cost
    }
  }

  func show(_ position: StripPosition) {
    if let transition = strip.show(position) {
      UIAccessibility.post(notification: .announcement, argument: transition)
    }
  }

  private func edit(_ change: (inout Snapshot, inout ChartSelection) -> Void) {
    generation += 1
    var next = snapshot
    change(&next, &selection)
    if inspection == nil, overlap == nil,
      snapshot.center != next.center || snapshot.span != next.span
    {
      warningScope = nil
    }
    let changed = snapshot.first != next.first || snapshot.second != next.second
    snapshot = next
    if changed { preview() }
    guard bays == nil, inspection == nil, issueIndex == nil, stretch == nil, ready,
      !sample || recordSample
    else { return }
    let previous = writing
    writing = Task {
      await previous?.value
      do {
        if recordSample { try await engine.save(next) } else { try await queue.saveView(next) }
      } catch { warning = CoastError.storage.rawValue }
    }
  }

  var atHelm: Bool {
    recording.view.active != nil && recording.selected == nil && !recording.showingIncident
      && !library && !selection.editing && !exploring && !comparingBays && !showingStops
      && tide == nil && inspection == nil && tool == .chart
      && (snapshot.selected == nil || strip.position == .collapsed)
  }

  func helmProjection(_ chart: Snapshot, width: Double, height: Double) -> ChartProjection {
    if !recording.showingIncident, let frame = recording.alarmFrame {
      let view = ChartProjection(
        center: frame.center, span: chart.span, width: width, height: height)
      return ChartProjection(
        center: frame.center, span: max(0.003, view.fit(frame) * 1.2), width: width, height: height)
    }
    let camera = recording.orientation
    if atHelm, let trip = recording.view.active {
      if let center = camera.panned {
        return ChartProjection(
          center: center, span: chart.span, width: width, height: height,
          rotation: camera.rotation)
      }
      return .following(
        recording.view.currentBoat?.point ?? trip.last.point,
        span: chart.span, width: width, height: height, rotation: camera.rotation)
    }
    return ChartProjection(center: chart.center, span: chart.span, width: width, height: height)
  }

  func pan(_ center: Point) {
    if atHelm {
      recording.orientation.pan(to: center)
      return
    }
    if incidentCamera != nil {
      incidentCamera?.center = center
      return
    }
    if exploring {
      exploreCamera?.center = center
      return
    }
    edit { chart, _ in chart.center = center }
  }

  func zoom(_ span: Double) {
    if incidentCamera != nil {
      incidentCamera?.span = span
      return
    }
    if exploring {
      exploreCamera?.span = span
      return
    }
    edit { chart, _ in chart.span = span }
  }

  func recenter() {
    if atHelm {
      recording.orientation.recenter()
      return
    }
    if comparingBays, let bays {
      pan(bays.boat ?? bays.place ?? bays.panel.scope.bounds.center)
      return
    }
    if showingStops, let point = stopPanel?.selected?.point {
      pan(point)
      return
    }
    if exploring {
      pan(snapshot.center)
      return
    }
    edit { chart, _ in
      if let selected = chart.selected {
        chart.center = chart.anchor(selected)
      } else if let area = chart.area {
        chart.center = area.center
      } else {
        chart.center = Bounds.basin.center
        chart.span = 47
      }
    }
  }

  func fit(_ projection: ChartProjection) {
    guard let area = snapshot.area else { return }
    edit { chart, _ in
      chart.center = area.center
      chart.span = projection.fit(area)
    }
  }

  func move(first: Bool, to point: Point) {
    edit { chart, _ in chart.move(first: first, to: point) }
  }

  func frame(_ saved: SavedArea, _ projection: ChartProjection) {
    guard let area = saved.chart.area else { return }
    edit { chart, _ in
      chart.center = area.center
      chart.span = projection.fit(area)
    }
  }

  func review(_ saved: SavedArea, _ projection: ChartProjection, release: Bool) {
    releaseOnly = release
    replacing = release ? nil : saved.id
    pendingRemoval = saved
    frame(saved, projection)
    preview()
  }

  func clearReview() {
    replacing = nil
    pendingRemoval = nil
    preview()
  }

  func area(_ saved: SavedArea? = nil) {
    overlap = nil
    overlapStops = []
    warningScope = nil
    library = false
    pendingRemoval = nil
    replacing = saved?.id
    window = saved?.chart.request?.fresh(Date()) ?? RequestWindow(Date())
    expanded = false
    edit { chart, state in
      state.start(&chart)
      if let bounds = saved?.chart.area {
        chart.first = Point(bounds.west, bounds.south)
        chart.second = Point(bounds.east, bounds.north)
      }
    }
    preview()
    show(.inspection)
  }

  func reset(_ corner: Corner) {
    edit { chart, state in state.reset(&chart, corner: corner) }
  }

  func finish() {
    clearReview()
    edit { chart, state in state.end(&chart) }
    show(stopPanel == nil ? .collapsed : .inspection)
  }

  func toggleWarnings(_ bulletin: ChartBulletin, area: UUID? = nil) {
    exploreCamera = nil
    if inspection != nil {
      back()
      return
    }
    tide?.cancel()
    tide = nil
    expanded = area != nil || !expanded
    warningScope = expanded ? (area.map { Set([$0]) } ?? bulletin.areaIDs) : nil
    overlap = nil
    overlapStops = []
    show(expanded ? .list : .collapsed)
  }

  func leaveBulletin() {
    expanded = false
    overlap = nil
    overlapStops = []
    warningScope = nil
  }

  func inspect(_ notice: Notice, in bulletin: ChartBulletin, projection: ChartProjection) {
    let level = strip.position
    warningScope = bulletin.areaIDs
    inspection = Inspection(id: notice.id, focus: WarningFocus(snapshot), level: level)
    _ = strip.show(.inspection)
    frameNotice(projection, from: level)
    UIAccessibility.post(
      notification: .announcement, argument: notice.heading + " · " + notice.phase(at: board.now))
  }

  func frameNotice(_ projection: ChartProjection, from previous: StripPosition) {
    guard let inspection, canFrameWarning, let extent = selectedNotice?.bounds
    else { return }
    let total = (projection.height + 108) / previous.chartFraction
    let target = ChartProjection(
      center: extent.center, span: projection.span, width: projection.width,
      height: total * strip.position.chartFraction - 108)
    generation += 1
    inspection.focus.frame(extent, projection: target, chart: &snapshot)
  }

  func back() {
    guard let inspection else { return }
    generation += 1
    inspection.focus.restore(&snapshot)
    _ = strip.show(inspection.level)
    self.inspection = nil
    if !expanded && overlap == nil { warningScope = nil }
    UIAccessibility.post(notification: .announcement, argument: "Previous chart view restored")
  }

  func tap(_ point: Point, projection: ChartProjection, bulletin: ChartBulletin) {
    if comparingBays, let bays {
      if bays.aiming { bays.aim(point) } else { pan(point) }
      return
    }
    if let panel = stopPanel, showingStops {
      if !panel.saving {
        if panel.page == .aim || panel.page == .start {
          panel.aim(point)
        } else if panel.page == .results, !stopScene(projection).members(at: point).isEmpty {
          stopOverlap(point, projection: projection, bulletin: bulletin)
        } else {
          pan(point)
        }
      }
      return
    }
    if tool == .passage, stopPanel == nil, inspection == nil, !expanded, !selection.editing,
      !exploring
    {
      if let line = crossing.check(departures?.current),
        let hit = line.estimate(at: point, in: projection)
      {
        frameStretch(crossing, hit, projection)
        return
      }
      if departures == nil, let hit = displayed?.active.estimate(at: point, in: projection) {
        walk(hit, projection)
        return
      }
    }
    if let departures, stretch == nil, inspection == nil, !expanded {
      departures.aim(projection, near: point)
      return
    }
    if exploring {
      pan(point)
      return
    }
    guard inspection == nil else { return }
    if !selection.editing && !expanded && (tool == .passage || tool == .measure || tool == .mark) {
      pan(point)
      return
    }
    expanded = false
    warningScope = nil
    overlap = nil
    overlapStops = []
    if selection.editing {
      edit { chart, state in state.mark(&chart, at: point) }
    } else {
      library = false
      clearReview()
      if tool == .chart, !stopScene(projection).members(at: point).isEmpty {
        stopOverlap(point, projection: projection, bulletin: bulletin)
        return
      }
      let box = projection.hitBox(at: point)
      let warnings = bulletin.matches(box)
      let tolerance = snapshot.span * 22 / projection.width
      if !warnings.isEmpty {
        if warnings.count == 1, snapshot.matches(point, tolerance: tolerance).isEmpty,
          let notice = warnings.first
        {
          inspect(notice, in: bulletin, projection: projection)
        } else {
          overlap = box
          warningScope = bulletin.areaIDs
          show(.list)
        }
        return
      }
      edit { chart, state in state.inspect(&chart, at: point, tolerance: tolerance) }
      if let id = snapshot.selectedID, let stop = listing(id) {
        inspectStop(stop)
      } else if !selection.matches.isEmpty {
        show(.list)
      } else if snapshot.selected != nil {
        show(.inspection)
      } else {
        pan(Point(min(42, max(-12, point.lon)), min(52, max(24, point.lat))))
      }
    }
  }

  func choose(_ feature: Feature) {
    if let stop = listing(feature.id) {
      inspectStop(stop)
      return
    }
    overlap = nil
    overlapStops = []
    warningScope = nil
    library = false
    clearReview()
    expanded = false
    edit { chart, state in state.choose(&chart, feature: feature) }
    show(.inspection)
  }

  func download(asNew: Bool = false) {
    guard ready, !sample, snapshot.canDownload, let bounds = snapshot.selection, window.valid else {
      return
    }
    let dates = window.fresh(Date())
    let id = asNew ? nil : replacing
    let mobile = link == .mobile
    Task {
      do {
        try await queue.enqueue(bounds, window: dates, replacing: id, mobile: mobile)
        finish()
        library = stopPanel == nil
        show(.list)
        await refresh()
      } catch { warning = (error as? CoastError ?? .storage).rawValue }
    }
  }

  var notices: [String] {
    var list = [String]()
    if let warning { list.append(warning) }
    if !snapshot.holes.isEmpty {
      list.append(
        snapshot.holes.count == 1
          ? "Incomplete · 1 missing section"
          : "Incomplete · \(snapshot.holes.count) missing sections")
    }
    if let job = jobs.first { list.append(job.name + " · " + job.state.rawValue) }
    if !sample, let selected = snapshot.selected, let date = snapshot.detailDate(selected.id),
      Date().timeIntervalSince(date) > 604800
    {
      list.append("Map over seven days old · Review before use")
    }
    list.insert(contentsOf: urgent, at: 0)
    list.append(
      contentsOf: snapshot.messages.filter {
        !($0.hasPrefix("Incomplete") && !snapshot.holes.isEmpty)
      })

    list.append("Overview and seed marks · context only")
    list.append("Depth, clearance and access unknown")
    return list
  }

  #if DEBUG
    private func previewFailure() async {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      let sampleQueue = Downloads(directory: directory, available: { 0 })
      defer { try? FileManager.default.removeItem(at: directory) }
      guard let box = snapshot.area else { return }
      do {
        try await sampleQueue.open()
        let id = try await sampleQueue.enqueue(box, window: RequestWindow(Date()))
        try await sampleQueue.wait()
        jobs = await sampleQueue.jobs
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        areas = [SavedArea(id: job.target, name: job.name, chart: snapshot)]
        let trip = Voyage(
          name: "Harbour", outbound: [snapshot.center, Point(8.932, 44.405)],
          home: [Point(8.932, 44.405), snapshot.center])
        var local = Personal()
        local.plans = [trip]
        let result = Impact(areas: areas, personal: local, proposal: nil, replacing: nil)
        snapshot.stretches = result.stretches
        impact = result.lines
        library = true
      } catch { warning = CoastError.storage.rawValue }
    }

    private func busyScene() -> Snapshot {
      var scene = Snapshot()
      let tip = Point(8.924, 44.407)
      scene.center = tip
      scene.span = 0.022
      scene.downloaded = Date(timeIntervalSince1970: 1_797_552_000)
      scene.features = [
        Feature(
          id: "sample-land", kind: "land",
          paths: [
            [
              Point(8.914, 44.401), Point(8.934, 44.401), Point(8.934, 44.414),
              Point(8.914, 44.414), Point(8.914, 44.401),
            ]
          ]),
        Feature(
          id: "sample-water", kind: "water",
          paths: [
            [
              Point(8.914, 44.401), Point(8.934, 44.401), Point(8.934, 44.408),
              Point(8.931, 44.408), Point(8.931, 44.411), Point(8.929, 44.411),
              Point(8.929, 44.408), Point(8.928, 44.408), Point(8.928, 44.41),
              Point(8.920, 44.41), Point(8.920, 44.4075), Point(8.919, 44.4075),
              Point(8.919, 44.412), Point(8.917, 44.412), Point(8.917, 44.407),
              Point(8.914, 44.406), Point(8.914, 44.401),
            ]
          ]),
        Feature(
          id: "breakwater", kind: "breakwater",
          paths: [
            [
              Point(8.916, 44.4068), Point(8.918, 44.405), Point(8.927, 44.405),
            ]
          ]),
        Feature(
          id: "pier", kind: "pier", name: "Molo di prova",
          paths: [[tip, Point(8.924, 44.41), Point(8.9243, 44.41), Point(8.9243, 44.407), tip]]),
        Feature(
          id: "light", kind: "light", name: "Fanale",
          paths: [[tip]], tags: ["seamark:light:colour": "red"]),
        Feature(
          id: "marina", kind: "marina", name: "Darsena",
          paths: [[Point(8.9235, 44.4071)]]),
      ]
      scene.selectedID = "pier"
      scene.area = Bounds(Point(8.914, 44.401), Point(8.934, 44.414))
      scene.holes = [Bounds(Point(8.928, 44.401), Point(8.934, 44.407))]
      return scene
    }
  #endif
}

struct Helm: View {
  #if DEBUG && targetEnvironment(simulator)
    @State private var transportReport = ""
  #endif
  @State private var model = ChartModel()
  @AppStorage("appearance") private var appearance = Appearance.system
  @Environment(\.scenePhase) private var phase
  @Environment(\.colorScheme) private var system
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.colorSchemeContrast) private var contrast

  private var stripID: String {
    let notice = model.inspection?.id ?? (model.expanded ? "Warnings" : "")
    let tide = model.tide.map { "Tide" + ($0.chosen?.id ?? "") } ?? ""
    return [
      model.strip.position.rawValue, tide, notice, model.tool.rawValue,
      model.issueIndex == nil ? "" : "Issue", model.comparisonID,
      model.proposed == nil ? "" : "Shared", model.exploring ? "Explore" : "",
      model.stopPanel?.page.rawValue ?? "",
      model.bays?.preview ?? (model.bays == nil ? "" : "Bays"),
    ].joined(separator: "/")
  }

  var body: some View {
    let mode = model.fixedAppearance ?? appearance
    let colors = (mode.scheme ?? system) == .dark ? ChartColors.night : .day
    let source = model.presentedChart
    GeometryReader { proxy in
      let frame = proxy.size
      let recorder = model.recording
      let showing = recorder.showingIncident
      let inspecting = recorder.inspectedAlarm != nil
      let height =
        showing
        ? max(160, frame.height * 0.41)
        : max(recorder.view.canMOB ? 132 : 0, frame.height * model.strip.position.chartFraction)
      let projection = model.helmProjection(
        source, width: frame.width, height: max(1, height - 108))
      let chart: Snapshot = {
        var projected = source
        projected.center = projection.center
        return projected
      }()
      let bulletin = ChartBulletin(
        board: model.board, scope: model.warningScope, projection: projection)
      VStack(spacing: 0) {
        Chart(
          model: model, chart: chart, colors: colors, projection: projection,
          increased: contrast == .increased, bulletin: bulletin
        )
        .frame(height: height)
        #if DEBUG && targetEnvironment(simulator)
          if !transportReport.isEmpty {
            Text(transportReport).accessibilityIdentifier("transport-audit")
          }
        #endif
        PinnedTurn(model: model, colors: colors)
        MOBReference(recorder: recorder, colors: colors)
        #if DEBUG
          if let load = model.incidentLoad {
            #if targetEnvironment(simulator)
              LoadIntervals(recorder: recorder)
            #endif
            Text(load).font(.footnote.bold()).dynamicTypeSize(...DynamicTypeSize.large)
              .accessibilityIdentifier("mob-load")
          }
        #endif
        ZStack {
          InstrumentStrip(
            model: model, chart: chart, colors: colors, projection: projection,
            appearance: $appearance, bulletin: bulletin
          )
          .opacity(showing || inspecting ? 0 : 1)
          .accessibilityHidden(showing || inspecting)
          .allowsHitTesting(!showing && !inspecting)
          .id(stripID)
          .transition(.opacity)
          if inspecting && !showing {
            AlarmInspector(model: model, colors: colors, projection: projection, bulletin: bulletin)
          }
          if showing {
            MOBPanel(model: model, recorder: recorder, colors: colors, projection: projection)
          }
        }
        .animation(
          reduced ? .linear(duration: 0.13) : .easeInOut(duration: 0.18),
          value: model.strip.position
        )
        .animation(.linear(duration: 0.13), value: model.comparisonID)
      }
      .animation(reduced ? nil : .easeInOut(duration: 0.18), value: model.strip.position)
      .background(Color(colors.land).ignoresSafeArea())
    }
    .foregroundStyle(Color(colors.ink))
    .tint(Color(colors.track))
    .buttonStyle(InstrumentButton(colors: colors))
    .preferredColorScheme(mode.scheme)
    .transformEnvironment(\.dynamicTypeSize) { value in
      if model.sampleLargest { value = .accessibility5 }
    }
    #if DEBUG && targetEnvironment(simulator)
      .task {
        guard ProcessInfo.processInfo.environment["ANDIAMO_DENY_NETWORK"] == "1" else { return }
        let result = await TransportAudit.probe() ? "Denied both" : "Control failed"
        while !Task.isCancelled {
          let counts = TransportAudit.shared.counts
          transportReport =
            "\(result) · \(counts.responses) responses · \(counts.ranges) ranges · \(counts.feeds) feeds"
          do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
      }
    #endif
    .task { await model.monitor() }
    .onReceive(
      NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
    ) { _ in
      Task { await model.powerChanged() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
      Task { await model.powerChanged() }
    }
    .task(id: phase) {
      guard phase == .active else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        let trip = model.recording.view
        if (!model.sample || ProcessInfo.processInfo.arguments.contains("--mob"))
          && (trip.canMOB || trip.listening || trip.active != nil || trip.live != nil
            || trip.status == .locating)
        {
          #if DEBUG
            if model.sample, ProcessInfo.processInfo.arguments.contains("live"),
              let last = trip.live, Date().timeIntervalSince(last.time) >= 2
            {
              let fix = TripFix(point: last.point, time: Date(), error: last.error)
              model.recording.send(.fix(trip.ticket, fix))
              continue
            }
          #endif
          model.recording.send(.tick)
        }
      }
    }
    .onChange(of: model.recording.activation) {
      if model.pendingRemoval != nil { model.clearReview() }
    }
    .onDisappear { model.recording.phase(.background) }
    .onChange(of: model.stopPanel?.page) { _, next in
      guard let next else { return }
      let panel = model.stopPanel
      UIAccessibility.post(notification: .announcement, argument: panel?.message ?? next.rawValue)
    }
    .task(id: phase) { await model.foreground(phase == .active) }
    .task(id: model.board.nextBoundary) {
      guard !model.sample, let date = model.board.nextBoundary else { return }
      do {
        try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        try Task.checkCancellation()
        await model.updateBulletin()
      } catch { return }
    }
    .onReceive(
      NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
    ) { _ in
      Task { await model.updateBulletin() }
    }
    .onChange(of: phase, initial: true) { _, next in
      model.recording.phase(next)
      if next == .active {
        model.tide?.tick(Date(), force: true)
        Task { await model.updateBulletin() }
      }
      if next == .background { model.perform { try await $0.suspend() } }
    }
  }
}

extension ChartModel {
  var libraryReady: Bool { loadedPersonal || sample }
  func updateBook(_ mutate: (inout Personal) throws -> Void) {
    guard libraryReady, !savingReview else { return }
    var value = personal
    do {
      try mutate(&value)
      if let id = recording.view.active?.guidance?.route.planID,
        !value.plans.contains(where: { $0.id == id })
      {
        plotMessage = "Stop following before removing this passage."
        return
      }
      personal = value
      plotMessage = nil
      editToken += 1
      refreshRoute()
      guard !sample else { return }
      let ticket = editToken
      let last = personalWrite
      personalWrite = Task {
        await last?.value
        do {
          try await queue.savePersonal(value)
          if editToken == ticket { failedSave = false }
        } catch { failedSave = true }
      }
    } catch { plotMessage = "Use a name and distinct consecutive positions." }
  }

  func enter(_ next: PlotTool) {
    if next != .passage {
      cancelSearch(announce: false)
      leaveIssue()
    }
    if next == .passage {
      original = snapshot.center
      coordinate = snapshot.center.minutes
    }
    tool = next
    stopMove = nil
    proposed = nil
    editPoint = .append
    plotMessage = nil
    show(next == .chart ? .collapsed : .inspection)
  }

  func saveMark(at point: Point, existing: Feature? = nil) {
    guard bays == nil, stopPanel == nil, !selection.editing, !exploring, inspection == nil,
      !expanded,
      tide == nil, !library,
      tool != .mark, departures == nil
    else { return }
    previousTool = tool
    waypoint = existing
    original = point
    workingName = existing?.name ?? ""
    coordinate = point.minutes
    enter(.mark)
  }

  func begin(_ points: [Point]) {
    seed = points
    workingName = ""
    enter(.new)
  }

  func revise(_ points: [Point], shared: SharedChange? = nil, reorderedFrom: Int? = nil) {
    var trial = personal
    do {
      let reordered = shared == nil ? reorderedFrom : reorderedPoint
      try trial.change(points, shared: shared, reorderedFrom: reordered)
      if personal.current?.stop != nil, trial.current?.stop == nil,
        (trial.current?.path(.out).count ?? 0) >= 2, points.count >= personal.path.count
      {
        stopMove = try StopMove(
          personal, points: points, shared: shared, reorderedFrom: reordered, areas: areas,
          board: board)
        proposed = nil
        plotMessage = nil
        return
      }
      updateBook { $0 = trial }
      proposed = nil
      editPoint = .append
      issueCamera = nil
      issueIndex = nil
    } catch PlotError.shared {
      proposed = points
      reorderedPoint = reorderedFrom
    } catch {
      plotMessage = "Choose a different position. Consecutive points must be distinct."
    }
  }

  func finishStopMove(keep: Bool) {
    guard let stopMove, !savingReview, !failedSave else { return }
    savingReview = true
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave, self.stopMove != nil else { return }
      do {
        if sample {
          personal = try stopMove.applying(keep: keep, to: personal, areas: areas, board: board)
        } else {
          personal = try await queue.applyMove(stopMove, keep: keep)
        }
        self.stopMove = nil
        editPoint = .append
        issueCamera = nil
        issueIndex = nil
        plotMessage = nil
        refreshRoute()
      } catch let error as StopError {
        plotMessage = error.reason
      } catch PlotError.stale {
        self.stopMove = nil
        plotMessage = "Passage or evidence changed. Choose the point again."
        if !sample { await refresh() }
      } catch {
        plotMessage = "Couldn’t save this edit. Previous passage kept."
      }
    }
  }

  func place(_ p: Point) {
    var points = personal.path
    switch editPoint {
    case .append: points.append(p)
    case .move(let i):
      guard points.indices.contains(i) else { return }
      points[i] = p
    case .insert(let i):
      guard points.indices.contains(i) else { return }
      points.insert(p, at: i)
    }
    revise(points)
  }
}

extension ChartModel {
  var previewLeg: Geodesic? { overlay.preview.first }
  var overlay: PlotOverlay {
    if selection.editing || exploring || library || tide != nil { return PlotOverlay() }
    if comparingBays, let bays { return bays.overlay }
    if tool == .measure {
      return PlotOverlay(
        points: ruler.points, measuring: true, rulerLeg: ruler.selected,
        foot: ruler.project(snapshot.center)?.point)
    }
    guard tool == .passage else { return PlotOverlay() }
    if let departures {
      let line = crossing.check(departures.current)
      let route = departures.current?.version ?? departures.version
      let other =
        crossing == .out
        ? (departures.atLimit ? departures.current?.limit : departures.current?.back)
        : departures.current?.out
      return PlotOverlay(
        points: crossing == .out ? route.out : route.back,
        issues: (line?.issues ?? []) + (other?.issues ?? []), focus: stretch,
        companion: other?.path ?? [], pair: stretch == nil ? departures.pair : nil)
    }
    if suggestion != nil, let displayed {
      return PlotOverlay(
        points: displayed.active.path, issues: displayed.active.issues, focus: issueIndex)
    }
    let points = personal.path
    var adjacent: [Point] = []
    switch editPoint {
    case .append:
      if personal.direction != .out || personal.current?.stop == nil {
        adjacent = Array(points.suffix(1))
      }
    case .move(let i):
      adjacent = [i - 1, i + 1].compactMap { points.indices.contains($0) ? points[$0] : nil }
    case .insert(let i):
      adjacent = [i - 1, i].compactMap { points.indices.contains($0) ? points[$0] : nil }
    }
    return PlotOverlay(
      points: points, issues: result?.active.issues ?? [], focus: issueIndex,
      preview: stopPanel == nil && issueIndex == nil && failure == nil && !searching
        ? adjacent.compactMap { Geodesic($0, snapshot.center) } : [])
  }

  func refreshRoute(returningTo estimate: LegIssue? = nil) {
    cancelSearch(announce: false)
    checkTask?.cancel()
    checkEpoch += 1
    let epoch = checkEpoch
    let previous = result
    result = nil
    guard personal.current != nil else {
      issueIndex = nil
      return
    }
    let local = personal
    let saved = areas
    let reports = board
    let worker = Task.detached(priority: .userInitiated) {
      try PassageResult(local, areas: saved, board: reports)
    }
    checkTask = worker
    Task {
      do {
        let next = try await worker.value
        guard epoch == checkEpoch else { return }
        if previous?.active.issues != next.active.issues { issueIndex = nil }
        result = next
        if let estimate, let index = next.active.issues.firstIndex(of: estimate) {
          issueCamera = (WarningFocus(snapshot), strip.position)
          issueIndex = index
        }
      } catch {
        if epoch == checkEpoch { plotMessage = "Checks unavailable. Reopen this passage." }
      }
    }
  }

  func acknowledge(_ index: Int) {
    guard let result, suggestion == nil, departures == nil, !savingReview, !failedSave else {
      return
    }
    savingReview = true
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave else { return }
      do {
        if sample {
          let fresh = try PassageResult(personal, areas: areas, board: board)
          try personal.acknowledge(result, index: index, current: fresh)
        } else {
          personal = try await queue.acknowledge(result, index: index)
        }
        plotMessage = nil
        UIAccessibility.post(notification: .announcement, argument: "Estimate acknowledged")
      } catch {
        plotMessage = "Decision not saved · Recheck this estimate"
        if !sample { await refresh() }
      }
      refreshRoute()
    }
  }

  func approve() {
    guard let result, !savingReview, !failedSave else { return }
    savingReview = true
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave else { return }
      do {
        if sample {
          personal = try result.approved(personal, areas: areas, board: board)
        } else {
          personal = try await queue.approvePassage(result)
        }
        plotMessage = nil
        UIAccessibility.post(
          notification: .announcement, argument: "Route reviewed · " + personal.direction.rawValue)
      } catch PlotError.stale {
        plotMessage = "Passage or evidence changed. Check the latest details."
      } catch { plotMessage = "Review not saved. Draft kept. Try again." }
      if !sample { await refresh() }
      refreshRoute()
    }
  }

  func walk(_ i: Int, _ projection: ChartProjection) {
    guard let result = displayed else { return }
    let level = strip.position
    let height =
      (projection.height + 108) / level.chartFraction * StripPosition.inspection.chartFraction - 108
    let view = ChartProjection(
      center: snapshot.center, span: snapshot.span, width: projection.width, height: height)
    guard let framed = result.frame(i, in: view) else { return }
    if issueCamera == nil {
      issueCamera = (WarningFocus(snapshot), level)
      focusReturn = issueListOpen ? i : -1
    }
    issueIndex = i
    _ = strip.show(.inspection)
    generation += 1
    snapshot.center = framed.center
    snapshot.span = framed.span
    snapshot.selectedID = nil
    let issue = result.active.issues[i]
    UIAccessibility.post(
      notification: .announcement, argument: "Leg \(issue.leg) · " + issue.spoken)
  }

  func leaveIssue() {
    guard let (focus, level) = issueCamera else { return }
    generation += 1
    if let issueIndex, let line = displayed?.active, line.issues.indices.contains(issueIndex),
      line.issues[issueIndex].isEstimate
    {
      _ = strip.show(.inspection)
    } else {
      focus.restore(&snapshot)
      _ = strip.show(level)
    }
    issueIndex = nil
    issueCamera = nil
    if focusReturn == nil {
      UIAccessibility.post(notification: .announcement, argument: "Passage overview")
    }
  }
}

extension ChartModel {
  func cancelSearch(announce: Bool = true) {
    searchID = UUID()
    searchTask?.cancel()
    searchTask = nil
    if suggestion != nil { leaveIssue() }
    if announce, let origin = repairOrigin {
      issueIndex = origin.index
      issueCamera = origin.camera
      focusReturn = origin.focus
    }
    repairOrigin = nil
    suggestion = nil
    showingSuggestion = false
    failure = nil
    if announce { UIAccessibility.post(notification: .announcement, argument: "Passage restored") }
  }

  func suggest(_ request: SuggestionRequest, in projection: ChartProjection) {
    guard !savingReview, !failedSave else { return }
    cancelSearch(announce: false)
    if case .leg = request, let issueIndex, let issueCamera {
      repairOrigin = (issueIndex, issueCamera, focusReturn)
      self.issueIndex = nil
      self.issueCamera = nil
      focusReturn = nil
    } else {
      leaveIssue()
    }
    plotMessage = nil
    let id = searchID
    let local = personal
    let saved = areas
    let reports = board
    let worker = Task.detached(priority: .userInitiated) {
      try Suggestion(local, request, areas: saved, board: reports)
    }
    searchTask = worker
    Task {
      let outcome = await worker.result
      guard id == searchID, tool == .passage else { return }
      if !sample, case .success(let preview) = outcome {
        await personalWrite?.value
        let current = await queue.currentSuggestion(preview)
        guard id == searchID else { return }
        if !current || failedSave {
          cancelSearch(announce: false)
          plotMessage = "Passage or detail changed. Suggest again."
          await refresh()
          return
        }
      }
      searchTask = nil
      let announcement: String
      switch outcome {
      case .success(let preview):
        suggestion = preview
        showingSuggestion = true
        announcement = preview.proposal.direction.rawValue + " suggestion ready"
      case .failure(let error as SuggestionFailure):
        repairOrigin = nil
        failure = error
        let a = local.path[error.first]
        let b = local.path[error.last]
        let bounds = Bounds(a, b)
        pan(bounds.center)
        zoom(projection.fit(bounds))
        announcement = error.message
      case .failure:
        announcement = "Search incomplete. Check the points and retry."
        plotMessage = announcement
      }
      UIAccessibility.post(notification: .announcement, argument: announcement)
    }
  }

  func compare(_ suggested: Bool) {
    guard suggested != showingSuggestion, let suggestion else { return }
    leaveIssue()
    showingSuggestion = suggested
    let line =
      suggested
      ? "Suggestion" : personal.current?.hasDraft(personal.direction) == true ? "Draft" : "Selected"
    let side = suggested ? suggestion.proposal.direction : personal.direction
    UIAccessibility.post(notification: .announcement, argument: side.rawValue + " · " + line)
  }

  func useSuggestion() {
    guard let suggestion, showingSuggestion, !savingReview, !failedSave else { return }
    savingReview = true
    let ticket = searchID
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave, ticket == searchID else { return }
      do {
        if sample {
          personal = try suggestion.applying(to: personal, areas: areas, board: board)
        } else {
          personal = try await queue.use(suggestion)
        }
        let issues = suggestion.proposal.active.issues
        let estimate = issueIndex.flatMap { index in
          issues.indices.contains(index) && issues[index].isEstimate ? issues[index] : nil
        }
        editPoint = .append
        plotMessage = nil
        refreshRoute(returningTo: estimate)
        UIAccessibility.post(
          notification: .announcement, argument: personal.direction.rawValue + " draft updated")
      } catch PlotError.stale {
        cancelSearch(announce: false)
        plotMessage = "Passage or detail changed. Suggest again."
        await refresh()
      } catch {
        plotMessage = "Couldn’t save this suggestion. Previous passage kept."
      }
    }
  }
}

extension ChartModel {
  func startComparison(_ revision: PassageRevision? = nil, chooseBoat: Bool = false) {
    choosingBoat = chooseBoat
    if chooseBoat { show(.inspection) }
    plotMessage = nil
    do {
      let panel = try DeparturePanel(personal, areas: areas, board: board, revision: revision)
      crossing = panel.version.back.isEmpty ? .out : .back
      departures = panel
      restoreStretch = nil
    } catch { plotMessage = "Reopen the passage to compare departures." }
  }

  func frameStretch(_ side: Crossing, _ index: Int, _ projection: ChartProjection) {
    guard let line = side.check(departures?.current), line.issues.indices.contains(index) else {
      return
    }
    if previousCrossing == nil {
      previousCrossing = (WarningFocus(snapshot), strip.position, crossing)
      restoreStretch = index
    }
    crossing = side
    stretch = index
    let issue = line.issues[index]
    generation += 1
    let bounds = line.bounds(for: index)
    snapshot.center = bounds.center
    snapshot.span = projection.fit(bounds)
    snapshot.selectedID = nil
    UIAccessibility.post(
      notification: .announcement, argument: side.rawValue + " · " + issue.spoken)
  }

  func leaveStretch() {
    guard let (focus, level, side) = previousCrossing else { return }
    generation += 1
    let line = crossing.check(departures?.current)
    let keep =
      stretch.map { index in
        line?.issues.indices.contains(index) == true && line?.issues[index].isEstimate == true
      } ?? false
    if !keep {
      focus.restore(&snapshot)
      _ = strip.show(level)
      crossing = side
    }
    previousCrossing = nil
    stretch = nil
  }

  func endComparison() {
    leaveStretch()
    comparisonOffer = nil
    saveMessage = nil
    departures?.close()
    departures = nil
    plotMessage = nil
  }

  func applyDeparture(_ preview: DeparturePreview) {
    guard !savingReview, !failedSave else { return }
    savingReview = true
    Task {
      defer { savingReview = false }
      await personalWrite?.value
      guard !failedSave else { return }
      do {
        let estimate = stretch.flatMap { index -> LegIssue? in
          guard crossing != .limit, let line = crossing.check(preview),
            line.issues.indices.contains(index),
            line.issues[index].isEstimate
          else { return nil }
          return line.issues[index]
        }
        let side: Course = crossing == .out ? .out : .home
        guard let displayed = departures?.current, displayed.version == preview.version,
          displayed.timing == preview.timing
        else { throw PlotError.stale }
        let focus = estimate == nil ? nil : side
        if sample {
          personal = try preview.applying(
            to: personal, areas: areas, board: board, landmark: departures?.landmark, focus: focus)
        } else {
          personal = try await queue.use(preview, landmark: departures?.landmark, focus: focus)
        }
        endComparison()
        enter(.passage)
        refreshRoute(returningTo: estimate)
        UIAccessibility.post(
          notification: .announcement, argument: "Draft updated · Selection unchanged")
      } catch {
        plotMessage = "Couldn’t save. Previous trip kept. Check coverage and retry."
        if !sample { await refresh() }
        departures?.reload(areas, board: board)
      }
    }
  }
}

extension ChartModel {
  func commitBoat(from original: BoatProfile?, to update: BoatProfile?) async throws {
    guard libraryReady, !savingReview else { throw PlotError.stale }
    savingReview = true
    defer { savingReview = false }
    await personalWrite?.value
    guard !failedSave else { throw CoastError.storage }
    if sample {
      try personal.changeBoat(from: original, to: update)
    } else {
      personal = try await queue.changeBoat(from: original, to: update)
    }
  }
}

extension ChartModel {
  var showingStops: Bool {
    bays == nil && stopPanel != nil && !selection.editing && !library && !expanded && overlap == nil
      && inspection == nil && tide == nil
  }

  func stopScene(_ projection: ChartProjection) -> StopScene {
    StopScene(
      finder.symbols, projection: projection, hidePrivate: hidden.contains(.personal),
      searching: showingStops)
  }

  func listing(_ id: String) -> Stop? {
    finder.index?.stops.first { $0.id == id || $0.listingIDs.contains(id) }
  }

  func stopOverlap(_ point: Point, projection: ChartProjection, bulletin: ChartBulletin) {
    let ids = stopScene(projection).members(at: point)
    let box = projection.hitBox(at: point)
    let marks = snapshot.matches(point, tolerance: projection.span * 22 / projection.width)
    if ids.count == 1, let stop = listing(ids[0]), bulletin.matches(box).isEmpty,
      marks.allSatisfy({ stop.listingIDs.contains($0.id) })
    {
      inspectStop(stop)
    } else {
      overlap = box
      overlapStops = ids
      warningScope = bulletin.areaIDs
      show(.list)
    }
  }

  // Stop transitions announce their page, even when the sheet height stays put.
  func stopHeight(_ level: StripPosition) { _ = strip.show(level) }

  func inspectStop(_ stop: Stop) {
    leaveBulletin()
    library = false
    let panel = stopPanel ?? StopPanel()
    if panel.fromResults {
      panel.listLevel = strip.position
      panel.returnOffset = panel.listOffset
      panel.returnCount = finder.hits.count
    }
    panel.selected = stop
    panel.page = .detail
    panel.message = nil
    panel.confirmation = nil
    stopPanel = panel
    edit { chart, state in
      state = ChartSelection()
      chart.selectedID = stop.id
      chart.center = stop.point
      chart.span = min(chart.span, stop.reference ? 0.4 : 0.04)
    }
    stopHeight(.inspection)
  }

  func openSearch(_ projection: ChartProjection) {
    let panel = StopPanel()
    panel.origin = strip.position
    panel.fromResults = true
    finder.query = ""
    finder.capture(projection)
    stopPanel = panel
    stopHeight(.list)
  }

  func savePrivate(
    _ panel: StopPanel, delete: Bool = false, waypoint: Bool = false, remember: Bool = false
  ) {
    guard libraryReady, !panel.saving else { return }
    var next = personal
    do {
      if waypoint, let point = panel.target {
        try next.mark(name: panel.title, position: point)
      } else if let gem = panel.gem {
        if delete { next.deleteGem(gem.id) } else { try next.saveGem(gem) }
      } else {
        return
      }
    } catch {
      panel.message = "Check the name and coordinates."
      return
    }
    panel.saving = true
    Task {
      defer { panel.saving = false }
      await personalWrite?.value
      do {
        if !sample { try await queue.savePersonal(next) }
        personal = next
        failedSave = false
        if waypoint {
          panel.message = "Waypoint saved."
        } else {
          edit { chart, _ in chart.validateGemSelection(next.gems) }
          finder.replace(snapshot, gems: next.gems)
          if remember {
            panel.message = "Remembered with gem. Confirm again before each use."
          } else {
            panel.message = delete ? "Gem deleted." : "Gem saved."
            panel.page = panel.selected?.feature == nil ? .results : .detail
            if panel.page == .results { panel.selected = nil }
            if panel.page == .results, !panel.fromResults { stopPanel = nil }
          }
        }
      } catch { panel.message = "Couldn’t save. Your last saved records are unchanged." }
    }
  }

  func commitStop(_ panel: StopPanel, edit: StopEdit, shared: SharedChange? = nil) {
    guard libraryReady, !panel.saving, let confirmation = panel.confirmation else { return }
    panel.saving = true
    Task {
      defer { panel.saving = false }
      await personalWrite?.value
      guard !failedSave else {
        panel.message = "Retry the previous save before changing the passage."
        return
      }
      do {
        let next: Personal
        if sample {
          next = try confirmation.applying(
            edit, shared: shared, to: personal, areas: areas, board: board)
        } else {
          next = try await queue.applyStop(confirmation, edit: edit, shared: shared)
        }
        personal = next
        failedSave = false
        stopPanel = nil
        pan(confirmation.stop.water)
        enter(.passage)
        refreshRoute()
      } catch PlotError.shared {
        panel.pending = edit
        panel.page = .shared
      } catch PlotError.stale {
        panel.page = .aim
        panel.aim(confirmation.stop.water)
        panel.confirmation = nil
        panel.message = "Passage or chart changed. Check and confirm the boat point again."
      } catch PlotError.invalid {
        panel.message = "Use a name and distinct consecutive points."
      } catch let error as StopError {
        panel.page = .aim
        panel.aim(confirmation.stop.water)
        panel.confirmation = nil
        panel.message = error.reason
      } catch {
        panel.message = "Couldn’t save. Passage unchanged."
      }
    }
  }
}

extension ChartModel {
  func compareStops(_ projection: ChartProjection, opening: Stop? = nil) {
    guard bays == nil, libraryReady else { return }
    let panel = BayPanel(
      book: personal, chart: snapshot, areas: areas, board: board,
      scope: BayScope(bounds: projection.footprint, opening: opening?.id))
    bays = BayViewState(
      panel: panel, origin: (snapshot.center, snapshot.span, strip.position), area: openArea)
    stopHeight(.list)
    UIAccessibility.post(notification: .announcement, argument: "Compare stops")
  }

  func reloadBays() {
    guard let bays, !bays.saving else { return }
    bays.panel.reload(book: personal, chart: snapshot, areas: areas, board: board)
  }

  func leaveBays() {
    guard let state = bays, !state.saving else { return }
    let camera = state.previous ?? state.origin
    pan(camera.center)
    zoom(camera.span)
    stopHeight(camera.level)
    if let id = state.preview {
      state.previous = nil
      state.setupOpen = state.priorSetup
      state.preview = nil
      state.reference = false
      state.issue = nil
      state.side = .out
      state.aiming = false
      state.message = nil
      if id == state.panel.picked?.id {
        state.restore = id
      } else if state.panel.group(id) == .outside {
        state.message = "Route exceeds the maximum. Adjust the outward limit to see it again."
      } else if !state.panel.hits.contains(where: { $0.id == id }) {
        state.message = "Stop removed from this list · Check area and filters"
      } else {
        state.restore = id
      }
      UIAccessibility.post(
        notification: .announcement, argument: state.message ?? "Back to comparison")
    } else {
      state.panel.close()
      bays = nil
      UIAccessibility.post(notification: .announcement, argument: "Previous chart restored")
    }
  }

  func commitBay(_ state: BayViewState, name: String?, allowMissing: Bool, ticket: UUID) {
    guard !state.saving, let id = state.preview, let offer = try? state.panel.offer(id) else {
      state.message = "Wait for the current checks and review the route again."
      return
    }
    state.saving = true
    Task {
      defer { state.saving = false }
      await personalWrite?.value
      guard !failedSave, bays === state, ticket == state.panel.generation else {
        state.message = "Check unsaved edits and review this route again."
        return
      }
      do {
        if sample {
          let book = personal
          let charts = areas
          let notices = board
          personal = try await Task.detached {
            try offer.applying(
              to: book, name: name, allowMissing: allowMissing, areas: charts, board: notices)
          }.value
        } else {
          personal = try await queue.useBay(offer, name: name, allowMissing: allowMissing)
        }
        state.panel.close()
        bays = nil
        stopPanel = nil
        enter(.passage)
        refreshRoute()
      } catch {
        state.message =
          "Draft unchanged · Check the passage, water point and latest evidence before confirming again."
        state.panel.reload(book: personal, chart: snapshot, areas: areas, board: board)
      }
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
  // Runs in a dedicated simulator container. Return only totals for these public rectangles.
  private enum SimulatorProfile {
    static func bytes(_ root: URL) -> Int {
      guard
        let files = FileManager.default.enumerator(
          at: root, includingPropertiesForKeys: [.fileSizeKey])
      else { return 0 }
      var total = 0
      for case let file as URL in files {
        total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
      }
      return total
    }

    static func run(_ name: String) async {
      let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let directory = root.appendingPathComponent(name)
      let cold = ProcessInfo.processInfo.environment["ANDIAMO_DENY_NETWORK"] == "1"
      let queue = Downloads(
        directory: directory, warningsEnabled: true, tidesEnabled: true,
        seabedEnabled: true, forecastsEnabled: true)
      let dense = name == "Liguria"
      let point = dense ? Point(8.95, 44.3) : Point(22, 32.85)
      let dy = 1.0 / 3
      let dx = dy / cos(point.lat * .pi / 180)
      let bounds = Bounds(
        Point(point.lon - dx, point.lat - dy), Point(point.lon + dx, point.lat + dy))
      let start = Date()
      let sampler = Task.detached(priority: .utility) {
        var peak = 0
        repeat {
          peak = max(peak, bytes(directory))
          try? await Task.sleep(for: .milliseconds(100))
        } while !Task.isCancelled
        return peak
      }
      var report = ["complete": 0, "bundleBytes": bytes(Bundle.main.bundleURL)]
      do {
        if cold {
          guard await TransportAudit.probe() else { throw CoastError.invalid }
        }
        try await queue.open()
        if !cold {
          guard await queue.areas.isEmpty else { throw CoastError.invalid }
          try await queue.enqueue(bounds, window: RequestWindow(start))
          try await queue.wait()
          report["elapsedMS"] = Int(Date().timeIntervalSince(start) * 1000)
          report["overruns"] = await queue.jobs.filter { $0.state == .approval }.count
        }
        guard let area = await queue.areas.first, area.chart.area == bounds else {
          throw CoastError.unsupported
        }
        report["holes"] = area.chart.holes.count
        report["forecastSeries"] = area.forecasts.count
        report["forecastNotes"] = area.forecastNotes.count
        report["features"] = area.chart.features.count
        report["warningChecks"] = await queue.warnings().summary([area.id]).checks.count
        report["tideRequests"] = await queue.tides()[area.id]?.requests ?? 0
        report["gridRequests"] = await queue.seabed()[area.id]?.requests ?? 0
        let outing = PublicOuting.coast(dense: dense)
        let journal = TripJournal(directory: directory)
        let board = await queue.warnings()
        if cold {
          let camera = try await queue.view()
          let restored = await queue.chart(camera)
          guard let selected = restored.selected, selected.id == camera.selectedID else {
            throw CoastError.invalid
          }
          report["restoredSelection"] = 1
          let trip = try outing.home(await queue.personal, area, board, journal)
          if dense {
            let repeatJournal = try PublicOuting.repeatJournal(in: directory, cold: true)
            let repeated = try outing.home(
              await queue.personal, area, board, repeatJournal, divert: true)
            report["divertedSections"] = repeated.sections.count
            report["divertedStops"] = repeated.stops.count
          } else {
            report["route20NMMS"] = try PublicOuting(
              center: Point(22, 33.04), scale: 0.07, boat: false
            ).timedRoute(area, board: board)
          }
          report["injectedHazardEvents"] = trip.alarmEvents.filter { $0.category == .hazard }.count
          report["sections"] = trip.sections.count
          report["stops"] = trip.stops.count
          report["gaps"] = trip.gaps.count
          guard TransportAudit.shared.counts.responses == 0 else { throw CoastError.invalid }
        } else {
          var chart = area.chart
          guard
            let feature = chart.features.first(where: {
              $0.kind == "coastline" && $0.id.hasPrefix("osm/") && bounds.contains($0.position)
            })
          else {
            throw CoastError.unsupported
          }
          chart.selectedID = feature.id
          chart.center = feature.position
          chart.span = 0.015
          try await queue.saveView(chart)
          let book = try outing.plan(area, board: board)
          try await queue.savePersonal(book)
          _ = try outing.outbound(book, area, board, journal, free: !dense)
          if dense {
            let repeatJournal = try PublicOuting.repeatJournal(in: directory, cold: false)
            _ = try outing.outbound(book, area, board, repeatJournal, free: true, pauseAtTurn: true)
          }
        }
        report["complete"] = 1
      } catch {
        report["failed"] = 1
      }
      sampler.cancel()
      report["sampledPeakBytes"] = await sampler.value
      let counts = TransportAudit.shared.counts
      report["requests"] = counts.ranges + counts.feeds
      report["responses"] = counts.responses
      report["responseBytes"] = counts.bytes
      var usage = rusage()
      if getrusage(RUSAGE_SELF, &usage) == 0 { report["peakRSS"] = Int(usage.ru_maxrss) }
      let file = root.appendingPathComponent(name + (cold ? "-cold" : "") + ".json")
      try? JSONEncoder().encode(report).write(to: file, options: .atomic)
    }
  }
#endif
