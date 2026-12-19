import Coast
import SwiftUI

struct StayStrip: View {
  let model: ChartModel
  let colors: ChartColors
  let projection: ChartProjection
  let stay: Stay
  private var recorder: Recording { model.recording }
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  @Environment(\.dynamicTypeSize) private var size
  @State private var inspection = StayInspectionState()
  @State private var planning = false
  @State private var previous: (Point?, Double, Double?)?
  @State private var decisions = Set<String>()
  @State private var reviewed = false

  private func jump(_ point: Point, end: Point? = nil) {
    if previous == nil {
      previous = (recorder.orientation.panned, projection.span, recorder.stayNM)
    }
    let bounds = Bounds(point, end ?? point)
    recorder.orientation.pan(to: bounds.center)
    if end != nil {
      model.frameTrip(bounds.center, span: max(0.003, projection.fit(bounds) * 1.3))
    }
  }

  private func locate(_ issue: LegIssue) {
    jump(issue.start, end: issue.end)
    let before = zip(stay.path, stay.path.dropFirst()).prefix(max(0, issue.leg - 1))
    recorder.stayNM = before.reduce(issue.lower) { $0 + (Geodesic($1.0, $1.1)?.meters ?? 0) } / 1852
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      let blocked = stay.headline.hasPrefix("Return blocked")
      Label(stay.headline, systemImage: blocked ? "xmark.octagon.fill" : "arrow.uturn.left")
        .font(.system(.headline, design: .rounded)).foregroundStyle(
          Color(blocked ? colors.danger : colors.ink)
        )
        .accessibilitySortPriority(ReadingPriority.leg)
      if let review = state.homeReview { reviewView(review) }
      if let clock = stay.clock {
        if let row = clock.rows.first(where: \.blocked),
          let issue = row.checks.issues.first(where: { $0.kind == .stop })
        {
          Button("Show block · " + row.name + " · Leg \(issue.leg)") {
            locate(issue)
          }
        }
        if let limit = clock.limit, !limit.missing {
          Text("Leave by (travel time only)").font(.subheadline)
          if limit.departure < state.now { Text("Past · Travel time only").bold() }
          Text(stay.timing.label(limit.departure, atStop: true)).font(.title3.bold())
          if stay.matched {
            Text(Schedule.marginText(limit.departure.timeIntervalSince(state.now))).font(
              .title2.bold())
          } else {
            Text("Route start only · Connection from boat unchecked").bold()
          }
          if limit.blocked { Text("Travel limit blocked · Conditional times").bold() }
        }
        if let origin = stay.path.first {
          Button(
            (stay.draft == nil ? "Accepted return" : "Draft return") + " · From " + origin.minutes
          ) { jump(origin) }
          if !stay.matched {
            Text("Fixed origin · Update Plan home from a fresh fix").bold()
            if state.currentBoat == nil, let last = state.active?.last {
              Text(
                "Last GPS · \(Int(max(0,state.now.timeIntervalSince(last.time)))) s ago · ±\(Int(ceil(last.error))) m"
              )
            }
          }
        }
        rowView(clock.now)
        rowView(clock.later)
      } else {
        Text("Plan home to check a return from the boat.")
      }
      if let previous {
        Button("Back to previous view") {
          if let point = previous.0 {
            recorder.orientation.pan(to: point)
          } else {
            recorder.orientation.recenter()
          }
          model.frameTrip(previous.0 ?? projection.center, span: previous.1)
          recorder.stayNM = previous.2
          self.previous = nil
        }
      }
      if let draft = stay.draft {
        let old = Schedule(out: stay.accepted, home: [], timing: stay.timing)
        let new = Schedule(out: draft.route.path, home: [], timing: stay.timing)
        if let distance = new.outNM {
          Text(
            String(format: "Draft · %.2f NM", distance)
              + (old.outNM.map { String(format: " · %+.2f NM vs accepted", distance - $0) } ?? ""))
        }
      }
      Text(stay.timing.summary).font(.subheadline)
      if let saved = stay.original?.savedSchedule {
        Text(
          "Saved · Leave " + stay.timing.label(saved.leave, atStop: true) + " · Home "
            + stay.timing.label(saved.home) + " · " + saved.marginLabel)
      }
      if stay.timing.homeZone == nil { Text("Choose the home clock to display times.").bold() }
      if stay.timing.knots == nil { Text("Untimed · Add trip speed for home arrival.").bold() }
      if let arrival = stay.arrival {
        Text("Arrived · " + stay.timing.label(arrival, atStop: true))
      }
      if let clock = stay.clock {
        if let planned = clock.planned { rowView(planned) }
        if let adjusted = clock.adjusted { rowView(adjusted) }
        if let limit = clock.limit { rowView(limit) }
      }
      if !state.interrupted && state.status != .paused {
        if state.homeReview == nil {
          DisclosureGroup("Trip speed and home clock") {
            StaySettings(timing: stay.timing, fixed: stay.fixedZone, recorder: recorder)
          }.frame(minHeight: 44)
          Button("Plan home") { planning.toggle() }.buttonStyle(critical)
          if planning {
            HomeSearch(model: model, stay: stay, center: projection.center, jump: { jump($0) })
              .id(stay.generation)
          }
          if let draft = state.active?.homeDraft {
            Text(
              "Draft searched for " + stay.timing.label(draft.departure, atStop: true) + " · "
                + (draft.route.path.last?.minutes ?? ""))
            if !stay.accepted.isEmpty {
              Button(stay.draft == nil ? "Compare draft" : "Compare accepted return") {
                recorder.send(.compareDraft(stay.draft == nil))
              }
            }
            Button("Discard draft") { recorder.send(.discardHome) }
          }
          if stay.legacy { Text("Plan home to resolve older waypoints before following.") }
          if !stay.path.isEmpty {
            Button("Review home from here") { recorder.send(.reviewHome) }
              .buttonStyle(critical).disabled(!stay.matched || stay.legacy)
          }
          if stay.arrival != nil {
            Button("Leave unguided") { recorder.send(.leaveUnguided) }.buttonStyle(critical)
            Button("Correct arrival to ordinary stop") { recorder.send(.correctArrival) }
          }
        }
      }
      if let clock = stay.clock, stay.timing.knots != nil, stay.timing.homeZone != nil {
        if let samples = recorder.staySamples, samples.now == state.now, samples.path == stay.path {
          @Bindable var rec = recorder
          StayInspection(
            samples: samples, clock: clock, colors: colors, center: projection.center,
            selectedNM: $rec.stayNM, inspection: $inspection, jump: { jump($0) })
        } else {
          Text(
            recorder.sampling
              ? "Updating crossing · Forecast unchecked" : "Crossing forecast unavailable")
        }
      }
    }
    .onChange(of: state.homeReview?.id) { _, _ in
      reviewed = false
      decisions.formIntersection(state.homeReview?.check.pending.keys.map { $0 } ?? [])
    }
    .onChange(of: stay.path) { _, _ in
      previous = nil
      inspection = StayInspectionState()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("stay-strip")
  }

  private func rowView(_ row: StayRow) -> some View {
    let timing = stay.timing
    return VStack(alignment: .leading, spacing: 4) {
      Text(row.name + (row.departure < state.now ? " · Past · Historical coverage unknown" : ""))
        .font(.system(.headline, design: .rounded))
      Text(row.status).bold().foregroundStyle(Color(row.blocked ? colors.danger : colors.unknown))
      Text(timing.label(row.departure, atStop: true) + " → Home " + timing.label(row.home))
        .font(.body.weight(.medium)).foregroundStyle(Color(colors.ink))
        .fixedSize(horizontal: false, vertical: true).background(Color(colors.land))
      if let margin = row.margin {
        let layout =
          size.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
          Text(Schedule.marginText(margin)).font(.headline)
          if !size.isAccessibilitySize {
            Rectangle().frame(height: 2).accessibilityHidden(true)
            Rectangle().frame(width: 3, height: 22).accessibilityHidden(true)
          }
          Text(timing.label(timing.deadline))
        }
      }
      if let reference = stay.clock?.planned, !row.checks.equivalent(to: reference.checks) {
        Text("Checks differ from saved leave time").bold()
      }
      DisclosureGroup("Checks · \(row.checks.issues.count)") {
        issues(row.checks)
      }.frame(minHeight: 44)
    }.padding(.leading, 10)
      .overlay(alignment: .leading) {
        Rectangle().fill(Color(row.blocked ? colors.danger : colors.track)).frame(width: 4)
      }
      .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func issues(_ checks: LegCheck) -> some View {
    ForEach(checks.unplaced, id: \.self) { Text("Location unknown · " + $0) }
    ForEach(checks.issues.indices, id: \.self) { i in
      let issue = checks.issues[i]
      Button(
        "Leg \(issue.leg) · " + stay.timing.label(issue.entry) + " – "
          + stay.timing.label(issue.exit) + " · " + issue.reason
      ) {
        locate(issue)
      }
    }
  }

  @ViewBuilder private func reviewView(_ review: HomeReview) -> some View {
    let check = review.check
    let path = check.route.path
    Text("Review · Home " + (path.last?.minutes ?? "")).font(.headline)
    Text("First target · " + path[1].minutes)
    if let prior = stay.original?.savedSchedule {
      let distance = prior.homeNM.map { String(format: "%.2f NM", $0) } ?? "Distance unknown"
      let time = stay.timing.label(prior.home)
      Text(verbatim: "Prior return · \(distance) · \(time) · \(prior.marginLabel)")
    }
    Text(String(format: "%.2f NM", check.active.distanceNM) + " · " + check.summary)
    if let deadline = stay.timing.deadline, let eta = check.arrival {
      Text(Schedule.marginText(deadline.timeIntervalSince(eta)))
    }
    let retained = zip(stay.accepted.reversed(), path.reversed()).prefix { $0 == $1 }.count
    ForEach(stay.accepted.indices.dropLast(retained).dropFirst(), id: \.self) { i in
      Button("Omit · " + stay.accepted[i].minutes) { jump(stay.accepted[i]) }
    }
    ForEach(path.indices.dropFirst(), id: \.self) { i in
      Button((i >= path.count - retained ? "Keep" : "Add") + " · \(i) · " + path[i].minutes) {
        jump(path[i])
      }
    }
    issues(check.active)
    ForEach(check.pending.keys.sorted(), id: \.self) { key in
      if let issue = check.pending[key] {
        Button((decisions.contains(key) ? "Reviewed · " : "Review estimate · ") + issue.reason) {
          if !decisions.insert(key).inserted { decisions.remove(key) }
        }.buttonStyle(critical)
      }
    }
    Toggle("Reviewed route, gaps and unknowns", isOn: $reviewed).frame(minHeight: 56)
    Button(state.active?.unguidedHome == true ? "Follow home" : "Leave and follow home") {
      recorder.send(.followHome(review.id, decisions))
    }.buttonStyle(critical)
      .disabled(
        !reviewed || !check.active.canReview || !decisions.isSuperset(of: check.pending.keys)
          || !recorder.queued.isEmpty)
    Button("Cancel review") { recorder.send(.cancelHome) }
  }
}

private struct StaySettings: View {
  let timing: TripTiming
  let fixed: Bool
  let recorder: Recording
  @State private var clock = DepartureEntry(nil, now: Date())
  @State private var speed = ""
  @State private var query = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Trip speed in knots", text: $speed).keyboardType(.decimalPad).textFieldStyle(
        .roundedBorder
      ).frame(minHeight: 44)
      Text(clock.zone ?? "Choose home clock")
      if !fixed {
        TextField("Find time zone", text: $query).frame(minHeight: 44)
        ForEach(PortZone.search(query).prefix(10), id: \.self) { zone in
          Button(zone) { clock.zone = zone }
        }
        Text(PortZone.credit)
      }
      if timing.deadline == nil {
        if let date = clock.deadline {
          DatePicker(
            "Home deadline",
            selection: Binding(get: { clock.deadline ?? date }, set: { clock.deadline = $0 })
          ).frame(minHeight: 44)
          let choices = clock.resolve(date)
          if choices.isEmpty { Text("Choose an existing minute and clock.") }
          if choices.count > 1 {
            Text("Repeated minute · Choose offset")
            ForEach(choices, id: \.self) { time in
              Button(TideClock(clock.zone).reading(time)) { clock.pick(time, deadline: true) }
                .accessibilityAddTraits(clock.limit == time ? .isSelected : [])
            }
          }
          Button("Clear deadline") { clock.deadline = nil }
        } else {
          Button("Set home deadline") { clock.deadline = clock.day + 72000 }
        }
      }
      let value = FuelInputs.number(speed)
      Button("Apply to this trip") {
        if let zone = clock.zone { recorder.send(.homeSettings(value, zone, clock.limit)) }
      }.disabled(
        clock.zone == nil || (!speed.isEmpty && (value ?? 0) <= 0)
          || (clock.deadline != nil && clock.limit == nil))
    }.environment(\.timeZone, .gmt).environment(\.locale, Locale(identifier: "en_GB")).helmDates(
      recorder.view.canMOB
    )
    .onAppear { clock = DepartureEntry(timing, now: recorder.view.now) }
  }
}

private struct HomeSearch: View {
  let model: ChartModel
  let stay: Stay
  let center: Point
  let jump: (Point) -> Void
  @State private var recordingStart = false
  @State private var via = [Point]()
  @State private var resolved = false
  @State private var task: Task<Void, Never>?
  @State private var problem: String?
  @State private var failure: RejoinFailure?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let point = stay.reviewedHome {
        Button("Reviewed home · " + point.minutes) { recordingStart = false }
          .accessibilityAddTraits(!recordingStart ? .isSelected : [])
        Toggle("Use recording start", isOn: $recordingStart).frame(minHeight: 44)
      }
      Text("Recording start · " + stay.recordingHome.minutes)
      Text(
        "Destination · "
          + ((recordingStart ? nil : stay.reviewedHome) ?? stay.recordingHome).minutes
      ).bold()
      if stay.legacy && !resolved {
        Text("Older route · Generated bends unknown")
        Button("Keep all as waypoints") { resolved = true }
      }
      ForEach(via.indices, id: \.self) { i in
        Button("Show \(i+1) · " + via[i].minutes) { jump(via[i]) }
        Button("Move point \(i+1) to center") { via[i] = center }
        Button("Remove point \(i+1)") { via.remove(at: i) }
      }
      Button("Add chart center · " + center.minutes) { via.append(center) }
      Button("Start fresh without waypoints") {
        via = []
        resolved = true
      }
    }.disabled(task != nil).onAppear {
      via = stay.via
      recordingStart = stay.draft?.recordingStart ?? (stay.reviewedHome == nil)
    }
    if let task {
      Button("Cancel search") {
        task.cancel()
        self.task = nil
      }
    } else {
      if let failure { Button("Show problem · " + failure.reason) { jump(failure.point) } }
      if let problem { Text(problem) }
      if model.recording.view.currentBoat == nil { Text("Wait for fresh GPS to search from here.") }
      ForEach([false, true], id: \.self) { later in
        Button(later ? "Search for 30 min from now" : "Search now") { search(later) }
          .disabled(model.recording.view.currentBoat == nil || (stay.legacy && !resolved))
      }
    }
    Color.clear.frame(height: 0).onDisappear {
      task?.cancel()
      task = nil
    }
  }

  private func search(_ later: Bool) {
    guard let fix = model.recording.view.currentBoat else { return }
    let now = model.sample ? model.recording.view.now : Date()
    let areas = model.areas
    let board = model.board
    let work = Task.detached(priority: .userInitiated) { [stay, via, recordingStart] in
      try stay.search(
        from: fix, recordingStart: recordingStart, via: via, later: later, areas: areas,
        board: board.advanced(to: now))
    }
    problem = nil
    failure = nil
    task = Task {
      do {
        let draft = try await withTaskCancellationHandler(
          operation: { try await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled else { return }
        model.recording.send(.homeDraft(draft))
      } catch {
        guard !Task.isCancelled else { return }
        failure = error as? RejoinFailure
        problem = "No checked route · Edit points or expand downloaded detail."
      }
      task = nil
    }
  }
}
