import Coast
import SwiftUI

@MainActor @Observable final class BayViewState {
  typealias Camera = (center: Point, span: Double, level: StripPosition)
  let origin: Camera
  let panel: BayPanel
  let refreshArea: UUID?
  var anchor: DetourAnchor?
  var previous: Camera?
  var preview: String?
  var restore: String?
  @ObservationIgnored var offset: CGFloat = 0
  @ObservationIgnored var savedOffset: CGFloat?
  @ObservationIgnored var listGeneration: UUID?
  @ObservationIgnored var savedPending = Set<String>()
  @ObservationIgnored var priorSetup = false
  var message: String?
  var reference = false
  var side = Crossing.out
  var issue: Int?
  var aiming = false
  var entry = ""
  var target: Point?
  var saving = false
  var maximum = ""
  var setupOpen = false
  var name = ""
  var pairing = UUID()

  init(panel: BayPanel, origin: Camera, area: UUID?) {
    self.panel = panel
    self.origin = origin
    refreshArea = area
  }
  var current: BayRoute? { preview.flatMap { panel.routes[$0] } }
  var listing: Stop? { preview.flatMap { panel.stop($0) } }
  var place: Point? {
    if reference { return panel.setup.original?.stop?.place }
    return preview == panel.picked?.id ? nil : listing?.point
  }
  var boat: Point? {
    if reference { return panel.setup.original?.out.last }
    return aiming ? target : preview.flatMap { panel.water[$0] }
  }
  func aim(_ point: Point) {
    target = point
    entry = point.minutes
  }
  func show(_ id: String, model: ChartModel, adjust: Bool) {
    previous = (model.snapshot.center, model.snapshot.span, model.strip.position)
    savedOffset = offset
    savedPending = panel.pending
    listGeneration = panel.generation
    priorSetup = setupOpen
    setupOpen = false
    reference = false
    side = .out
    issue = nil
    restore = nil
    pairing = UUID()
    preview = id
    message = nil
    name = listing?.name ?? ""
    aiming = adjust
    target = nil
    entry = ""
    if let point = panel.water[id] ?? listing?.preferredWater ?? listing?.waterCandidate {
      aim(point)
    }
    if let center = target ?? place { model.pan(center) }
    model.stopHeight(.inspection)
    UIAccessibility.post(notification: .announcement, argument: "Stop preview · " + name)
  }
  func check(_ direction: Crossing) -> LegCheck? {
    if preview == nil || reference { return direction.check(panel.reference) }
    switch direction {
    case .out: return current?.out
    case .back: return current?.back
    case .limit: return current?.limit
    }
  }
  var overlay: PlotOverlay {
    let line = check(side)
    let other = check(side == .out ? .back : .out)
    let source = preview == nil || reference ? panel.setup.original : nil
    return PlotOverlay(
      points: line?.path ?? (side == .out ? source?.out : source?.back) ?? [],
      issues: (line?.issues ?? []) + (other?.issues ?? []), focus: issue,
      companion: other?.path ?? (side == .out ? source?.back : source?.out) ?? [])
  }
}

struct BaySheet: View {
  let model: ChartModel
  @Bindable var state: BayViewState
  @Bindable var panel: BayPanel
  let projection: ChartProjection
  let colors: ChartColors
  @AccessibilityFocusState private var focus: String?
  @State private var zone = ""
  @State private var stopZone = ""
  @State private var confirm: UUID?
  @State private var separate = false
  @State private var readings = [String]()
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  private var setup: BaySetup { panel.setup }
  private var clock: DepartureEntry { setup.clock }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let message = state.message { Text(message).bold().foregroundStyle(Color(colors.unknown)) }
      if let diversion = setup.diversion {
        DiversionControls(
          model: model, state: state, panel: panel, projection: projection,
          colors: colors, diversion: diversion)
        if state.preview == nil {
          Button("Pick on chart") {
            if let picked = panel.pick(projection.center) {
              state.show(picked.id, model: model, adjust: true)
            }
          }.buttonStyle(critical).id(panel.picked?.id ?? "pick")
            .accessibilityFocused($focus, equals: panel.picked?.id ?? "pick")
        }
      }
      if let id = state.preview {
        preview(id)
      } else {
        reference
        if setup.diversion == nil { editor }
        filters
        results
      }
      Text(PortZone.credit).font(.subheadline)
    }.disabled(state.saving).monospacedDigit()
      .onChange(of: panel.pending) { _, pending in
        guard let id = state.restore, id != panel.picked?.id, !pending.contains(id),
          panel.group(id) == .outside
        else {
          return
        }
        state.restore = nil
        state.message =
          "The new route exceeds the maximum. Adjust the outward limit to see it again."
      }
      .task(id: state.restore) {
        guard let id = state.restore else { return }
        await Task.yield()
        focus = id
      }
      .onChange(of: model.recording.activation) { confirm = nil }
      .onChange(of: panel.generation) { _, _ in
        if state.preview == nil { state.restore = nil }
        state.issue = nil
        state.pairing = UUID()
        readings = []
        if confirm != nil {
          confirm = nil
          state.message = "Checks changed · Review again before saving"
        }
      }
      .onChange(of: state.message) { _, message in
        if let message { UIAccessibility.post(notification: .announcement, argument: message) }
      }
  }

  @ViewBuilder private var reference: some View {
    if let base = setup.original {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          panel.source + " · "
            + (base.stop?.label ?? base.out.last?.minutes ?? "Choose destination")
        )
        .font(.system(.headline, design: .rounded)).accessibilityAddTraits(.isHeader)
        if let row = panel.reference {
          if let headline = row.headline {
            Text(headline).bold().foregroundStyle(Color(colors.danger))
          }
          Text(base.timing?.summary ?? "Undated passage")
          Text(
            String(
              format: "Outward %.2f NM · Return %.2f NM", row.out.distanceNM, row.back.distanceNM))
          if row.limit?.canReview == false { Text("Return conflict at travel-time limit").bold() }
          Text("Home " + row.timing.label(row.schedule.home) + " · " + row.schedule.marginLabel)
            .bold()
          if let repair = row.schedule.repair { Text(repair) }
          if let margin = row.schedule.margin { DeadlineLine(margin: margin, colors: colors) }
          Text(row.clearanceSummary).font(.subheadline)
        } else {
          Text("Checking original paths")
        }
        if panel.canSwitch {
          Button(setup.selected ? "Show draft" : "Show selected") { panel.switchSource() }
        }
      }.padding(.leading, 10).overlay(alignment: .leading) {
        Rectangle().fill(Color(colors.track)).frame(width: 4)
      }
    }
  }
  @ViewBuilder private var filters: some View {
    Text(panel.coverage).font(.subheadline)
    Button("Search this area") { panel.scope.capture(projection.footprint) }
    Toggle("All downloaded areas", isOn: $panel.scope.all).frame(minHeight: 44)
    DisclosureGroup(
      panel.scope.roles.isEmpty
        ? "All categories" : panel.scope.roles.sorted().joined(separator: " · ")
    ) {
      ForEach(BayScope.categories, id: \.self) { role in
        Toggle(
          role,
          isOn: Binding(
            get: { panel.scope.roles.contains(role) },
            set: { on in
              if on { panel.scope.roles.insert(role) } else { panel.scope.roles.remove(role) }
            })
        ).frame(minHeight: 44)
      }
      Button("Clear categories") { panel.scope.roles = [] }
    }.frame(minHeight: 44)
    maximum
    Text("Straight-line NM from " + panel.scope.bounds.center.minutes).font(.subheadline)
    Button("Expand area") { model.area() }
  }
  @ViewBuilder private var maximum: some View {
    Text(panel.scope.maximum.map { "Outward · Up to \($0) min" } ?? "Outward · No limit").bold()
    Button("45 minutes") {
      state.maximum = "45"
      panel.scope.maximum = 45
    }
    Button("No limit") {
      state.maximum = ""
      panel.scope.maximum = nil
    }
    TextField("Maximum in whole minutes", text: $state.maximum).keyboardType(.numberPad).frame(
      minHeight: 44)
    Button("Apply maximum") {
      if let value = Int(state.maximum), value > 0 { panel.scope.maximum = value }
    }.disabled((Int(state.maximum) ?? 0) <= 0)
  }

  @ViewBuilder private var results: some View {
    if panel.busy { ProgressView("Searching saved listings") }
    if !panel.checked.isEmpty {
      Button("Confirm \(panel.checked.count) boat points") { panel.confirmChecked() }
        .buttonStyle(critical).disabled(panel.busy)
    }
    let matches = panel.rows(.matches)
    Text("\(matches.count) matches · \(panel.rows(.outside).count) over maximum").bold()
    if !panel.busy && panel.hits.isEmpty { Text("No local matches · Change categories or area") }
    ForEach([BayGroup.matches, .pending, .unknown], id: \.self) { group in
      let hits = panel.rows(group)
      if !hits.isEmpty {
        Text(group.rawValue + " · \(hits.count)").font(.title3.bold()).accessibilityAddTraits(
          .isHeader)
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(hits) { hit in
            VStack(alignment: .leading, spacing: 8) {
              Button {
                state.show(hit.id, model: model, adjust: false)
              } label: {
                Text(hit.stop.name).font(.system(.title3, design: .rounded).weight(.semibold))
                  .frame(maxWidth: .infinity, alignment: .leading)
              }.accessibilityIdentifier("bay-row-" + hit.id).accessibilityHint("Preview this stop")
                .accessibilityFocused($focus, equals: hit.id)
              Text(hit.stop.summary + " · " + String(format: "%.2f straight-line NM", hit.nm))
                .accessibilityLabel(
                  hit.stop.summary + String(format: ", %.2f straight-line nautical miles", hit.nm))
              if let gem = hit.stop.gem, gem.name != hit.stop.name {
                Label(gem.name, systemImage: "lock.fill")
              }
              Text("□ Listing · " + hit.stop.point.minutes)
              if let aim = hit.stop.preferredWater ?? hit.stop.waterCandidate,
                panel.water[hit.id] == nil
              {
                Toggle(
                  "Boat point · " + aim.minutes,
                  isOn: Binding(
                    get: { panel.checked.contains(hit.id) },
                    set: { value in
                      if value {
                        panel.checked.insert(hit.id)
                      } else {
                        panel.checked.remove(hit.id)
                      }
                    })
                ).frame(minHeight: 44).accessibilityLabel(
                  hit.stop.name + " boat point " + aim.minutes)
              }
              facts(hit.id)
              Button(panel.water[hit.id] == nil ? "Choose boat point" : "Change point") {
                state.show(hit.id, model: model, adjust: true)
              }
              Divider()
            }.id(hit.id)
          }
        }
      }
    }
    if !panel.checked.isEmpty {
      Button("Confirm selected points") { panel.confirmChecked() }.buttonStyle(critical).disabled(
        panel.busy)
    }
  }
  @ViewBuilder private func facts(_ id: String) -> some View {
    if let reason = panel.failures[id] {
      Text(reason).bold().foregroundStyle(Color(colors.unknown))
    }
    if panel.pending.contains(id) {
      ProgressView("Checking point and both paths")
    } else if let water = panel.water[id] {
      Text("△ Boat · " + water.minutes).foregroundStyle(Color(colors.track))
      if panel.changed.contains(id) { Label("Route changed", systemImage: "arrow.triangle.branch") }
      if let route = panel.routes[id] {
        if setup.diversion != nil, let failure = route.returnFailure {
          Text(failure + " · Approach only").bold().foregroundStyle(Color(colors.danger))
        }
        lines(route.summary)
        if let margin = route.schedule.margin { DeadlineLine(margin: margin, colors: colors) }
      }
      lines(panel.fit[id] ?? [])
      lines(panel.shelter[id]?.summary ?? ["Local shelter unknown"])
    } else {
      Text("Time unknown · Confirm a water point")
      if let stop = panel.stop(id) {
        DisclosureGroup("Local facts") { lines(stop.details) }.frame(minHeight: 44)
      }
    }
  }
  private func lines(_ lines: [String]) -> some View {
    ForEach(Array(lines.enumerated()), id: \.offset) { _, value in
      Text(value).accessibilityLabel(
        value.replacingOccurrences(of: " NM", with: " nautical miles").replacingOccurrences(
          of: " kn ", with: " knots "
        ).replacingOccurrences(of: " min ", with: " minutes "))
    }
  }

  private var editor: some View {
    DisclosureGroup(
      "Trip setup · " + (setup.timing.knots.map { "\($0) kn" } ?? "Set speed"),
      isExpanded: $state.setupOpen
    ) {
      VStack(alignment: .leading, spacing: 8) {
        Text("Start · " + (setup.start?.minutes ?? "Aim at water"))
        if let issue = panel.startError { Text(issue).foregroundStyle(Color(colors.danger)) }
        Button("Confirm water start · " + projection.center.minutes) {
          panel.setup.moveStart(projection.center)
        }
        .buttonStyle(critical)
        if let home = setup.home {
          Text("Home · " + home.minutes)
          Button("Show home") { model.pan(home) }
        }
        if let original = setup.original, let first = original.out.first,
          let last = original.back.last, last != first
        {
          Text("Which port is home?")
          Button("Outward start · " + first.minutes) { panel.setup.chooseHome(first) }
          Button("Return end · " + last.minutes) { panel.setup.chooseHome(last) }
        }
        if setup.original == nil, let start = setup.start, setup.home != start {
          Button("Use this start as home") { panel.setup.chooseHome(start) }
        }
        if let first = setup.original?.out.first, first != setup.start {
          Button("Restore original start") { panel.setup.moveStart(first) }
        } else if setup.original != nil {
          Toggle("Build fresh routes for all stops", isOn: $panel.setup.rebuild).frame(
            minHeight: 44)
        }
        Text(
          setup.fresh
            ? "Both directions start fresh without prior turns."
            : "Keep manual turns each way. Rebuild generated bends.")
        if !setup.standard && setup.start != nil { Text("Diversion · Comparison only").bold() }
        timeFields
        TextField("Speed over ground in knots", text: $panel.setup.speed).keyboardType(.decimalPad)
          .frame(minHeight: 44)
        TextField("Stay in minutes", text: $panel.setup.stay).keyboardType(.decimalPad).frame(
          minHeight: 44)
        if setup.invalid {
          Text(
            "Check clock choices, positive speed and nonnegative stay. Clear a field to explore without timing."
          ).foregroundStyle(Color(colors.danger))
        }
        BoatChooser(
          model: model, colors: colors, boat: setup.boat, speed: setup.speed, width: setup.width,
          rate: Binding(
            get: { setup.boat.fuel.rate },
            set: { value in
              var boat = setup.boat
              boat.overrideRate()
              boat.fuel.rate = value
              panel.setup.boat = boat
            }), apply: { panel.setup.apply($0, speed: $1, width: $2) }, temporary: true)
      }
    }.frame(minHeight: 44)
  }

  private var timeFields: some View {
    VStack(alignment: .leading, spacing: 8) {
      DisclosureGroup("Home clock · " + (clock.zone ?? "Choose time zone")) {
        TextField("Find home time zone", text: $zone).frame(minHeight: 44)
        ForEach(zone.isEmpty ? panel.homes : PortZone.search(zone), id: \.self) { name in
          Button(name) { panel.setup.clock.zone = name }
        }
      }.frame(minHeight: 44)
      if clock.zone != nil {
        if !setup.dated { Text("When will you leave this start? Untimed paths remain available.") }
        Toggle("Use a departure time", isOn: $panel.setup.dated).frame(minHeight: 44)
        Button("Now") {
          panel.setup.depart(Date())
        }
        if let planned = setup.plannedLeave {
          Button("Planned leave · " + setup.timing.label(planned)) { panel.setup.depart(planned) }
        }
        if setup.dated {
          DatePicker("Leave start", selection: $panel.setup.clock.departure).helmDates(
            model.recording.view.canMOB
          ).frame(minHeight: 44)
          chooseMinute(clock.departure, due: false)
        }
        if let value = clock.deadline {
          DatePicker(
            "Home deadline",
            selection: Binding(
              get: { clock.deadline ?? value }, set: { panel.setup.clock.deadline = $0 })
          ).helmDates(model.recording.view.canMOB).frame(minHeight: 44)
          chooseMinute(value, due: true)
          Button("Clear deadline") { panel.setup.clock.deadline = nil }
        } else {
          Button("Set deadline · 20:00") { panel.setup.clock.deadline = clock.day + 72000 }
        }
      }
    }.environment(\.timeZone, .gmt).environment(\.locale, Locale(identifier: "en_GB"))
  }

  @ViewBuilder private func chooseMinute(_ wall: Date, due: Bool) -> some View {
    let options = clock.resolve(wall)
    if options.isEmpty {
      Text("This minute does not exist. Choose another time.")
    } else if options.count > 1 {
      Text("Repeated minute · Choose offset")
      ForEach(options, id: \.self) { instant in
        Button(setup.timing.label(instant)) { panel.setup.clock.pick(instant, deadline: due) }
          .accessibilityAddTraits((due ? clock.limit : clock.instant) == instant ? .isSelected : [])
      }
    }
  }
  @ViewBuilder private func preview(_ id: String) -> some View {
    if let stop = state.listing {
      Text(stop.name).font(.system(.title2, design: .rounded).weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      if setup.original != nil {
        Button(state.reference ? "Show candidate" : "Show original · " + panel.source) {
          state.reference.toggle()
          state.side = .out
          state.issue = nil
          readings = []
          state.aiming = false
          framePath()
        }
      }
      if state.reference {
        reference
        inspection
      } else {
        if id != panel.picked?.id { Text("□ Listing · " + stop.point.minutes) }
        if panel.group(id) == .outside {
          Text("Over maximum · Excluded from matches").bold()
          maximum
        }
        facts(id)
        if state.aiming {
          picker(stop)
        } else {
          Button("Change point") {
            confirm = nil
            state.aiming = true
          }
          if let route = state.current {
            if setup.diversion == nil {
              DisclosureGroup("Stop clock · " + (route.timing.stopZone ?? "Choose zone")) {
                TextField("Find stop time zone", text: $stopZone).frame(minHeight: 44)
                ForEach(PortZone.search(stopZone).prefix(20), id: \.self) { name in
                  Button(name) { panel.setup.zones[route.stop.water] = name }
                }
              }.frame(minHeight: 44)
            }
            if let diversion = setup.diversion {
              Button("Review destination") {
                guard let anchor = state.anchor, let proposal = diversion.proposal(route) else {
                  return
                }
                model.recording.send(.detour(anchor, proposal))
              }.buttonStyle(critical)
                .disabled(
                  !model.recording.view.canDetour || diversion.proposal(route) == nil
                    || state.anchor != model.recording.view.active.flatMap(DetourAnchor.init))
            } else {
              handoff(route)
            }
            inspection
            DisclosureGroup("Wind and swell during stay") {
              lines(panel.shelter[id]?.details ?? [])
            }.frame(minHeight: 44)
            DisclosureGroup("Checks and forecast coverage") { lines(route.details) }.frame(
              minHeight: 44)
          }
        }
        if setup.diversion == nil { editor }
        Button("Expand area") { model.area() }
        lines(stop.details)
      }
    } else if panel.busy {
      ProgressView("Updating listings")
    } else {
      Text("This listing is no longer available. Cancel preview to return to the list.")
    }
  }

  @ViewBuilder private func picker(_ stop: Stop) -> some View {
    Text("Check the side of the breakwater. A water point gives no landing permission.")
    if stop.id != panel.picked?.id { Button("Show listing") { model.pan(stop.point) } }
    if stop.id != panel.picked?.id, let water = stop.preferredWater ?? stop.waterCandidate {
      Button("Aim at saved point · " + water.minutes) {
        state.aim(water)
        model.pan(water)
      }
    }
    Button("Use crosshair · " + projection.center.minutes) { state.aim(projection.center) }
    TextField(
      "WGS84 degrees and minutes",
      text: Binding(
        get: { state.entry },
        set: { value in
          state.entry = value
          state.target = Point(minutes: value, original: state.target)
        }), axis: .vertical
    ).autocorrectionDisabled().frame(minHeight: 44)
    ForEach(model.personal.waypoints) { mark in
      Button(mark.title + " · " + mark.position.minutes) { state.aim(mark.position) }
    }
    if let target = state.target {
      if stop.id != panel.picked?.id {
        Button("Frame both marks") { frame(Bounds(stop.point, target)) }
      }
      Button("Confirm boat point · " + target.minutes) {
        state.updateDiversion(model.recording.view)
        panel.confirm(stop.id, at: target)
        state.aiming = false
        state.message = nil
      }.buttonStyle(critical)
    }
  }
  private func frame(_ bounds: Bounds) {
    model.pan(bounds.center)
    model.zoom(min(47, max(0.004, projection.fit(bounds) * 1.25)))
  }
  private func framePath() {
    let points = state.overlay.points
    if let west = points.map(\.lon).min(), let east = points.map(\.lon).max(),
      let north = points.map(\.lat).max(), let south = points.map(\.lat).min()
    {
      frame(Bounds(west: west, south: south, east: east, north: north))
    }
  }
  @ViewBuilder private var inspection: some View {
    ForEach(Crossing.allCases, id: \.self) { side in
      if let line = state.check(side), !line.path.isEmpty {
        Button(side.rawValue + " · " + String(format: "%.2f water NM", line.distanceNM)) {
          state.side = side
          state.issue = nil
          readings = []
          framePath()
        }.accessibilityAddTraits(state.side == side ? .isSelected : [])
      }
    }
    if let line = state.check(state.side) {
      ForEach(Array(line.issues.enumerated()), id: \.offset) { i, item in
        Button(
          "Leg \(item.leg) · " + (item.shortfall ? "Review estimate" : item.kind.rawValue) + " · "
            + item.reason
        ) {
          state.issue = i
          frame(line.bounds(for: i))
        }
      }
    }
    if let route = state.current, !state.reference {
      Button("Compare crossings at crosshair") {
        let point = projection.center
        let side = state.side
        let ticket = panel.generation
        let query = UUID()
        state.pairing = query
        Task {
          let value = await Task.detached {
            route.paired(at: point, home: side != .out, limit: side == .limit)
          }.value
          if state.pairing == query && ticket == panel.generation && state.side == side
            && state.preview == route.stop.id
            && !state.reference
          {
            readings = value
          }
        }
      }
      lines(readings)
    }
  }

  @ViewBuilder private func handoff(_ route: BayRoute) -> some View {
    if setup.standard && route.out.canReview && !setup.invalid {
      if let ticket = confirm, ticket == panel.generation {
        Text(separate ? "New passage · " + state.name : "Replace the draft and its trip settings?")
          .bold()
        Text("The selected passage stays unchanged until review and replacement.")
        Text(route.timing.summary)
        let before = model.personal.current.map { PassageVersion($0) }
        if !separate { Text("Previous trip · " + (before?.timing?.summary ?? "Untimed")) }
        Text("Boat · " + (route.boat.profile?.displayName ?? "Trip entries"))
        if let extra = route.width.extra { Text("Extra room · \(extra) m per side") }
        ForEach(Course.allCases, id: \.self) { side in
          let old = side == .out ? before?.out : before?.back
          let path = side == .out ? route.out.path : route.back.path
          Text(side.rawValue).font(.headline)
          if !separate { Text("Before · " + (old ?? []).map(\.minutes).joined(separator: " → ")) }
          ForEach(path.indices, id: \.self) { index in
            Text(
              (route.turns[side]?.contains(index) == true ? "Generated · " : "Point · ")
                + path[index].minutes)
          }
        }
        ForEach(TripBoatField.allCases, id: \.self) { field in
          let value =
            field == .beam
            ? route.width.beam : field == .speed ? route.timing.knots : route.boat.value(field)
          if let value { Text(field.title + " · \(value) " + field.unit) }
        }
        if route.back.path.isEmpty {
          Text("No return · Repair it manually. The old return will be removed from the draft.")
            .bold()
        }
        Button(route.back.path.isEmpty ? "Confirm outward only" : "Confirm both directions") {
          model.commitBay(
            state, name: separate ? state.name : nil, allowMissing: route.back.path.isEmpty,
            ticket: ticket)
          confirm = nil
        }.buttonStyle(critical)
        Button("Cancel change") { confirm = nil }
      } else {
        if model.personal.current != nil {
          Button("Use in draft") {
            separate = false
            confirm = panel.generation
          }
        }
        TextField("Passage name", text: $state.name).frame(minHeight: 44)
        Button("New passage") {
          separate = true
          confirm = panel.generation
        }
        .disabled(state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    } else if !setup.standard {
      Text("Comparison only · Start at the original home to draft")
    }
  }
}
