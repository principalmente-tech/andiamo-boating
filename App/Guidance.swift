import Coast
import SwiftUI

struct PinnedTurn: View {
  let model: ChartModel
  let colors: ChartColors
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let state = model.recording.view
    if type.isAccessibilitySize, let helm = state.helm, let section = state.active?.guidance {
      let held = state.guidanceHold != nil
      HStack(spacing: 8) {
        Image(systemName: held ? "pause.circle.fill" : "diamond.fill")
        ViewThatFits(in: .horizontal) {
          Text(verbatim: helm.target).fixedSize()
          Text("№ \(section.leg + 2)")
        }
        Spacer(minLength: 0)
        Text(verbatim: helm.range).monospacedDigit().layoutPriority(1)
      }
      .font(.system(.caption2, design: .rounded, weight: .bold))
      .padding(.horizontal, 12).padding(.vertical, 4)
      .foregroundStyle(Color(colors.land))
      .background(Color(held ? colors.unknown : colors.track))
      .accessibilityElement(children: .ignore)
      .accessibilityIdentifier("next-turn")
      .accessibilityLabel((held ? "Reference only" : "Next") + " · " + helm.target)
      .accessibilityValue(
        helm.range.replacingOccurrences(of: " NM", with: " nautical miles")
          .replacingOccurrences(of: "—", with: "Range unavailable"))
    }
  }
}

struct LiveInstruments: View {
  let model: ChartModel
  let colors: ChartColors
  @Environment(\.dynamicTypeSize) private var type
  @ScaledMetric(relativeTo: .largeTitle) private var speed: CGFloat = 34
  @ScaledMetric(relativeTo: .title2) private var course: CGFloat = 22
  private var state: TripView { model.recording.view }
  private var expanded: Bool { model.strip.position == .list }

  private func field(_ field: (title: String, value: String)) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(field.title).font(.subheadline)
      if field.title == "Next" {
        Label(field.value, systemImage: "diamond.fill")
          .font(.system(.headline, design: .rounded)).padding(4)
          .foregroundStyle(Color(colors.land)).background(Color(colors.track))
      } else {
        Text(field.value)
          .font(
            field.title == "Speed"
              ? .system(size: speed, weight: .bold)
              : field.title == "Course" || field.title == "ETA"
                ? .system(size: course, weight: .semibold) : .body
          )
          .monospacedDigit()
      }
    }.fixedSize(horizontal: false, vertical: true)
  }

  var body: some View {
    let stacked = type.isAccessibilitySize || expanded
    let fields = stacked ? state.stackedInstruments : state.instrumentValues
    Button {
      model.show(expanded ? .collapsed : .list)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        if let hold = state.guidanceHold {
          Text("Reference only · " + hold).bold().foregroundStyle(Color(colors.unknown))
        }
        if stacked {
          // The pinned strip carries target and range while the readings scroll.
          let skip = type.isAccessibilitySize && state.helm != nil && !expanded ? 2 : 0
          ForEach(fields.indices.dropFirst(skip), id: \.self) { field(fields[$0]) }
        } else {
          HStack(alignment: .top, spacing: 12) {
            field(fields[0])
            field(fields[1])
            Spacer(minLength: 0)
            Image(systemName: "chevron.up")
          }
          if fields.count == 6 {
            HStack(alignment: .top, spacing: 12) {
              field(fields[2])
              field(fields[3])
              field(fields[4])
            }
            field(fields[5])
          }
        }
      }
      .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
      .multilineTextAlignment(.leading)
      .background(Color(colors.land)).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(state.instrumentSpeech)
      .accessibilityHint(
        expanded ? "Collapse instruments" : "Show all instruments and trip controls"
      )
      .accessibilityIdentifier("live-instruments")
      .accessibilitySortPriority(ReadingPriority.instrument)
    if expanded {
      if let helm = state.helm {
        Text(helm.target + " · " + helm.turnTime)
        Text("Next stop · " + helm.nextStop)
      }
      Text(model.recording.phoneHeading?.label ?? "Phone heading unavailable")
    }
  }
}

struct PassageControls: View {
  let model: ChartModel
  let colors: ChartColors
  let projection: ChartProjection
  private var recorder: Recording { model.recording }
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  @State private var knots = ""
  @State private var zone = ""
  @State private var search = ""
  @State private var retained: FollowRoute?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let offer = state.offer {
        FollowReview(model: model, offer: offer, colors: colors, projection: projection).id(
          offer.id)
        if offer.detour == nil && offer.mismatch && !offer.updating {
          Button("Review from here") { retained = offer.check.route }
          if let route = retained { retain(route) }
        }
      }
      if let trip = state.active, let section = trip.guidance, state.offer?.detour == nil {
        if state.offer == nil {
          DetourControls(
            model: model, colors: colors, projection: projection, trip: trip, section: section)
        }
        Text(section.route.direction.rawValue + " · " + section.route.name)
          .font(.system(.headline, design: .rounded))
        if let projection = state.underway {
          ForEach(projection.lines, id: \.self) { Text($0).monospacedDigit() }
          if !projection.changes.isEmpty {
            DisclosureGroup("Saved and updated crossings") {
              ForEach(projection.changes.indices, id: \.self) { i in
                let change = projection.changes[i]
                Button(change.label) { model.pan(change.point) }
              }
            }.frame(minHeight: 44)
          }
        }
        if state.offer == nil && !state.liveIssues.isEmpty {
          DisclosureGroup("Leg checks and limits") {
            ForEach(state.liveIssues.indices, id: \.self) { i in
              let issue = state.liveIssues[i]
              Button("Leg \(issue.leg) · " + issue.reason) { model.pan(issue.start) }
            }
          }.frame(minHeight: 44)
        }
        if let upcoming = state.upcoming { Text(upcoming).bold() }
        if !state.turnQuestion {
          Button("Show " + section.target) { model.pan(section.route.path[section.leg + 1]) }
        }
        if state.turnQuestion {
          Button("Show both legs · " + section.target) { model.frameTurn(section, projection) }
          Button("Confirm passing " + section.target) { recorder.send(.confirmTurn) }
            .buttonStyle(critical).disabled(!state.canConfirmTurn)
          Button("Keep current leg") { recorder.send(.retainLeg) }
        }
        if state.offer == nil && !section.passed {
          Button("Review current checks") { recorder.send(.reviewGuidance) }
          DisclosureGroup(
            "Trip speed · "
              + (section.route.knots.map { String(format: "%.1f kn", $0) } ?? "Set for ETA")
          ) {
            speedEditor(section.route)
          }.frame(minHeight: 44)
        }
        Button("Stop following") { recorder.send(.stopFollowing) }.buttonStyle(critical)
        if state.offer == nil {
          DisclosureGroup("Compare another passage") { saved }.frame(minHeight: 44)
        }
      } else if state.offer == nil {
        if state.active != nil {
          if recorder.boatDraft.isEmpty {
            Button("Plan from boat") {
              guard let fix = state.currentBoat else { return }
              recorder.boatDraft = [fix.point]
              recorder.orientation.pan(to: fix.point)
            }.disabled(state.currentBoat == nil)
          } else {
            boatEditor
          }
        }
        saved
      }
    }
  }

  @ViewBuilder private var saved: some View {
    if let voyage = model.personal.current,
      let route = FollowRoute(voyage, direction: model.personal.direction)
    {
      selection(route)
    }
    if !model.personal.plans.isEmpty {
      DisclosureGroup("Saved passages") {
        ForEach(model.personal.plans) { voyage in
          ForEach(Course.allCases, id: \.self) { side in
            if let route = FollowRoute(voyage, direction: side) { selection(route) }
          }
        }
      }.frame(minHeight: 44)
    }
  }

  private func selection(_ route: FollowRoute) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(route.direction.rawValue + " · " + route.name).font(.system(.headline, design: .rounded))
      Text("Start · " + route.path[0].minutes)
      Text((route.path.count > 2 ? "Turn 1" : route.destination) + " · " + route.path[1].minutes)
      if state.active == nil {
        Text("Locking or leaving stops recording and monitoring.").font(.subheadline)
      }
      Button(
        state.active == nil
          ? "Start trip and follow" : state.active?.guidance == nil ? "Follow" : "Compare"
      ) {
        model.follow(route)
      }.buttonStyle(critical).disabled(model.failedSave || model.savingReview)
    }
  }

  @ViewBuilder private func retain(_ route: FollowRoute) -> some View {
    Text("First point to keep").font(.headline)
    ForEach(route.path.indices, id: \.self) { i in
      Button("Keep point \(i+1) onward · " + route.path[i].minutes) {
        guard let boat = state.currentBoat, let draft = route.fromBoat(boat.point, retaining: i)
        else { return }
        recorder.omitted = Array(route.path.prefix(i + 1))
        recorder.send(.reviewBoat(draft))
        retained = nil
      }.disabled(state.currentBoat == nil || state.currentBoat?.point == route.path[i])
    }
  }

  @ViewBuilder private var boatEditor: some View {
    Text("From boat · \(recorder.boatDraft.count) points").font(.headline)
    Text("Pan to a water point. Search moves the chart only.")
    TextField("Search downloaded places", text: $search).textFieldStyle(.roundedBorder).frame(
      minHeight: 44)
    if !search.isEmpty {
      ForEach(model.snapshot.lookup(search).prefix(8)) { feature in
        Button(feature.title) {
          model.pan(model.snapshot.anchor(feature))
          search = ""
        }
      }
    }
    Button("Confirm water point · " + projection.center.minutes) {
      recorder.boatDraft.append(projection.center)
    }.disabled(recorder.boatDraft.last == projection.center)
    if recorder.boatDraft.count > 1 {
      Button("Undo point") { recorder.boatDraft.removeLast() }
      Button("Check entire route") {
        if let draft = FollowRoute(path: recorder.boatDraft) { recorder.send(.reviewBoat(draft)) }
      }.buttonStyle(critical)
    }
    Button("Cancel draft") { recorder.cancelDraft() }
  }

  @ViewBuilder private func speedEditor(_ route: FollowRoute) -> some View {
    TextField("Trip speed in knots", text: $knots).keyboardType(.decimalPad)
      .textFieldStyle(.roundedBorder).frame(minHeight: 44)
    if route.zone == nil {
      TextField("Home clock · city or zone", text: $zone).textFieldStyle(.roundedBorder).frame(
        minHeight: 44)
      ForEach(PortZone.search(zone).prefix(6), id: \.self) { value in
        Button(value) { zone = value }
      }
    }
    Button("Check new timing") {
      if let value = Double(knots.replacingOccurrences(of: ",", with: ".")) {
        recorder.send(.tripSpeed(value, route.zone ?? zone))
      }
    }.disabled(knots.isEmpty || (route.zone == nil && TimeZone(identifier: zone) == nil))
  }
}

struct FollowReview: View {
  let model: ChartModel
  let offer: FollowOffer
  let colors: ChartColors
  let projection: ChartProjection
  @State private var conditions = [String]()
  @State private var accepted = Set<String>()
  private var recorder: Recording { model.recording }
  private var check: FollowCheck { offer.check }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(check.summary).bold()
      if offer.detour != nil, model.comparingBays, let message = recorder.view.message {
        Text(message).bold()
      }
      if offer.outdated {
        Text("Out of date · Check from the boat again.").bold().foregroundStyle(
          Color(colors.danger))
      }
      if offer.detour != nil, let prior = recorder.view.active?.guidance {
        Label("Following · " + prior.target, systemImage: "diamond.fill")
          .font(.system(.headline, design: .rounded)).padding(4)
          .foregroundStyle(Color(colors.land)).background(Color(colors.track))
          .accessibilitySortPriority(ReadingPriority.leg)
        Text(
          "Original · " + prior.route.destination + " · "
            + (recorder.view.helm?.eta ?? "Time unavailable"))
        Text("Preview · " + check.route.destination + " · Dashed line with square bends")
        let lines = check.comparison(to: prior)
        ForEach(lines.indices, id: \.self) { Text(lines[$0]) }
        if recorder.selection != nil {
          Button("Edit rejoin") { recorder.send(.cancelFollow) }
        } else {
          Button("Update comparison") { recorder.send(.cancelFollow) }
        }
      } else if let prior = recorder.view.active?.guidance {
        Text("Following · " + prior.route.name + " · " + prior.target)
        let old = prior.route.path
        let new = check.route.path
        ForEach(0..<max(old.count, new.count), id: \.self) { i in
          let before = old.indices.contains(i) ? old[i] : nil
          let after = new.indices.contains(i) ? new[i] : nil
          if before != after {
            let previous = before?.minutes ?? "New"
            let updated = after?.minutes ?? "Removed"
            Text(verbatim: "Point \(i+1) · \(previous) → \(updated)")
          }
        }
      }
      Text(check.route.direction.rawValue + " · " + check.route.name)
      if let speed = check.route.knots {
        Text(String(format: "%.2f kn", speed) + " · " + (check.route.zone ?? "Clock unknown"))
      }
      if recorder.omitted.count > 1, let a = recorder.omitted.first, let b = recorder.omitted.last {
        Text("Omit \(recorder.omitted.count-1) legs · " + a.minutes + " → " + b.minutes)
      }
      ForEach(check.route.path.indices, id: \.self) { i in
        Button("Point \(i+1) · " + check.route.path[i].minutes) { model.pan(check.route.path[i]) }
      }
      DisclosureGroup("Passage conditions · Checks and changes") {
        ForEach(check.changes.indices, id: \.self) { Text(check.changes[$0]) }
        issues(check.active, "Approach")
        if let back = check.back { issues(back, "Return") }
        if offer.detour != nil {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(conditions.indices, id: \.self) { Text(conditions[$0]) }
          }.task(id: offer.id) {
            guard let original = recorder.view.active?.guidance?.route else { return }
            let areas = model.areas
            let now = recorder.view.now
            let candidate = check
            let task = Task.detached {
              try candidate.detourConditions(original: original, areas: areas, now: now)
            }
            let result = await withTaskCancellationHandler {
              await task.result
            } onCancel: {
              task.cancel()
            }
            if !Task.isCancelled {
              conditions = (try? result.get()) ?? ["Forecast unavailable"]
            }
          }
        }
      }.frame(minHeight: 44)
      ForEach(check.decisions.keys.sorted(), id: \.self) { key in
        if let issue = check.decisions[key] {
          Toggle(
            "Review estimate · " + (key.hasPrefix("home/") ? "Return " : "") + "Leg \(issue.leg) · "
              + issue.reason,
            isOn: Binding(
              get: { accepted.contains(key) },
              set: { value in
                if value { accepted.insert(key) } else { accepted.remove(key) }
              })
          ).frame(minHeight: 56)
        }
      }
      if check.active.canReview && (!offer.mismatch || offer.detour != nil) {
        Button(
          offer.detour != nil
            ? (check.returnBlocked ? "Replace · Approach only" : "Replace route")
            : check.returnBlocked
              ? "Follow outward only"
              : offer.updating ? "Accept updated checks" : "Accept and follow"
        ) {
          recorder.send(.acceptFollow(offer.id, accepted, check.returnBlocked))
        }.buttonStyle(InstrumentButton(colors: colors, critical: true))
          .disabled(
            offer.outdated || offer.mismatch || !accepted.isSuperset(of: check.decisions.keys)
              || recorder.view.currentBoat == nil)
      }
      if offer.detour == nil && (offer.mismatch || !check.active.canReview) {
        if offer.updating {
          Button("Check again") {
            if let speed = check.route.knots, let zone = check.route.zone {
              recorder.send(.tripSpeed(speed, zone))
            } else {
              recorder.send(.reviewGuidance)
            }
          }
        } else if check.route.requiresReview {
          Button("Check draft again") { recorder.send(.reviewBoat(check.route)) }
        } else {
          Button(recorder.view.active?.guidance == nil ? "Follow if checks match" : "Compare again")
          {
            model.follow(check.route)
          }.buttonStyle(InstrumentButton(colors: colors, critical: true))
        }
      }
      if !recorder.boatDraft.isEmpty { Button("Edit draft") { recorder.send(.cancelFollow) } }
      if offer.detour == nil { Button("Cancel review") { recorder.cancelDraft() } }
    }
  }

  @ViewBuilder private func issues(_ leg: LegCheck, _ label: String) -> some View {
    ForEach(leg.unplaced.indices, id: \.self) { Text(leg.unplaced[$0]) }
    ForEach(leg.issues.indices, id: \.self) { i in
      let issue = leg.issues[i]
      Button("\(label) · Leg \(issue.leg) · " + issue.kind.rawValue + " · " + issue.spoken) {
        let bounds = Bounds(issue.start, issue.end)
        model.pan(bounds.center)
        model.zoom(min(47, max(0.002, projection.fit(bounds) * 1.5)))
        model.show(.inspection)
      }
    }
  }
}

extension Recording {
  func cancelDraft() {
    boatDraft = []
    omitted = []
    orientation.recenter()
    send(.cancelFollow)
  }
}

extension ChartModel {
  func frameTurn(_ section: GuidedSection, _ projection: ChartProjection) {
    let path = section.route.path
    let i = section.leg
    guard i + 2 < path.count else { return }
    let points = path[i...i + 2]
    let x = points.map(\.lon)
    let y = points.map(\.lat)
    let bounds = Bounds(west: x.min()!, south: y.min()!, east: x.max()!, north: y.max()!)
    recording.orientation.pan(to: bounds.center)
    frameTrip(bounds.center, span: min(47, max(0.002, projection.fit(bounds) * 1.5)))
  }
}
