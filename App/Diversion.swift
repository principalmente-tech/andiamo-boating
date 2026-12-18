import Coast
import SwiftUI

extension ChartModel {
  func changeDestination(_ projection: ChartProjection) {
    let view = recording.view
    guard bays == nil, view.canDetour, let trip = view.active,
      let section = trip.guidance, let anchor = DetourAnchor(trip), let fix = view.currentBoat
    else { return }
    let panel = BayPanel(
      book: personal, chart: snapshot, areas: areas, board: board,
      scope: BayScope(bounds: projection.footprint))
    panel.setup = BaySetup(
      DetourDestination(
        route: section.route, recordedHome: trip.home.point, start: fix.point, now: view.now))
    let state = BayViewState(
      panel: panel, origin: (snapshot.center, snapshot.span, strip.position),
      area: areas.first { $0.chart.hasDetail(at: fix.point) }?.id)
    state.anchor = anchor
    bays = state
    pan(projection.center)
    stopHeight(.list)
    UIAccessibility.post(notification: .announcement, argument: "Compare stops from boat")
  }
}

extension BayViewState {
  func updateDiversion(_ view: TripView) {
    guard let diversion = panel.setup.diversion, view.canDetour else { return }
    guard let trip = view.active, let route = trip.guidance?.route, let fix = view.currentBoat
    else { return }
    var updated = DetourDestination(
      route: route, recordedHome: trip.home.point, start: fix.point, now: view.now)
    if route.direction == diversion.original.direction {
      updated.purpose = diversion.purpose
      updated.minutes = diversion.minutes
      updated.home = diversion.home
    }
    anchor = DetourAnchor(trip)
    panel.setup = BaySetup(updated)
  }
}

struct DiversionControls: View {
  let model: ChartModel
  let state: BayViewState
  let panel: BayPanel
  let projection: ChartProjection
  let colors: ChartColors
  let diversion: DetourDestination
  private var view: TripView { model.recording.view }
  private var current: Bool {
    state.anchor == view.active.flatMap(DetourAnchor.init) && view.canDetour
  }

  private func edit(_ change: (inout DetourDestination) -> Void) {
    var next = diversion
    change(&next)
    panel.setup = BaySetup(next)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let section = view.active?.guidance {
        Label("Active · " + section.target, systemImage: "location.north.fill")
          .font(.system(.title3, design: .rounded).bold()).foregroundStyle(Color(colors.track))
          .accessibilityAddTraits(.isHeader).accessibilitySortPriority(ReadingPriority.leg)
      }
      Text("Original · " + diversion.original.destination)
      if !current {
        Text(view.guidanceHold ?? "Out of date · Update from boat")
          .bold().foregroundStyle(Color(colors.danger))
      }
      if diversion.original.direction == .home {
        homeward
      }
      DisclosureGroup("From boat · " + diversion.start.minutes) {
        Text(diversion.timing.summary)
        Text("Recorded start · " + diversion.recordedHome.minutes)
        Text("Fresh paths from the boat omit the previous turns.")
      }.frame(minHeight: 44)
      if diversion.purpose == .stop { returnPort }
      if let issue = panel.startError { Text(issue).foregroundStyle(Color(colors.danger)) }
      Button("Update from boat") {
        state.updateDiversion(view)
      }.disabled(!view.canDetour)
    }
  }

  @ViewBuilder private var homeward: some View {
    Text("How will you use this harbor?").font(.headline)
    Button("Extra stop") { edit { $0.purpose = .stop } }
      .accessibilityAddTraits(diversion.purpose == .stop ? .isSelected : [])
    Button("New endpoint") { edit { $0.purpose = .endpoint } }
      .accessibilityAddTraits(diversion.purpose == .endpoint ? .isSelected : [])
    if diversion.purpose == .stop {
      TextField(
        "Minutes at stop, including zero",
        text: Binding(get: { diversion.minutes }, set: { value in edit { $0.minutes = value } })
      ).keyboardType(.decimalPad).frame(minHeight: 44)
      if diversion.timing.stay == nil {
        Text("Enter a stay to check onward times and review this stop.")
      }
    } else if diversion.purpose == .endpoint {
      Text("New endpoint · No onward passage or home deadline.")
    }
  }

  private var returnPort: some View {
    DisclosureGroup("Return to · " + (diversion.home?.minutes ?? "Choose port")) {
      if let home = diversion.home { Button("Show return endpoint") { model.pan(home) } }
      if let point = diversion.original.returnEndpoint ?? diversion.original.back.last {
        Button("Reviewed port · " + point.minutes) { edit { $0.home = point } }
      }
      Button("Recorded home · " + diversion.recordedHome.minutes) {
        edit { $0.home = diversion.recordedHome }
      }
      Button("Use crosshair · " + projection.center.minutes) {
        edit { $0.home = projection.center }
      }
    }.frame(minHeight: 44)
  }
}
