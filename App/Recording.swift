import AudioToolbox
import Coast
import CoreLocation
import SwiftUI

@MainActor @Observable
final class Recording: NSObject, @preconcurrency CLLocationManagerDelegate {
  private(set) var view = TripView()
  var selection: JoinSelection?
  var replan: ReplanSelection?
  private(set) var inspectedAlarm: String?
  private(set) var inspectedEnd: Date?
  private(set) var inspectedLeg: Int?
  private(set) var inspectingReturn = false
  func inspect(_ alarm: TripAlarm) {
    inspectedAlarm = alarm.id
    inspectedEnd = alarm.end
    inspectedLeg = alarm.leg
    inspectingReturn = alarm.returning
    alarmFrame = nil
  }
  var alarmFrame: Bounds?
  func closeAlarm() {
    inspectedAlarm = nil
    inspectedEnd = nil
    inspectedLeg = nil
    inspectingReturn = false
    alarmFrame = nil
  }
  var orientation = BoatOrientation()
  var boatDraft = [Point]()
  var stayNM: Double?
  private(set) var staySamples: StaySamples?
  private(set) var sampling = false
  func crossingPoint(_ center: Point) -> Point? {
    guard let samples = staySamples, samples.now == view.now else { return nil }
    return samples.leave.samples[samples.index(near: center, selectedNM: stayNM)].point
  }
  private var sampleTask: Task<Void, Never>?
  private var sampleGeneration = UUID()

  private func sampleReturn(_ next: TripView) {
    sampleTask?.cancel()
    sampling = false
    let token = UUID()
    sampleGeneration = token
    if view.stay?.path != next.stay?.path {
      stayNM = nil
      staySamples = nil
    }
    guard visible, let stay = next.stay, let clock = stay.clock,
      stay.timing.knots != nil, let model
    else {
      staySamples = nil
      return
    }
    let areas = model.areas
    sampling = true
    staySamples = nil
    let selected = stayNM
    let work = Task.detached(priority: .userInitiated) {
      try StaySamples(
        path: stay.path, timing: stay.timing, now: next.now, areas: areas,
        limit: clock.limit?.departure, saved: stay.original,
        boat: stay.original?.boat ?? TripBoat(), selectedNM: selected)
    }
    sampleTask = Task { [weak self] in
      let result = await withTaskCancellationHandler(
        operation: { try? await work.value }, onCancel: { work.cancel() })
      guard let self, self.sampleGeneration == token, !Task.isCancelled else { return }
      self.staySamples = result
      self.sampling = false
    }
  }
  var omitted = [Point]()
  private var heading: PhoneHeading?
  var phoneHeading: PhoneHeading? {
    guard visible, view.active != nil, let heading, heading.fresh(at: Date()) else { return nil }
    return heading
  }

  func toggleNorth() {
    guard let trip = view.active else { return }
    orientation.manualNorth.toggle()
    orientation.recenter()
    UserDefaults.standard.set(
      orientation.manualNorth ? trip.id.uuidString : nil, forKey: "northUpTrip")
  }

  private func stopSensors() {
    updates?.stopUpdatingHeading()
    updates?.stopUpdatingLocation()
    updates = nil
    heading = nil
  }
  private(set) var ready = false
  private(set) var queued = Set<UUID>()
  private(set) var activation = UUID()
  var reviewFailed = false
  var showingIncident: Bool { view.mobExpanded || (reviewFailed && !view.unsavedMOB.isEmpty) }
  var selected: UUID?

  #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored var feedbackStart: CFTimeInterval?
    @ObservationIgnored var fixStart: CFTimeInterval?

    func loadFix() {
      guard ready, view.active != nil, let previous = view.live, fixStart == nil else { return }
      let fix = TripFix(point: PublicOuting.loadPoint, time: Date(), error: 3)
      guard fix.reliable(at: fix.time, precise: true, after: previous) else { return }
      fixStart = CACurrentMediaTime()
      send(.fix(view.ticket, fix))
    }
  #endif

  func markIncident() {
    #if DEBUG && targetEnvironment(simulator)
      if model?.incidentLoad != nil { feedbackStart = CACurrentMediaTime() }
    #endif
    let now = Date()
    let id = UUID()
    queued.insert(id)
    activation = id
    stream.continuation.yield((.mob(id, TimeZone.current.identifier), now))
    // Avoid invalidating the entire chart on every mark to dismiss a rare review.
    if model?.pendingRemoval != nil { model?.clearReview() }
    if model?.comparisonOffer != nil { model?.comparisonOffer = nil }
    // Yield alone can run again in the same frame, before the pending mark renders.
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(40))
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
  }

  func collapse() {
    reviewFailed = false
    send(.collapseMOB)
  }

  var shown: FreeTrip? { view.history.first { $0.id == selected } ?? view.active }
  private weak var model: ChartModel?
  private let permission = CLLocationManager()
  private var updates: CLLocationManager?
  private var ticket = 0
  private var visible = true
  private var prompting = false
  private var originalSleep: Bool?
  private let stream = AsyncStream<(TripInput, Date)>.makeStream()
  private let pendingKey = "pendingFreeTrip"
  var pressure: Bool {
    let system = ProcessInfo.processInfo
    return system.isLowPowerModeEnabled
      || system.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
  }
  var access: TripAccess {
    switch permission.authorizationStatus {
    case .notDetermined: .unknown
    case .authorizedAlways, .authorizedWhenInUse:
      permission.accuracyAuthorization == .fullAccuracy ? .precise : .reduced
    default: .denied
    }
  }

  func open(_ chart: ChartModel, directory: URL) {
    guard model == nil else { return }
    model = chart
    let events = stream.stream
    let width = UserDefaults.standard.double(forKey: "defaultDeviationNM")
    let muted = UserDefaults.standard.bool(forKey: "muteDeviation")
    let mutedClasses = Set(
      AlarmClass.allCases.filter {
        UserDefaults.standard.bool(forKey: "mute." + $0.rawValue) && $0 != .deviation
      })
    let pending = UserDefaults.standard.bool(forKey: pendingKey)
    Task.detached { [weak self] in
      let coordinator = FreeTripCoordinator(
        storage: TripJournal(directory: directory), pendingStart: pending,
        defaultDeviationNM: width, deviationMuted: muted, muted: mutedClasses)
      for await (input, time) in events {
        let snapshot = coordinator.send(input, at: time)
        guard let self else { break }
        if case .mob(let id, _) = input { await self.acknowledge(id) }
        await self.publish(snapshot)
      }
    }
    if visible { send(.foreground(access)) }
    permission.delegate = self
  }

  private func acknowledge(_ id: UUID) { queued.remove(id) }

  func send(_ action: TripInput) {
    if model?.sample != true, case .muteAlarm(let category, let muted) = action {
      UserDefaults.standard.set(
        muted, forKey: category == .deviation ? "muteDeviation" : "mute." + category.rawValue)
    }
    stream.continuation.yield((action, Date()))
  }

  func phase(_ phase: ScenePhase) {
    #if DEBUG
      // Each exercise initializes its own foreground and authorization. Do not
      // replay SwiftUI's initial inactive phase against an already moving boat.
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("--guided") || arguments.contains("--mob") {
        guard ready else { return }
        if phase == .active {
          visible = true
          send(.foreground(.precise))
          return
        }
      }
    #endif
    if phase == .active {
      visible = true
      prompting = false
      send(.foreground(access))
    } else if phase == .inactive && prompting {
      visible = false
    } else {
      visible = false
      stopSensors()
      awake(false)
      send(.suspend)
    }
  }

  private func awake(_ on: Bool) {
    let app = UIApplication.shared
    if on {
      if originalSleep == nil { originalSleep = app.isIdleTimerDisabled }
      app.isIdleTimerDisabled = true
    } else if let originalSleep {
      app.isIdleTimerDisabled = originalSleep
      self.originalSleep = nil
    }
  }

  private func publish(_ next: TripView) {
    let first = !ready
    ready = true
    let changed = view.selectedMOB?.id != next.selectedMOB?.id
    let opening = !view.mobExpanded && next.mobExpanded
    if next.unsavedMOB.count > view.unsavedMOB.count { reviewFailed = true }
    if next.unsavedMOB.isEmpty { reviewFailed = false }
    if view.active?.id != next.active?.id {
      closeAlarm()
      orientation = BoatOrientation()
      if let id = next.active?.id {
        orientation.manualNorth =
          UserDefaults.standard.string(forKey: "northUpTrip") == id.uuidString
      } else {
        UserDefaults.standard.removeObject(forKey: "northUpTrip")
      }
    }
    if next.active != nil { orientation.observe(next.currentBoat) }
    if view.active?.sections.count != next.active?.sections.count
      || (view.active?.guidance != nil && next.active?.guidance == nil)
    {
      replan?.task?.cancel()
      replan = nil
      selection?.task?.cancel()
      selection = nil
      if model?.bays?.anchor != nil {
        model?.bays?.panel.close()
        model?.bays = nil
      }
      boatDraft = []
      omitted = []
      if next.active?.guidance != nil && model?.sample != true {
        orientation.recenter()
        model?.enter(.chart)
      }
    }
    if view.offer?.id != next.offer?.id && next.offer != nil { model?.show(.inspection) }
    sampleReturn(next)
    view = next
    if let focused { inspectedEnd = focused.end }
    if !next.mobExpanded {
      model?.incidentCamera = nil
    } else if changed || opening {
      model?.frameIncident()
    }
    if model?.sample == true {
      if let text = next.mobAnnouncement {
        UIAccessibility.post(notification: .announcement, argument: text)
      }
      return
    }
    if next.status == .waiting || next.neverStarted {
      if !UserDefaults.standard.bool(forKey: pendingKey) {
        UserDefaults.standard.set(true, forKey: pendingKey)
      }
    } else if UserDefaults.standard.bool(forKey: pendingKey) {
      UserDefaults.standard.removeObject(forKey: pendingKey)
    }
    if let completed = next.completed {
      selected = completed
      if let trip = next.history.first {
        model?.frameTrip(
          trip.chartBounds.center,
          span: ChartProjection(center: trip.home.point, span: 1, width: 400, height: 220).fit(
            trip.chartBounds))
      }
    }
    if !next.history.contains(where: { $0.id == selected }) { selected = nil }
    awake(visible && next.keepAwake)
    if !next.listening || ticket != next.ticket || !visible {
      stopSensors()
    }
    guard visible else { return }
    if next.checkArea { model?.beforeFreeTrip() }
    if next.prompt {
      prompting = true
      permission.requestWhenInUseAuthorization()
    }
    if next.listening && updates == nil && access == .precise {
      ticket = next.ticket
      let source = CLLocationManager()
      updates = source
      source.delegate = self
      source.desiredAccuracy = kCLLocationAccuracyBest
      source.pausesLocationUpdatesAutomatically = false
      source.startUpdatingLocation()
    }
    if next.active != nil, CLLocationManager.headingAvailable() {
      updates?.startUpdatingHeading()
    } else {
      updates?.stopUpdatingHeading()
      heading = nil
    }
    if let center = next.center ?? (first ? next.active?.last.point : nil) {
      model?.frameTrip(center)
    }
    if let text = next.mobAnnouncement {
      UIAccessibility.post(notification: .announcement, argument: text)
    } else if opening, let mark = next.selectedMOB {
      UIAccessibility.post(
        notification: .announcement,
        argument: "MOB \(mark.number), \(mark.quality), \(next.openMarks.count) open")
    } else if let cue = next.alarmCue, queued.isEmpty, !showingIncident {
      UIAccessibility.post(
        notification: .announcement, argument: cue)
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      AudioServicesPlaySystemSound(1007)
    } else if let text = next.announcement, !next.mobExpanded,
      next.status != .idle || next.completed != nil || next.neverStarted || next.message != nil
    {
      UIAccessibility.post(notification: .announcement, argument: text)
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard manager === permission else { return }
    if access != .precise { stopSensors() }
    send(.permission(access))
    if access == .denied {
      Task {
        let enabled = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        if !enabled && access == .denied { send(.permission(.disabled)) }
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateHeading reading: CLHeading) {
    guard visible, manager === updates, access == .precise, view.active != nil,
      heading.map({ reading.timestamp > $0.time }) ?? true
    else { return }
    heading = PhoneHeading(
      trueDegrees: reading.trueHeading, magnetic: reading.magneticHeading,
      accuracy: reading.headingAccuracy, time: reading.timestamp)
  }

  func locationManager(
    _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
  ) {
    guard visible, manager === updates else { return }
    guard access == .precise else {
      send(.permission(access))
      return
    }
    for fix in locations {
      send(
        .fix(
          ticket,
          TripFix(
            point: Point(fix.coordinate.longitude, fix.coordinate.latitude), time: fix.timestamp,
            error: fix.horizontalAccuracy, speedKnots: fix.speed * 3600 / 1852,
            speedAccuracy: fix.speedAccuracy, courseTrue: fix.course,
            courseAccuracy: fix.courseAccuracy)))
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if manager === updates, (error as? CLError)?.code == .denied {
      send(.permission(access == .precise ? .disabled : access))
    }
  }
}

private func duration(_ seconds: Double) -> String {
  let value = Int(seconds)
  return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
}

extension FreeTrip {
  fileprivate func stamp(_ date: Date, dated: Bool = false) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = TimeZone(identifier: zone) ?? .gmt
    formatter.dateFormat = dated ? "dd MMM yyyy HH:mm:ss" : "HH:mm:ss"
    return formatter.string(from: date)
  }
}

struct TripStrip: View {
  let model: ChartModel
  let recorder: Recording
  let colors: ChartColors
  let projection: ChartProjection
  @Environment(\.dynamicTypeSize) private var size
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  private var layout: AnyLayout {
    size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: TripControl.spacing))
      : AnyLayout(HStackLayout(spacing: TripControl.spacing))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let message = state.message {
        Text(message).bold()
        if state.needsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
          Link("Open Settings", destination: url).frame(minHeight: 44)
        }
      }
      if let trip = recorder.shown, trip.end != nil {
        Label("Saved trip", systemImage: "flag.checkered").font(.title3.bold())
        Text(trip.stamp(trip.start, dated: true) + " · " + trip.zone)
        totals(trip, at: trip.end ?? state.now)
        details(trip)
        if state.confirmation == .delete(trip.id) {
          Text("Permanently delete this trip, its track, stops and MOB history?").bold()
          confirmation("Delete trip")
        } else {
          Button("Close trip") { recorder.selected = nil }
          Button("Delete trip", role: .destructive) { recorder.send(.proposeDelete(trip.id)) }
            .buttonStyle(critical)
        }
      } else if let trip = state.active {
        underway(trip)
        AlarmChoices(recorder: recorder)
      } else {
        opening
        AlarmChoices(recorder: recorder)
      }
    }
    .font(.body.monospacedDigit())
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("trip-strip")
    .onAppear { recorder.send(.check(recorder.selected == nil)) }
    .onDisappear { recorder.send(.check(false)) }
    .onChange(of: recorder.selected) { _, value in recorder.send(.check(value == nil)) }
    .onChange(of: state.turnQuestion) { _, show in
      if show, model.atHelm, recorder.inspectedAlarm == nil, recorder.orientation.panned == nil,
        recorder.selection == nil,
        let section = state.active?.guidance
      {
        model.frameTurn(section, projection)
      }
    }
  }

  @ViewBuilder private var opening: some View {
    switch state.status {
    case .unavailable:
      Label("History unavailable", systemImage: state.status.symbol)
      Button("Retry") { recorder.send(.retry) }.buttonStyle(critical)
    case .waiting, .locating:
      Label(state.status.rawValue, systemImage: state.status.symbol).font(.title3.bold())
      Text(
        state.status == .waiting
          ? "Home and recording begin together on the first reliable fix."
          : "Looking for a reliable position. Keep the sky in view.")
      Button("Cancel") { recorder.send(.cancel) }.buttonStyle(critical)
    default:
      if state.neverStarted { Text("Recording never began. Home wasn’t saved.").bold() }
      Button {
        model.enter(.chart)
        recorder.send(.start(recorder.access))
      } label: {
        Label(state.neverStarted ? "Start again" : "Start free trip", systemImage: "play.fill")
          .frame(maxWidth: .infinity)
      }.buttonStyle(critical).accessibilityIdentifier("start-free-trip")
      Text("Locking or leaving stops recording and monitoring.").font(.subheadline)
      Button("Trips") {
        model.enter(.log)
        model.show(.list)
      }
      if let live = state.live { reading(live, "Located") }
      PassageControls(model: model, colors: colors, projection: projection)
    }
  }

  private func reading(_ fix: TripFix, _ label: String) -> some View {
    let age = Int(max(0, state.now.timeIntervalSince(fix.time)))
    return Text("\(label) · \(age) s ago · ±\(Int(ceil(fix.error))) m")
      .accessibilityLabel(
        "\(label), \(age) seconds ago, uncertainty \(Int(ceil(fix.error))) metres")
  }

  @ViewBuilder private func underway(_ trip: FreeTrip) -> some View {
    let problem = state.status != .recording
    let finalLeg = trip.guidance.map { $0.leg + 2 == $0.route.path.count } == true
    let atHome = finalLeg && trip.guidance?.route.direction == .home && trip.openStop == nil
    if trip.offCourse && trip.openStop == nil {
      Label(state.deviationStatus, systemImage: "exclamationmark.triangle.fill")
        .bold().foregroundStyle(Color(colors.danger)).accessibilitySortPriority(
          ReadingPriority.alert)
    }
    if let stay = state.stay, state.confirmation == nil, !state.interrupted, state.status != .paused
    {
      StayStrip(model: model, colors: colors, projection: projection, stay: stay)
    }
    if let section = trip.guidance, atHome, state.confirmation == nil,
      state.controls.contains(.finish)
    {
      Text((section.passed ? "Passed · " : "Final target · ") + section.target).bold()
      Button("Finish and save") { recorder.send(.proposeFinish) }.buttonStyle(critical)
        .disabled(!recorder.queued.isEmpty || !state.blockingMarks.isEmpty)
    }
    if state.canConfirmArrival, state.confirmation == nil, finalLeg || trip.openStop != nil {
      Button("Confirm arrival") { recorder.send(.confirmArrival) }.buttonStyle(critical)
    }
    LiveInstruments(model: model, colors: colors)
    if state.canConfirmArrival, state.confirmation == nil, !finalLeg && trip.openStop == nil {
      Button("Confirm arrival") { recorder.send(.confirmArrival) }.buttonStyle(critical)
    }
    if state.canContinueLeg {
      Button("Continue on this leg") { recorder.send(.continueLeg) }.buttonStyle(critical)
    }
    if !state.laterAlarms.isEmpty {
      DisclosureGroup("Later and return · \(state.laterAlarms.count)") {
        ForEach(state.laterAlarms.indices, id: \.self) { index in
          let alarm = state.laterAlarms[index]
          Button(alarm.location(state.alarmLeg) + " · " + alarm.title) {
            recorder.inspect(alarm)
          }
        }
      }.frame(minHeight: 44)
    }
    if state.waitingRoute != nil {
      Button("Cancel Follow") { recorder.send(.cancelFollow) }
    } else if trip.openStop?.arrival == false && trip.guidance != nil && state.confirmation == nil {
      Button("Stop following") { recorder.send(.stopFollowing) }.buttonStyle(critical)
    } else if state.confirmation == nil && !state.interrupted && trip.openStop == nil
      && state.status != .paused
    {
      PassageControls(model: model, colors: colors, projection: projection)
    }
    layout {
      Label(state.status.rawValue, systemImage: state.status.symbol)
        .font(.headline).foregroundStyle(Color(problem ? colors.unknown : colors.track))
      Text("Saved " + trip.stamp(trip.saved)).font(.subheadline.bold())
    }.accessibilityElement(children: .combine).accessibilitySortPriority(TripControl.statusPriority)
    if let gap = trip.openGap {
      Text(gap.reason + " · Missing " + duration(state.now.timeIntervalSince(gap.start)))
    }
    if let live = state.live {
      if trip.guidance == nil && !model.presentedChart.hasDetail(at: live.point) {
        Text("Missing detail at boat").bold()
      }
      reading(live, "Live GPS")
    }
    if problem {
      reading(trip.last, "Last recorded")
    }
    if state.controls.contains(.retry) {
      Text("Changes weren’t saved. Free space, then retry.")
      Button("Retry") { recorder.send(.retry) }.buttonStyle(critical)
    } else if state.controls.contains(.resume) {
      if !state.canResume { Text("Resume needs a fresh, precise position.") }
      Button("Resume") { recorder.send(.resume(recorder.access)) }.buttonStyle(critical)
        .accessibilitySortPriority(TripControl.actionPriority).disabled(
          !state.canResume)
    }
    if trip.reminder { Text("Moving · This stop is still open.").bold() }
    if let stop = trip.openStop { Text("Stay since " + trip.stamp(stop.start)) }
    if state.confirmation == .detach {
      Text("Stop following and keep recording?").bold()
      confirmation("Stop following")
    } else if state.confirmation == .finish {
      Text("End " + trip.stamp(state.proposedEnd, dated: true)).bold()
      if state.interrupted { Text("Ends at the last recorded activity.") }
      totals(trip, at: state.proposedEnd)
      confirmation("Finish and save")
    } else {
      totals(trip, at: state.now)
      if state.controls.contains(.finish) {
        layout {
          if !state.interrupted {
            if state.controls.contains(.mark) {
              Button("Mark stop") { recorder.send(.mark) }.buttonStyle(critical)
            } else if state.controls.contains(.leave) {
              Button("Leave") { recorder.send(.leave) }.buttonStyle(critical)
            }
          }
          if !state.blockingMarks.isEmpty {
            let numbers = state.blockingMarks.map { String($0.number) }.joined(separator: ", ")
            Button("Clear MOB before Finish · " + numbers) {
              recorder.reviewFailed = true
              recorder.send(.openMOB)
            }.buttonStyle(critical)
          } else if !atHome {
            Button("Finish and save") { recorder.send(.proposeFinish) }.buttonStyle(critical)
              .disabled(!recorder.queued.isEmpty)
          }
        }.accessibilitySortPriority(TripControl.actionPriority)
      }
    }
    Toggle(
      "Allow auto-lock · Locking interrupts this trip",
      isOn: Binding(get: { trip.autoLock }, set: { recorder.send(.autoLock($0)) })
    )
    .frame(minHeight: 56).disabled(state.status == .paused)
    Button("Show boat") {
      recorder.orientation.recenter()
      model.frameTrip(state.live?.point ?? trip.last.point)
    }
    DisclosureGroup("Trip log · \(trip.stops.count) stops") { details(trip) }.frame(minHeight: 44)
    if recorder.pressure { Text("Power saving · Routine map checks deferred") }
  }

  private func confirmation(_ label: String) -> some View {
    layout {
      Button("Cancel") { recorder.send(.cancel) }.buttonStyle(critical)
      Button(label, role: label == "Delete trip" ? .destructive : nil) { recorder.send(.confirm) }
        .buttonStyle(critical)
    }
  }

  private func totals(_ trip: FreeTrip, at time: Date) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(String(format: "%.2f NM", trip.meters / 1852)).font(.title2.bold().monospacedDigit())
      Text("Elapsed " + duration(trip.elapsed(at: time)) + " · Moving " + duration(trip.moving))
      Text("Missing " + duration(trip.missing(at: time)))
    }
  }

  @ViewBuilder private func details(_ trip: FreeTrip) -> some View {
    ForEach(trip.alarmEvents.indices, id: \.self) { index in
      let event = trip.alarmEvents[index]
      let place = event.leg.map { " · Leg \($0)" } ?? ""
      let muted = event.muted ? " · Muted" : ""
      let change = event.change + place + muted
      Text(verbatim: "\(trip.stamp(event.time)) · \(event.category.rawValue) · \(change)")
    }
    ForEach(state.marks.filter { $0.owner == trip.id && $0.cleared != nil }) { mark in
      Text("MOB history · #\(mark.number)").bold()
      Text(mark.evidence)
    }
    ForEach(trip.sections.indices, id: \.self) { index in
      let section = trip.sections[index]
      Text(section.route.direction.rawValue + " · " + section.route.name).font(.headline)
      if let destination = section.route.path.last {
        Button(section.route.destination + " · " + destination.minutes) { model.pan(destination) }
      }
      Text(
        "Following since " + trip.stamp(section.route.acceptedAt ?? section.start.time) + " · "
          + section.target)
      ForEach(section.transitions.indices, id: \.self) { i in
        let turn = section.transitions[i]
        Button((turn.passed ? "Passed" : "Leg \(turn.leg+1)") + " · " + trip.stamp(turn.fix.time)) {
          model.frameTrip(turn.fix.point)
        }
      }
      if let end = section.end {
        Text("Guidance ended " + trip.stamp(end))
        if let last = section.lastPosition {
          Button("Last position · " + last.point.coordinates + " · " + trip.stamp(last.time)) {
            model.frameTrip(last.point)
          }
        }
      }
    }
    Text("Home · " + trip.home.point.coordinates)
    Text("Started " + trip.stamp(trip.start, dated: true) + " · " + trip.zone)
    if let end = trip.end {
      Text("Ended " + trip.stamp(end, dated: true))
      Text("Saved " + trip.stamp(trip.saved, dated: true))
    }
    ForEach(Array(trip.segments.enumerated()), id: \.offset) { index, segment in
      Button {
        if let point = segment.samples.first?.point {
          if model.atHelm { recorder.orientation.pan(to: point) }
          model.frameTrip(point)
        }
      } label: {
        Text(
          "Segment \(index+1) · " + trip.stamp(segment.start, dated: true) + " – "
            + trip.stamp(max(segment.start, segment.samples.last?.time ?? segment.start)))
      }
      if trip.gaps.indices.contains(index) {
        let gap = trip.gaps[index]
        Label(
          gap.reason + " · " + duration((gap.end ?? state.now).timeIntervalSince(gap.start)),
          systemImage: "location.slash")
      }
    }
    ForEach(Array(trip.stops.enumerated()), id: \.offset) { index, stop in
      let title = stop.arrival ? "Arrival" : "Stop \(index+1)"
      let start = trip.stamp(stop.start, dated: true)
      let end = stop.left.map { trip.stamp($0) } ?? (trip.end == nil ? "Here now" : "Trip end")
      Text(verbatim: "\(title) · \(start) – \(end)")
      Text(stop.fix?.point.coordinates ?? "Position unavailable")
      if trip.interrupted(stop) { Text("Stay includes a recording gap").bold() }
    }
  }
}

struct TripLibrary: View {
  let model: ChartModel
  let recorder: Recording
  var body: some View {
    ForEach(recorder.view.standaloneHistory) { mark in
      DisclosureGroup("Cleared MOB · #\(mark.number) · " + mark.stamp) {
        Text(recorder.view.ownership(mark))
        Text(mark.evidence).monospacedDigit()
        if recorder.view.mobConfirmation == mark.id {
          Button("Cancel") { recorder.send(.cancelMOB) }
          Button("Permanently delete MOB #\(mark.number) at " + mark.stamp, role: .destructive) {
            recorder.send(.confirmMOB(mark.id))
          }
        } else {
          Button("Delete record") { recorder.send(.proposeDeleteMOB(mark.id)) }
        }
        if let error = recorder.view.mobError { Text(error) }
      }.frame(minHeight: 44)
    }
    Text("Saved trips · \(recorder.view.history.count)").font(.headline)
    ForEach(recorder.view.history) { trip in
      Button(trip.stamp(trip.start, dated: true) + String(format: " · %.2f NM", trip.meters / 1852))
      {
        recorder.selected = trip.id
        model.frameTrip(
          trip.chartBounds.center,
          span: ChartProjection(center: trip.home.point, span: 1, width: 400, height: 220).fit(
            trip.chartBounds))
        model.show(.inspection)
      }
    }
  }
}

#if DEBUG
  extension Recording {
    func exerciseMOB(_ name: String, chart: ChartModel) {
      model = chart
      let events = stream.stream
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MOBTraining")
      Task.detached { [weak self] in
        if name != "cold" { try? FileManager.default.removeItem(at: folder) }
        let coordinator = FreeTripCoordinator(storage: TripJournal(directory: folder))
        let now = Date()
        var initial = coordinator.send(.foreground(.precise), at: now)
        if name != "cold" {
          initial = coordinator.send(.start(.precise), at: now)
          if name != "waiting" {
            let fix = TripFix(point: Point(8.922, 44.406), time: now, error: 6)
            initial = coordinator.send(.fix(initial.ticket, fix), at: now)
            if name == "finish" { initial = coordinator.send(.proposeFinish, at: now) }
          }
        }
        await self?.publish(initial)
        for await (action, time) in events {
          guard let self else { break }
          if case .mob = action, ProcessInfo.processInfo.arguments.contains("--mob-load") {
            try? await Task.sleep(for: .milliseconds(350))
          }
          let snapshot = coordinator.send(action, at: time)
          if case .mob(let id, _) = action { await self.acknowledge(id) }
          await self.publish(snapshot)
        }
      }
    }

    func guidedScene(_ name: String, chart: ChartModel, stay: StayExercise? = nil) {
      model = chart
      let events = stream.stream
      Task.detached { [weak self] in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
          UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = FreeTripCoordinator(storage: TripJournal(directory: folder))
        let alarms = name == "alarms" || name == "alarm-return"
        let detour = name == "detour" || name == "divert-home"
        guard
          let initial = try?
            (stay?.play(c)
            ?? (alarms
              ? c.alarmExercise(home: name == "alarm-return")
              : detour
                ? c.detourExercise(home: name == "divert-home")
                : c.helmExercise(hold: name == "paused")))
        else { return }
        await self?.presentExercise(initial, name)
        for await (action, _) in events {
          guard let self else { break }
          let next = c.send(action, at: initial.now)
          if case .mob(let id, _) = action { await self.acknowledge(id) }
          await self.publish(next)
        }
      }
    }

    private func presentExercise(_ initial: TripView, _ name: String) {
      publish(initial)
      orientation = BoatOrientation()
      orientation.observe(initial.active?.home)
      orientation.observe(initial.currentBoat)
      if name == "held" { orientation.observe(nil) }
      if name == "panned" { orientation.pan(to: Point(8.924, 44.406)) }
    }

    func scene(_ name: String) async {
      view = await Task.detached {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
          UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = TripJournal(directory: directory)
        let c = FreeTripCoordinator(storage: journal)
        let now = Date(timeIntervalSince1970: 1_797_552_000)
        let pending = c.send(.start(.precise), at: now)
        if name == "pending" { return pending }
        func feed(_ time: Double, _ lon: Double) -> TripView {
          let fix = TripFix(point: Point(lon, 44.406), time: now + time, error: 4)
          return c.send(.fix(pending.ticket, fix), at: now + time)
        }
        _ = feed(0, 8.918)
        _ = feed(8, 8.920)
        let live = feed(16, 8.922)
        switch name {
        case "frozen": return c.send(.tick, at: now + 40)
        case "unsaved":
          try? FileManager.default.moveItem(
            at: directory, to: directory.appendingPathExtension("saved"))
          defer {
            try? FileManager.default.removeItem(at: directory.appendingPathExtension("saved"))
          }
          return feed(24, 8.924)
        case "resume":
          _ = c.send(.suspend, at: now + 17)
          let check = c.send(.foreground(.precise), at: now + 90)
          let fix = TripFix(point: Point(8.926, 44.406), time: now + 90, error: 5)
          return c.send(.fix(check.ticket, fix), at: now + 90)
        case "history":
          _ = feed(90, 8.926)
          _ = feed(98, 8.928)
          _ = c.send(.proposeFinish, at: now + 99)
          return c.send(.confirm, at: now + 100)
        default: return live
        }
      }.value
      selected = view.completed
      ready = true
    }
  }
#endif

struct MOBButton: View {
  let recorder: Recording
  let colors: ChartColors
  @Environment(\.colorSchemeContrast) private var contrast

  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    Button {
      recorder.markIncident()
    } label: {
      ZStack {
        VStack(spacing: 1) {
          if !type.isAccessibilitySize {
            Image(systemName: "lifepreserver.fill").resizable().scaledToFit()
              .frame(width: 22, height: 22)
          }
          Text("MOB").font(.body.bold()).lineLimit(1).minimumScaleFactor(0.4)
        }
        .opacity(recorder.queued.isEmpty ? 1 : 0)
        Text("Saving…").font(.headline).lineLimit(1).minimumScaleFactor(0.35)
          .accessibilityIdentifier("mob-feedback")
          .opacity(recorder.queued.isEmpty ? 0 : 1)
      }
      .transaction { $0.animation = nil }
      .frame(width: type.isAccessibilitySize ? 94 : 84, height: 58)
      .foregroundStyle(Color(colors.land))
      .background(Color(colors.danger))
      .overlay(
        Rectangle().strokeBorder(Color(colors.land), lineWidth: contrast == .increased ? 3 : 1)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("mob")
    .accessibilityLabel("MOB")
    .accessibilityValue(recorder.queued.isEmpty ? "Ready" : "Saving")
    .accessibilityHint("Save a local man overboard reference. Sends no distress message.")
    .accessibilitySortPriority(ReadingPriority.mob)
  }
}

struct MOBReference: View {
  let recorder: Recording
  let colors: ChartColors
  private var state: TripView { recorder.view }

  var body: some View {
    if let mark = state.selectedMOB ?? state.unsavedMOB.first {
      let count = state.openMarks.count
      let verb = recorder.showingIncident ? "Collapse" : "Open"
      let failure = state.unsavedMOB.isEmpty ? "" : "Not saved · \(state.unsavedMOB.count) · "
      Button {
        if recorder.showingIncident {
          recorder.collapse()
        } else {
          recorder.reviewFailed = true
          recorder.send(.openMOB)
        }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: mark.symbol)
          VStack(alignment: .leading, spacing: 2) {
            Text(failure + "#\(mark.number) · " + mark.elapsed(at: state.now) + " · \(count) open")
            Text(mark.quality)
          }
          Spacer(minLength: 0)
          Image(systemName: recorder.showingIncident ? "chevron.down" : "chevron.up")
        }
        .font(.body.bold().monospacedDigit())
        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .foregroundStyle(Color(colors.danger)).background(Color(colors.land))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
      .accessibilityIdentifier("mob-reference")
      .accessibilityLabel(failure + "\(verb) MOB \(mark.number), \(mark.quality), \(count) open")
      .accessibilityValue("Elapsed " + mark.elapsed(at: state.now))
      .accessibilitySortPriority(ReadingPriority.mob - 1)
    }
  }
}

struct MOBPanel: View {
  let model: ChartModel
  let recorder: Recording
  let colors: ChartColors
  let projection: ChartProjection
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        if let error = state.mobError, error != "Not saved" {
          Text(error).bold().foregroundStyle(Color(colors.danger))
        }
        if !state.unsavedMOB.isEmpty {
          Text("Not saved · Closing the app can lose unsaved marks.").bold()
          Button("Retry now") { recorder.send(.retryMOB) }.buttonStyle(critical)
          ForEach(state.unsavedMOB) { mark in
            Text("#\(mark.number) · " + state.ownership(mark)).bold()
            Text(mark.evidence)
          }
        }
        if let mark = state.selectedMOB {
          if let newest = state.openMarks.last, newest.id != mark.id {
            Text("Latest open · #\(newest.number) · " + newest.stamp + " · " + newest.quality)
              .bold()
          }
          Label("MOB #\(mark.number) · " + mark.stamp, systemImage: mark.symbol)
            .font(.title2.bold()).foregroundStyle(Color(colors.danger))
          Text("Elapsed " + mark.elapsed(at: state.now)).font(.title2.bold())
          Text(state.ownership(mark))
          Text(state.currentBoat == nil ? "Boat GPS unavailable" : "Boat GPS reliable")
          Text(mark.reading(from: state.live, at: state.now)).font(.title2.bold())
            .accessibilityLabel(mark.spokenReading(from: state.live, at: state.now))
          Text(mark.evidence)
          if state.mobConfirmation == mark.id {
            Text("Clear MOB #\(mark.number) at " + mark.stamp + "? The record stays in history.")
              .bold()
            Button("Cancel") { recorder.send(.cancelMOB) }.buttonStyle(critical)
            Button("Confirm clear #\(mark.number)") { recorder.send(.confirmMOB(mark.id)) }
              .buttonStyle(critical)
          } else {
            Button("Clear MOB #\(mark.number) · " + mark.stamp) {
              recorder.send(.proposeClear(mark.id))
            }
            .buttonStyle(critical)
          }
        }
        if let trip = state.active {
          Label(
            state.status.rawValue + " · Saved " + trip.stamp(trip.saved),
            systemImage: state.status.symbol)
          if state.interrupted {
            Text("Interrupted · Resume required. No monitoring while away.").bold()
          }
          Text("Last recorded · " + trip.last.point.minutes)
          if state.canResume {
            Button("Resume") { recorder.send(.resume(recorder.access)) }.buttonStyle(critical)
          }
        }
        Text(
          "Local reference only. No drift assumed. Sets no course, sends no distress message and cannot guarantee rescue."
        )
        ForEach(state.openMarks) { mark in
          Button {
            recorder.send(.selectMOB(mark.id))
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Label(
                (state.selectedMOB?.id == mark.id ? "Selected " : "Select ") + "#\(mark.number) · "
                  + mark.stamp, systemImage: mark.symbol)
              Text(mark.quality + " · " + state.ownership(mark))
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.buttonStyle(critical)
        }
        if model.incidentCamera != nil {
          if state.selectedMOB?.fix != nil {
            Button("Recenter on MOB") { model.frameIncident() }.buttonStyle(critical)
          }
          ForEach(ChartDirection.allCases, id: \.self) { direction in
            Button("Move " + direction.rawValue) { model.pan(projection.move(direction)) }
          }
          Button("Zoom in") { model.zoom(projection.zoom(by: 2)) }
          Button("Zoom out") { model.zoom(projection.zoom(by: 0.5)) }
        }
        Button("Return to chart") { recorder.collapse() }.buttonStyle(critical)
      }.font(.body.monospacedDigit()).frame(maxWidth: .infinity, alignment: .leading).padding()
    }
    .background(Color(colors.land))
    .accessibilityIdentifier("mob-panel")
    .id([state.unsavedMOB.last?.id, state.openMarks.last?.id, state.selectedMOB?.id])
  }
}

#if DEBUG && targetEnvironment(simulator)
  /// Bound presentation by the first completed display interval after a SwiftUI update.
  @MainActor @Observable private final class FrameClock: NSObject {
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var pending: [String: (CFTimeInterval, CFTimeInterval)] = [:]
    @ObservationIgnored private var previous: CFTimeInterval?
    @ObservationIgnored private var slowest = 0
    private var values = [String: Int]()

    func start() {
      guard link == nil else { return }
      let display = CADisplayLink(target: self, selector: #selector(frame(_:)))
      display.add(to: .main, forMode: .common)
      link = display
    }

    func stop() {
      link?.invalidate()
      link = nil
    }

    func mark(_ name: String, since start: CFTimeInterval?) {
      guard let start, pending[name] == nil, values[name] == nil else { return }
      pending[name] = (start, CACurrentMediaTime())
    }

    @objc private func frame(_ display: CADisplayLink) {
      let time = display.timestamp
      if let previous { slowest = max(slowest, Int(ceil((time - previous) * 1000))) }
      previous = time
      for (name, pair) in pending where time > pair.1 {
        values[name] = Int(ceil((time - pair.0) * 1000))
        pending.removeValue(forKey: name)
      }
      if values.count == 3 {
        values["slowest"] = slowest
        stop()
      }
    }

    var label: String {
      ["mob", "fix", "slowest", "saved"].map { String(values[$0] ?? -1) }.joined(separator: " ")
    }
  }

  struct LoadIntervals: View {
    let recorder: Recording
    @State private var clock = FrameClock()

    var body: some View {
      Text(clock.label).font(.caption.monospacedDigit()).accessibilityIdentifier("frame-metrics")
        .onAppear { clock.start() }
        .onDisappear { clock.stop() }
        .onChange(of: recorder.queued.isEmpty) { _, empty in
          if !empty { clock.mark("mob", since: recorder.feedbackStart) }
        }
        .onChange(of: recorder.view.selectedMOB?.id) { _, mark in
          if mark != nil { clock.mark("saved", since: recorder.feedbackStart) }
        }
        .onChange(of: recorder.view.live?.time, initial: true) {
          if recorder.view.live?.point == PublicOuting.loadPoint {
            clock.mark("fix", since: recorder.fixStart)
          }
        }
    }
  }
#endif
