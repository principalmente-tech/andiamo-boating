import Coast
import SwiftUI

@MainActor @Observable final class JoinSelection {
  let anchor: DetourAnchor
  var join: Rejoin
  var failure: RejoinFailure?
  var problem: String?
  var task: Task<Void, Never>?
  private let pan: Point?
  private let span: Double
  private let height: StripPosition

  init?(_ model: ChartModel) {
    let state = model.recording.view
    guard let trip = state.active, let section = trip.guidance, let fix = state.currentBoat,
      let anchor = DetourAnchor(trip), let join = Rejoin(section: section, near: fix.point)
    else { return nil }
    self.anchor = anchor
    self.join = join
    pan = model.recording.orientation.panned
    span = model.snapshot.span
    height = model.strip.position
  }

  func cancel(_ model: ChartModel) {
    task?.cancel()
    task = nil
    if let pan {
      model.recording.orientation.pan(to: pan)
    } else {
      model.recording.orientation.recenter()
    }
    model.zoom(span)
    model.show(height)
    model.recording.selection = nil
    model.recording.send(.cancelFollow)
  }

  func check(_ model: ChartModel) {
    let state = model.recording.view
    guard let section = state.active?.guidance, let fix = state.currentBoat else { return }
    let areas = model.areas
    let board = model.board
    let now = state.now
    failure = nil
    problem = nil
    let work = Task.detached(priority: .userInitiated) { [join, board] in
      try join.check(section: section, fix: fix, areas: areas, board: board.forDetour(at: now))
    }
    task = Task {
      defer { task = nil }
      let result = await withTaskCancellationHandler {
        await work.result
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled, model.recording.selection === self else { return }
      switch result {
      case .success(let check): model.recording.send(.detour(anchor, check.route))
      case .failure(let error):
        failure = error as? RejoinFailure
        if failure == nil { problem = "Check the approach and downloaded detail, then try again." }
      }
    }
  }
}

struct DetourControls: View {
  let model: ChartModel
  let colors: ChartColors
  let projection: ChartProjection
  let trip: FreeTrip
  let section: GuidedSection
  private var recorder: Recording { model.recording }
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  @State private var entry = ""
  @State private var exact = ""
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let plan = recorder.replan {
        replanPicker(plan).buttonStyle(InstrumentButton(colors: colors))
      } else if let selection = recorder.selection {
        joinPicker(selection)
      } else {
        if trip.offCourse {
          Text("Dashed outline · Deviation limit only. Water inside may be unchecked.")
        }
        if let note = state.deviationNote { Text(note).bold() }
        let layout =
          type >= .xxLarge
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
          : AnyLayout(HStackLayout(spacing: 8))
        layout { actions }.buttonStyle(critical).disabled(!state.canDetour)
        if !state.canDetour { Text("Check position, leg and chart detail to review a route.") }
        DisclosureGroup("Deviation limit · " + String(trip.deviationNM) + " NM per side") {
          width
        }.frame(minHeight: 44)
      }
    }.accessibilityElement(children: .contain).accessibilitySortPriority(ReadingPriority.leg)
  }

  @ViewBuilder private var actions: some View {
    Button("Rejoin") {
      recorder.selection = JoinSelection(model)
      model.show(.inspection)
    }.accessibilityIdentifier("rejoin")
    Button("Change destination") { model.changeDestination(projection) }
      .accessibilityIdentifier("change-destination")
  }

  private var width: some View {
    VStack(alignment: .leading, spacing: 8) {
      let nm = trip.deviationNM
      Text(String(format: "%.2f m per side · Clear inside %.2f m for 10 s", nm * 1852, nm * 1481.6))
      Text(
        "Alarm after 10 s clearly outside. ETA and GPS recovery use at most 0.05 NM. This limit does not check water or change clearance."
      )
      HStack(spacing: 8) {
        ForEach([-0.01, 0.01], id: \.self) { step in
          Button(step < 0 ? "−0.01" : "+0.01") {
            recorder.send(.deviationNM((nm * 100 + step * 100) / 100))
          }.disabled(nm + step <= 0 || !(nm * 100).isFinite)
            .accessibilityLabel(
              step < 0 ? "Decrease by 0.01 nautical miles" : "Increase by 0.01 nautical miles")
        }
      }.buttonStyle(critical)
      TextField("Exact limit in NM", text: $entry).keyboardType(.decimalPad)
        .textFieldStyle(.roundedBorder).frame(minHeight: 44)
      if let value = FuelInputs.number(entry), value > 0 {
        Button("Apply \(String(value)) NM") {
          recorder.send(.deviationNM(value))
          entry = ""
        }.buttonStyle(critical)
      } else if !entry.isEmpty {
        Text("Enter a positive distance in NM.")
      }
      Button("Reset to 0.05 NM") { recorder.send(.deviationNM(0.05)) }
      Button("Use for future trips · Current default \(String(state.defaultDeviationNM)) NM") {
        UserDefaults.standard.set(nm, forKey: "defaultDeviationNM")
        recorder.send(.defaultDeviationNM(nm))
      }
      Toggle(
        "Mute deviation alarm",
        isOn: Binding(
          get: { state.deviationMuted },
          set: {
            UserDefaults.standard.set($0, forKey: "muteDeviation")
            recorder.send(.muteDeviation($0))
          })
      ).frame(minHeight: 56)
    }
  }

  @ViewBuilder private func joinPicker(_ selection: JoinSelection) -> some View {
    if selection.anchor != DetourAnchor(trip) {
      Text("Out of date · Select a point on the new leg.").bold()
      Button("Rejoin · " + section.target) { recorder.selection = JoinSelection(model) }
    } else {
      let join = selection.join
      Label("Leg \(section.leg+1) · " + section.target, systemImage: "diamond.fill")
        .font(.system(.headline, design: .rounded))
      Text(
        "Tap the chart to move the ring along this leg. The dashed outline shows the deviation limit only."
      )
      Text(String(format: "%.1f m along · ", join.along) + join.point.minutes)
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Button("−10 m") { selection.join.along -= 10 }.disabled(join.along <= 0)
          Button("+10 m") { selection.join.along += 10 }.disabled(join.along >= join.line.meters)
        }.buttonStyle(critical)
        TextField("Metres along leg", text: $exact).keyboardType(.decimalPad)
          .textFieldStyle(.roundedBorder).frame(minHeight: 44)
        if let value = FuelInputs.number(exact), value <= join.line.meters {
          Button("Set point") { selection.join.along = value }
        }
        Button("Nearest to crosshair") { selection.join.select(projection.center) }
        Button("Join at " + section.target) { selection.join.along = join.line.meters }
        Button("Add approach point at crosshair") { selection.join.via.append(projection.center) }
        if !join.via.isEmpty {
          ForEach(join.via.indices, id: \.self) { i in Text("Via · " + join.via[i].minutes) }
          Button("Undo approach point") { selection.join.via.removeLast() }
        }
        if let reason = selection.problem { Text(reason) }
        if let problem = selection.failure {
          Button(problem.reason + " · " + problem.point.minutes) { model.pan(problem.point) }
        }
        if selection.problem != nil || selection.failure != nil {
          Button("Expand area") { model.area() }
        }
        Button(selection.task == nil ? "Check rejoin" : "Checking…") { selection.check(model) }
          .buttonStyle(critical).disabled(!state.canDetour)
      }.disabled(selection.task != nil)
    }
  }
}

extension ChartModel {
  func replan() {
    guard recording.view.offer == nil, recording.selection == nil,
      recording.view.active?.guidance != nil
    else { return }
    recording.replan?.task?.cancel()
    let preview = ReplanSelection()
    recording.replan = preview
    show(.inspection)
    preview.check(self)
  }
}

@MainActor @Observable final class ReplanSelection {
  var task: Task<Void, Never>?
  var via = [Point]()
  var failure: RejoinFailure?
  var message: String?

  func check(_ model: ChartModel) {
    guard task == nil else { return }
    let state = model.recording.view
    failure = nil
    message = nil
    guard let trip = state.active, let anchor = DetourAnchor(trip),
      let route = trip.guidance?.route, let fix = state.currentBoat, state.canDetour
    else {
      message = "Check GPS and chart detail before replanning."
      return
    }
    let areas = model.areas
    let board = model.board
    let now = state.now
    let activation = model.recording.activation
    let work = Task.detached(priority: .userInitiated) { [via] in
      try route.replan(from: fix, via: via, areas: areas, board: board.forDetour(at: now))
    }
    task = Task {
      defer { task = nil }
      let result = await withTaskCancellationHandler {
        await work.result
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled, model.recording.replan === self else { return }
      let live = model.recording.view
      guard anchor == live.active.flatMap(DetourAnchor.init), live.canDetour,
        model.atHelm, model.recording.queued.isEmpty, activation == model.recording.activation,
        live.offer == nil, live.confirmation == nil,
        let position = live.currentBoat
      else {
        message = "Trip changed · Check from the boat again."
        return
      }
      switch result {
      case .success(let preview):
        guard TurnTracker.matches(path: preview.route.path, fix: position, moving: true) else {
          message = "Position changed · Check from the boat again."
          return
        }
        model.recording.send(.detour(anchor, preview.route))
      case .failure(let error):
        failure = error as? RejoinFailure
        if failure == nil { message = "No checked path. Edit the approach or check saved detail." }
      }
    }
  }

  func close(_ model: ChartModel) {
    task?.cancel()
    model.recording.replan = nil
  }
}

extension DetourControls {
  @ViewBuilder fileprivate func replanPicker(_ plan: ReplanSelection) -> some View {
    Label("Replan to " + section.route.destination, systemImage: "square.fill")
      .font(.system(.headline, design: .rounded)).foregroundStyle(Color(colors.track))
      .accessibilityAddTraits(.isHeader)
    Text("Original · Leg \(section.leg + 1) · " + section.target)
    if let destination = section.route.path.last {
      Button("Destination · " + destination.minutes) { model.pan(destination) }
    }
    ForEach(plan.via.indices, id: \.self) { i in
      Button("Via \(i + 1) · " + plan.via[i].minutes) { model.pan(plan.via[i]) }
    }
    if plan.task != nil {
      Text("Checking from the boat…")
    } else {
      if let failure = plan.failure {
        Text(failure.reason).bold().foregroundStyle(Color(colors.danger))
        if Bounds.basin.contains(failure.point) {
          Button("Show affected point · " + failure.point.minutes) { model.pan(failure.point) }
        }
      }
      if !state.canDetour {
        Text(state.guidanceHold ?? "Wait for a reliable position and check chart detail.").bold()
      } else if let reason = plan.message {
        Text(reason).bold()
      }
      Button("Check from boat") { plan.check(model) }.buttonStyle(critical)
        .disabled(!state.canDetour)
      Button("Add point at crosshair · " + projection.center.minutes) {
        plan.failure = nil
        plan.via.append(projection.center)
      }.disabled(plan.via.last == projection.center)
      if !plan.via.isEmpty {
        Button("Undo point") {
          plan.failure = nil
          plan.via.removeLast()
        }
      }
      Button("Expand area") { model.area() }
    }
    Button("Change destination") {
      plan.close(model)
      model.changeDestination(projection)
    }.buttonStyle(critical).disabled(!state.canDetour)
    Button("Cancel replan") { plan.close(model) }.buttonStyle(critical)
  }
}
