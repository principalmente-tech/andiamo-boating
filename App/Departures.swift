import Coast
import SwiftUI

enum Crossing: String, CaseIterable {
  case out = "Outward"
  case back = "Return"
  case limit = "At limit"

  func check(_ row: DeparturePreview?) -> LegCheck? {
    switch self {
    case .out: row?.out
    case .back: row?.back
    case .limit: row?.limit
    }
  }
}

struct DepartureSheet: View {
  @Bindable var model: ChartModel
  @Bindable var panel: DeparturePanel
  let projection: ChartProjection
  let colors: ChartColors
  @Environment(\.dynamicTypeSize) private var size
  @AccessibilityFocusState private var restored: Int?
  @State private var confirm = false
  @State private var editing = false
  @State private var announced: String?
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  private var layout: AnyLayout {
    size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
  }
  private var line: LegCheck? { model.crossing.check(panel.current) }
  private var t: TripTiming { panel.timing }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if panel.loading {
        ProgressView("Finding local clocks…")
      } else if model.showingFuel, let row = panel.current {
        if let block = row.headline {
          let title = block.components(separatedBy: " · ").prefix(2).joined(separator: " · ")
          Label(title, systemImage: "minus.octagon.fill").bold()
            .accessibilityLabel(block)
            .foregroundStyle(Color(colors.danger)).accessibilityIdentifier("planned-block")
        }
        if row.limit?.canReview == false {
          Text("Return blocked at limit").bold().foregroundStyle(Color(colors.danger))
        }
        Button("Back to departures") { model.showingFuel = false }
        fuel(row)
      } else {

        if model.stretch == nil, let row = panel.current {
          summary(row)
        }
        steps
        if model.stretch == nil && model.strip.position != .collapsed {
          BoatChooser(
            model: model, colors: colors, boat: panel.version.boat, speed: panel.speed,
            width: panel.version.width, rate: $panel.rate,
            apply: { boat, speed, width in
              panel.applyBoat(boat, speed: speed, width: width)
            }, initiallyOpen: model.choosingBoat
          )
          .onAppear { model.choosingBoat = false }
          DisclosureGroup("Departure, speed, fuel rate, stay and deadline", isExpanded: $editing) {
            DepartureEditor(panel: panel, colors: colors).helmDates(model.recording.view.canMOB)
          }.frame(minHeight: 44)
        }
        if let row = panel.current {
          if let index = model.stretch {
            status(row)
            focused(index)
          } else {
            ForEach(model.strip.position.departureSections, id: \.self) { section in
              switch section {
              case .conditions: status(row)
              case .inspect: Button("Inspect schedule") { model.show(.inspection) }
              case .fuel:
                if let history = panel.revision { saved(history) }
                fuel(row)
              case .details:
                if model.strip.position == .list { day }
                detail(row)
              case .actions: actions(row)
              }
            }
          }
        } else {
          ProgressView("Checking this crossing…")
          if model.stretch != nil { Button("Back") { model.leaveStretch() } }
        }
        if model.stretch == nil {
          if let note = panel.message {
            Text(note)
            Button("Retry checks") { panel.reload(model.areas, board: model.board) }
          }
          Button("Cancel comparison") { model.endComparison() }
          Text(PortZone.credit).font(.subheadline)
        }
      }
    }.monospacedDigit()
      .helmSheet(
        model.recording,
        isPresented: Binding(
          get: { model.comparisonOffer != nil }, set: { if !$0 { model.comparisonOffer = nil } })
      ) {
        if let request = model.comparisonOffer {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              Text(
                request.weatherOnly
                  ? "Save these personal weather limits?"
                  : request.fuelOnly ? "Save this fuel correction?" : "Save this comparison?"
              ).font(
                .title2.bold())
              Text(request.summary ?? "").monospacedDigit()
              if request.fuelOnly || request.weatherOnly {
                Text("Keeps the saved forecast and any separate draft.")
              }
              Button(
                request.weatherOnly
                  ? "Save weather limits"
                  : request.fuelOnly ? "Save fuel correction" : "Save current comparison"
              ) {
                model.saveComparison(request)
              }
              .buttonStyle(critical).disabled(!panel.stillMatches(request))
              Button("Cancel") { model.comparisonOffer = nil }
            }.padding()
          }
          .presentationBackground(Color(colors.land))
          .foregroundStyle(Color(colors.ink))
          .buttonStyle(InstrumentButton(colors: colors))
        }
      }
      .onChange(of: panel.comparison?.id) { _, _ in
        if model.comparisonOffer != nil {
          model.comparisonOffer = nil
          model.saveMessage = "Readings changed · Check the current comparison before saving."
        }
      }
      .onChange(of: panel.version) { _, _ in
        if model.comparisonOffer != nil {
          model.comparisonOffer = nil
          model.saveMessage = "Inputs changed · Review and confirm again."
        } else {
          model.saveMessage = nil
        }
      }
      .onChange(of: panel.timing) { _, _ in
        model.comparisonOffer = nil
        model.saveMessage = nil
        if !model.sample { Task { await model.queue.cancelRefresh() } }
      }
      .onAppear {
        editing = t.knots == nil || panel.invalid
        if model.stretch == nil {
          restored = model.restoreStretch
          model.restoreStretch = nil
        }
      }
      .onChange(of: panel.loading) { _, loading in
        if !loading { editing = t.knots == nil || panel.invalid }
      }
      .onChange(of: panel.current?.headline) { before, after in
        if let after, after != before, after != announced {
          announced = after
          UIAccessibility.post(notification: .announcement, argument: after)
        }
      }
  }

  private func saved(_ entry: PassageRevision) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Saved · " + entry.selectedAt.chartTime).font(.headline)
      ForEach(Course.allCases, id: \.self) { course in
        let findings = entry.savedEstimates(course)
        ForEach(findings.indices, id: \.self) { index in
          let item = findings[index]
          Text(course.rawValue + " · Leg \(item.leg) · " + item.reason)
        }
      }
      if let old = entry.version.timing {
        Text(old.summary)
        Text(
          "Stop " + old.label(entry.schedule.arrival, atStop: true) + " · Leave "
            + old.label(entry.schedule.leave, atStop: true))
        Text("Home " + old.label(entry.schedule.home) + " · " + entry.schedule.marginLabel)
        Text("Leave by (travel time only) " + old.label(entry.schedule.limit, atStop: true))
        if entry.limitBlocked == true { Text("Return blocked at limit") }
      } else {
        Text("Untimed")
      }
      if let estimate = entry.estimate {
        Text("Saved fuel · " + (entry.version.boat.profile?.displayName ?? "Trip entries")).bold()
        Text(entry.version.boat.fuel.summary)
        Text(estimate.summary.replacingOccurrences(of: "Fuel to bring", with: "Saved total"))
      }
      Text("Historical notice text unavailable · Checks below use current saved detail").font(
        .subheadline)
      Divider()
    }
  }

  private var steps: some View {
    let rows = panel.rows
    let index = t.departure.flatMap { rows.firstIndex(of: $0) }
    return VStack(alignment: .leading, spacing: 8) {
      layout {
        Button {
          if let index, index > 0 { panel.clock.pick(rows[index - 1]) }
        } label: {
          Image(systemName: "chevron.left")
        }.accessibilityLabel("Previous departure").buttonStyle(critical).disabled((index ?? 0) <= 0)
        VStack(spacing: 0) {
          Text(panel.source + " · " + (t.homeZone ?? "Choose home clock")).font(.subheadline)
          Text(t.label(t.departure)).font(.title3.bold()).accessibilityIdentifier("departure-time")
        }.frame(maxWidth: .infinity)
        Button {
          if let index, index + 1 < rows.count { panel.clock.pick(rows[index + 1]) }
        } label: {
          Image(systemName: "chevron.right")
        }.accessibilityLabel("Next departure").buttonStyle(critical).disabled(
          index == nil || (index ?? 0) + 1 >= rows.count)
      }
      if model.strip.position != .collapsed, let index, rows.count > 1 {
        Slider(
          value: Binding(
            get: { Double(index) },
            set: { value in
              let i = Int(value.rounded())
              if rows.indices.contains(i) { panel.clock.pick(rows[i]) }
            }), in: 0...Double(rows.count - 1), step: 1
        ).frame(minHeight: 44)
          .accessibilityLabel("Departure, home time").accessibilityValue(t.label(t.departure))
      }
    }
  }

  @ViewBuilder private func summary(_ row: DeparturePreview) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let headline = row.headline {
        let title = headline.components(separatedBy: " · ").prefix(2).joined(separator: " · ")
        Label(title, systemImage: "minus.octagon.fill")
          .foregroundStyle(Color(colors.danger)).bold().accessibilityLabel(headline)
          .accessibilityIdentifier("planned-block")
      }
      if row.limit?.canReview == false {
        Label("Return blocked at limit", systemImage: "minus.octagon.fill")
          .foregroundStyle(Color(colors.danger)).bold().accessibilityIdentifier("limit-block")
      }
      if let sea = panel.sea, let pair = panel.pair {
        let summary = sea.summary(pair, timing: row.timing, limit: panel.atLimit)
        let source =
          panel.comparison?.saved == nil ? "" : panel.savedReadings ? "Saved · " : "Latest · "
        Text(verbatim: source + summary.home)
          .font(.system(.subheadline, design: .rounded, weight: .semibold))
          .accessibilityIdentifier("return-seas")
        if row.schedule.margin != nil {
          Text(
            "Planned Home " + row.timing.crossingTime(row.schedule.home) + " · "
              + row.schedule.marginLabel
          )
          .bold().accessibilityIdentifier("return-margin")
        }
        if !summary.gaps.isEmpty {
          DisclosureGroup {
            ForEach(summary.gaps, id: \.self) { gap in Text(verbatim: gap) }
          } label: {
            Label(
              "Forecast gaps · "
                + summary.gaps.map { $0.components(separatedBy: " · ")[0] }.joined(separator: ", "),
              systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(Color(colors.unknown)).frame(minHeight: 48)
          }.accessibilityIdentifier("crossing-gaps")
        }
      }
    }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private func status(_ row: DeparturePreview) -> some View {
    let schedule = row.schedule
    if let headline = row.headline {
      Label(headline, systemImage: "minus.octagon.fill").font(.headline).foregroundStyle(
        Color(colors.danger)
      )
      if !row.back.canReview, let outward = row.out.issues.first(where: { $0.blocking }),
        !row.back.path.isEmpty
      {
        Text("Outward · Leg \(outward.leg) · " + t.label(outward.entry) + " · " + outward.caption)
      }
      Text("Hypothetical times · Review on hold")
    }
    if model.stretch == nil {
      ForEach([Crossing.back, .out, .limit], id: \.self) { side in
        if let check = side.check(row),
          let index = check.issues.firstIndex(where: { $0.kind == .stop })
            ?? check.issues.firstIndex(where: { $0.blocking })
        {
          Button("View " + side.rawValue + " · " + check.issues[index].caption) {
            model.frameStretch(side, index, projection)
          }.buttonStyle(critical)
        }
      }
      if model.strip.position != .collapsed { refreshControls(row) }
      CrossingStrip(model: model, panel: panel, row: row, projection: projection, colors: colors)
    }
    if row.past || (t.departure ?? .distantFuture) < model.board.now {
      Text("Past · Historical checks incomplete · Draft only")
    }
    if let repair = schedule.repair { Label(repair, systemImage: "arrow.triangle.branch") }
    if let home = schedule.home,
      model.stretch != nil || model.strip.position != .collapsed || schedule.margin == nil
    {
      Text("Home " + t.label(home)).font(.title2.bold())
      if let margin = schedule.margin {
        DeadlineLine(margin: margin, colors: colors)
        Text("Planned · " + schedule.marginLabel + " · Deadline " + t.label(t.deadline)).bold()
      }
    }
    if let limit = schedule.limit {
      if model.stretch != nil, row.limit?.canReview == false {
        Label("Return blocked at limit", systemImage: "minus.octagon.fill").accessibilityIdentifier(
          "limit-block"
        ).foregroundStyle(
          Color(colors.danger))
      }
      Text("Leave by (travel time only) " + t.label(limit, atStop: true))
      if let arrival = schedule.arrival, limit < arrival {
        Text("Limit before arrival")
      } else if let leave = schedule.leave, limit < leave {
        Text("Limit before planned leave")
      }
    }
    Text(row.clearanceSummary).foregroundStyle(
      Color(colors.unknown)
    ).font(.subheadline.bold())
  }

  @ViewBuilder private func refreshControls(_ row: DeparturePreview) -> some View {
    layout {
      Button {
        model.refreshTrip()
      } label: {
        Label(model.checkingTrip ? "Checking…" : "Refresh", systemImage: "arrow.clockwise").frame(
          minHeight: 48)
      }.disabled(!model.canRefresh || model.checkingTrip)
        .accessibilityIdentifier("refresh-comparison")
      if let offer = try? panel.weatherCorrection() {
        Button("Save weather limits") { model.comparisonOffer = offer }
          .buttonStyle(critical).disabled(model.sample || model.failedSave || model.savingReview)
      }
      if panel.canSaveComparison {
        Button("Save current comparison") { model.proposeComparison() }
          .disabled(model.sample || model.failedSave || model.savingReview)
          .accessibilityIdentifier("save-comparison")
      }
    }
    if let message = model.saveMessage { Text(message).bold() }
    // Resolve notices and chart age on the current clock, even with polling off.
    let ids = row.out.areaIDs.union(row.back.areaIDs)
    DisclosureGroup("Warning, forecast and map checks") {
      ForEach(model.checkResults.indices, id: \.self) { index in
        Text(model.checkResults[index])
      }
      ForEach(model.areas.filter { ids.contains($0.id) }) { area in
        Text(area.name).font(.headline)
        ForEach(model.board.summary([area.id]).checks, id: \.family) { check in
          Text(check.family.rawValue + " · " + check.status).bold()
          BulletinDates(check: check, now: model.board.now)
        }
        Text(area.release.summary(at: model.board.now))
      }
    }.frame(minHeight: 44)
    AutomaticChecks(model: model)
  }

  private func length(_ nm: Double?, _ seconds: Double?) -> String {
    let length = nm.map { String(format: "%.3f NM", $0) } ?? "—"
    return length
      + (seconds.map { String(format: " · %.2f min", $0 / 60) } ?? " · Duration unknown")
  }

  @ViewBuilder private func fuel(_ row: DeparturePreview) -> some View {
    if panel.revision != nil { Text("Temporary calculation").font(.headline) }
    FuelSummary(row: row, inputs: $panel.fuel, colors: colors, expanded: $model.showingFuel).id(
      "fuel-details")
    if panel.canCorrectFuel {
      Button("Save fuel correction") { model.proposeComparison(fuelOnly: true) }
        .buttonStyle(critical).disabled(model.sample || model.failedSave || model.savingReview)
    }
  }

  @ViewBuilder private func detail(_ row: DeparturePreview) -> some View {
    let s = row.schedule
    Text("Outward · " + length(s.outNM, s.outSeconds)).bold()
    Text("At stop " + t.label(s.arrival, atStop: true))
    Text("Leave " + t.label(s.leave, atStop: true))
    Text("Return · " + length(s.homeNM, s.homeSeconds)).bold()
    if let gap = s.margin { Text(String(format: "Home margin %+.2f seconds", gap)) }
    Text(row.version.width.reading)
    Text("One average speed over ground · 1 NM = 1,852 m · No wind, current or extra delays").font(
      .subheadline)
    if (panel.hasDraft || panel.revision != nil) && !panel.trip.outbound.isEmpty {
      layout {
        if panel.hasDraft { Button("Draft") { panel.switchToSelected(false) } }
        Button("Selected") { panel.switchToSelected(true) }
      }
    }
    if !panel.trip.revisions.isEmpty {
      DisclosureGroup("History") {
        ForEach(panel.trip.revisions.reversed()) { item in
          let title = item.version.boat.profile?.displayName ?? "Trip entries"
          Button(item.selectedAt.chartTime + " · " + title + " · " + item.version.boat.fuel.summary)
          {
            panel.switchToHistory(item)
          }
        }
      }.frame(minHeight: 44)
    }
    if let saved = panel.trip.selectedTime {
      Button("Saved departure · " + saved.label(saved.departure)) {
        if let date = saved.departure {
          panel.clock.changeDay(TideClock(panel.clock.zone).wall(date))
          panel.clock.pick(date)
        }
      }
    }
    if panel.detour != nil {
      layout {
        Button("Original") { panel.showSuggestion(false) }
        Button("Suggestion") { panel.showSuggestion(true) }
        Button("Dismiss") { panel.cancelSearch() }
      }
      if let before = panel.focus, let after = panel.detour {
        Text("Original · " + (panel.showingDetour ? before : row).estimate.summary)
        Text("Suggestion · " + (panel.showingDetour ? row : after).estimate.summary)
        Text("Home " + t.label(before.schedule.home) + " → " + t.label(after.schedule.home))
        Text("Limit " + t.label(before.schedule.limit) + " → " + t.label(after.schedule.limit))
      }
    }
    layout {
      ForEach(Crossing.allCases, id: \.self) { side in
        Button(side.rawValue) {
          model.crossing = side
          if side != .out { panel.showLimit(side == .limit) }
        }
        .disabled(side.check(row)?.path.isEmpty != false)
        .accessibilityAddTraits(model.crossing == side ? .isSelected : [])
      }
    }
    if let line {
      Text(model.crossing.rawValue + " · " + String(line.issues.count) + " stretches").font(
        .headline)
      ForEach(line.issues.indices, id: \.self) { i in
        let finding = line.issues[i]
        Button {
          model.frameStretch(model.crossing, i, projection)
        } label: {
          Label(
            caption(finding),
            systemImage: finding.kind == .stop ? "minus.octagon.fill" : "line.diagonal.dashed")
        }.accessibilityFocused($restored, equals: i)
      }
      ForEach(line.unplaced.indices, id: \.self) { n in Text("Unplaced · " + line.unplaced[n]) }
      DisclosureGroup("Ordered points") {
        let turns = row.version.turns[model.crossing == .out ? .out : .home] ?? []
        ForEach(line.path.indices, id: \.self) { i in
          Button(
            "\(i+1) · " + (turns.contains(i) ? "Suggested" : "Required") + " · "
              + line.path[i].minutes
          ) {
            model.pan(line.path[i])
          }
        }
      }.frame(minHeight: 44)
    }
  }

  private func caption(_ item: LegIssue) -> String {
    var text = model.crossing.rawValue + " · Leg \(item.leg) · " + item.caption
    if let entry = item.entry { text += " · " + t.label(entry) }
    if let exit = item.exit, exit != item.entry { text += " → " + t.label(exit) }
    if let notice = model.board.passageNotices.first(where: { $0.id == item.source }) {
      let minutes = model.board.now.timeIntervalSince(notice.downloaded) / 60
      text +=
        minutes >= 0
        ? String(format: " · Received %.0f min ago", floor(minutes)) : " · Check device time"
    }
    return text
  }

  @ViewBuilder private func focused(_ index: Int) -> some View {
    if let line, line.issues.indices.contains(index) {
      let issue = line.issues[index]
      Text(caption(issue)).font(.headline)
      layout {
        Button("Previous") { model.frameStretch(model.crossing, index - 1, projection) }.disabled(
          index == 0)
        Button("Next") { model.frameStretch(model.crossing, index + 1, projection) }.disabled(
          index + 1 == line.issues.count)
      }
      if issue.isEstimate && model.crossing != .limit, let row = panel.current {
        actions(row)
      }
      if (issue.blocking || issue.shortfall) && model.crossing != .limit {
        Button("Suggest for leg \(issue.leg)") {
          panel.search(model.crossing == .out ? .out : .home, leg: issue.leg)
          model.leaveStretch()
        }
      }
    } else {
      Text("Stretch changed · Check the new findings")
    }
    Button("Back") { model.leaveStretch() }.buttonStyle(critical)
  }

  @ViewBuilder private func actions(_ row: DeparturePreview) -> some View {
    if panel.searching {
      ProgressView("Searching at crossing times…")
      Button("Cancel search") { panel.cancelSearch(clear: false) }
    } else {
      layout {
        Button("Suggest") {
          model.crossing = .out
          panel.search(.out)
        }
        Button("Suggest return") {
          model.crossing = .back
          panel.search(.home)
        }
      }
      Button("Use in draft") {
        if panel.replacing { confirm = true } else { model.applyDeparture(row) }
      }.buttonStyle(critical).disabled(panel.invalid || model.failedSave)
        .helmDialog(
          model.recording, "Replace draft paths, timing, boat and fuel?", isPresented: $confirm
        ) {
          Button("Replace draft") {
            confirm = false
            model.applyDeparture(row)
          }
        }
    }
  }

  private var day: some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          Text("Latest · Planned departures").font(.headline)
          ForEach(panel.rows, id: \.self) { date in
            Button {
              panel.clock.pick(date)
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text(t.label(date)).bold()
                if let row = panel.results[date] {
                  if let block = row.headline { Text(block + " · Hypothetical") }
                  if date < model.board.now { Text("Past · Historical checks incomplete") }
                  if let anchor = panel.landmark {
                    DayCrossing(panel: panel, row: row, anchor: anchor)
                  }
                  DayWeather(panel: panel, row: row)
                  if let gap = row.schedule.repair { Text(gap) }
                  Text("Home " + t.label(row.schedule.home) + " · " + row.schedule.marginLabel)
                  if let gap = row.back.issues.first(where: { $0.source == "navigation-check" }) {
                    Text(gap.reason)
                  }
                  if row.limit?.canReview == false { Text("Return blocked at limit") }
                  Text(row.clearanceSummary).font(.subheadline)
                } else {
                  Text("Checking…")
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(date).accessibilityAddTraits(t.departure == date ? .isSelected : [])
          }
        }
      }.frame(height: size.isAccessibilitySize ? 420 : 300)
        .onChange(of: t.departure, initial: true) { _, date in
          if let date { reader.scrollTo(date, anchor: .center) }
        }
    }
  }
}

struct DeadlineLine: View {
  let margin: Double
  let colors: ChartColors
  var body: some View {
    Canvas { context, size in
      let limit = size.width / 2
      let arrival = limit - max(-1, min(1, margin / 10800)) * (limit - 10)
      var rule = Path()
      rule.move(to: CGPoint(x: limit, y: 0))
      rule.addLine(to: CGPoint(x: limit, y: 26))
      rule.move(to: CGPoint(x: limit, y: 13))
      rule.addLine(to: CGPoint(x: arrival, y: 13))
      context.stroke(rule, with: .color(Color(colors.ink)), lineWidth: 3)
      context.fill(
        Path(ellipseIn: CGRect(x: arrival - 6, y: 7, width: 12, height: 12)),
        with: .color(Color(margin < 0 ? colors.danger : colors.track)))
    }.frame(height: 26).accessibilityHidden(true)
  }
}

private struct DepartureEditor: View {
  @Bindable var panel: DeparturePanel
  let colors: ChartColors
  @State private var query = ""
  @State private var stopQuery = ""
  @State private var editingHome = false
  @State private var editingStop = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      let clock = panel.clock
      let input = panel.timing
      clockChanges
      if clock.zone == nil {
        Text("Choose a home clock before dating this trip.")
        if let zone = panel.previous?.homeZone {
          Button("Keep " + zone) { panel.clock.zone = zone }
        }
        ForEach(panel.homes, id: \.self) { zone in
          Button(
            zone + " · "
              + TideClock(zone).instants(for: clock.departure).map(\.chartTime).joined(
                separator: " / ")
          ) { panel.clock.zone = zone }
        }
      }
      zonePicker(false)
      zonePicker(true)
      DatePicker(
        "Trip day",
        selection: Binding(get: { panel.clock.departure }, set: { panel.clock.changeDay($0) }),
        displayedComponents: .date
      )
      .frame(minHeight: 44)
      DatePicker(
        "Departure", selection: $panel.clock.departure, displayedComponents: .hourAndMinute
      ).frame(minHeight: 44)
      choices(clock.departure, deadline: false)
      Text("Average speed over ground (kn)").font(.subheadline).accessibilityHidden(true)
      TextField("Optional", text: $panel.speed).accessibilityLabel(
        "Average speed over ground in knots"
      )
      .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(minHeight: 44)
      if !panel.speed.isEmpty && input.knots == nil {
        Text("Enter a positive speed in knots.").foregroundStyle(Color(colors.danger))
      }
      FuelRate(rate: $panel.rate, colors: colors)
      TextField("Stay (minutes)", text: $panel.stay).accessibilityLabel("Elapsed stay in minutes")
        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(minHeight: 44)
      if !panel.stay.isEmpty && input.stay == nil {
        Text("Enter zero or more minutes.").foregroundStyle(Color(colors.danger))
      }
      Button("Stay 3 h") { panel.stay = "180" }
      if let value = clock.deadline {
        DatePicker(
          "Home deadline",
          selection: Binding(
            get: { panel.clock.deadline ?? value }, set: { panel.clock.deadline = $0 })
        )
        .frame(minHeight: 44)
        choices(value, deadline: true)
        Button("Clear deadline") { panel.clock.deadline = nil }
      } else {
        Button("Set home deadline · 20:00 on trip day") { panel.clock.deadline = clock.day + 72000 }
      }
    }.environment(\.timeZone, .gmt).environment(\.locale, Locale(identifier: "en_GB"))
  }

  @ViewBuilder private var clockChanges: some View {
    if let old = panel.previous, old.homeZone != panel.clock.zone {
      let updated = panel.timing
      let oldDeparture = old.departure?.chartTime ?? "—"
      let newDeparture = updated.departure?.chartTime ?? "Choose clock"
      let oldDeadline = old.deadline?.chartTime ?? "—"
      let newDeadline = updated.deadline?.chartTime ?? "—"
      Text("Previous home · " + old.summary)
      Text(verbatim: "Departure \(oldDeparture) → \(newDeparture)")
      Text(verbatim: "Deadline \(oldDeadline) → \(newDeadline)")
    }
  }

  private func zonePicker(_ stop: Bool) -> some View {
    let title =
      stop
      ? "Stop labels · " + (panel.stopZone ?? "Unknown")
      : "Home clock · " + (panel.clock.zone ?? "Unknown")
    return DisclosureGroup(title, isExpanded: stop ? $editingStop : $editingHome) {
      TextField("Find time zone", text: stop ? $stopQuery : $query).textFieldStyle(.roundedBorder)
        .frame(minHeight: 44)
      let search = stop ? stopQuery : query
      let names = search.isEmpty ? (stop ? panel.stops : panel.homes) : PortZone.search(search)
      ForEach(names, id: \.self) { name in
        Button(name) {
          if stop {
            panel.stopZone = name
            editingStop = false
          } else {
            panel.clock.zone = name
            editingHome = false
          }
        }
      }
    }.frame(minHeight: 44)
  }

  @ViewBuilder private func choices(_ fields: Date, deadline: Bool) -> some View {
    let times = panel.clock.resolve(fields)
    if panel.clock.zone != nil {
      if times.isEmpty {
        Text("This minute does not exist. Choose another time.").foregroundStyle(
          Color(colors.danger))
      } else if times.count > 1 {
        Text("Repeated minute · Choose the UTC offset")
        ForEach(times, id: \.self) { time in
          Button(panel.timing.label(time) + " · " + time.chartTime) {
            panel.clock.pick(time, deadline: deadline)
          }.accessibilityAddTraits(
            (deadline ? panel.clock.limit : panel.clock.instant) == time ? .isSelected : [])
        }
      }
    }
  }
}
