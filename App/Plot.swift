import Coast
import SwiftUI

enum PlotTool: String {
  case chart = "Chart"
  case log = "Library"
  case new = "Plan"
  case measure = "Measure"
  case mark = "Waypoint"
  case passage = "Passage"
}

enum PointEdit {
  case append
  case move(Int)
  case insert(Int)
  var label: String {
    switch self {
    case .append: "Add"
    case .move(let i): "Move point \(i+1)"
    case .insert(let i): "Insert before \(i+1)"
    }
  }
}

extension Geodesic {
  var reading: String {
    String(
      format: "%.3f NM · %05.1f° true", nm,
      (bearing * 10).rounded().truncatingRemainder(dividingBy: 3600) / 10)
  }
}

struct PlotSheet: View {
  @Bindable var model: ChartModel
  let projection: ChartProjection
  let colors: ChartColors
  @Environment(\.dynamicTypeSize) private var size
  @AccessibilityFocusState private var restored: Int?
  @State private var remove = false
  @State private var editingWidth = false
  @State private var beamEdited = false
  @State private var beam = ""
  @State private var extra = ""
  private var rows: AnyLayout {
    size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
  }
  private var book: Personal { model.personal }
  private var aim: Point { projection.center }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  private var titleEntry: some View {
    TextField("Name", text: $model.workingName).textFieldStyle(.roundedBorder).frame(minHeight: 44)
  }
  private var precise: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("WGS84 · Degrees and minutes").font(.subheadline)
      TextField("40 30.000 N 014 15.000 E", text: $model.coordinate, axis: .vertical)
        .autocorrectionDisabled().textFieldStyle(.roundedBorder).monospacedDigit().frame(
          minHeight: 44)
      Button("Use crosshair") {
        model.original = aim
        model.coordinate = aim.minutes
      }
    }
  }
  private func position(_ use: (Point) -> Void) {
    guard let p = Point(minutes: model.coordinate, original: model.original) else {
      model.plotMessage =
        "Use N or S and E or W. Minutes must be below 60. Example 40 30.000 N 014 15.000 E."
      return
    }
    use(p)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if model.failedSave {
        Label(
          "Changes in memory only. Keep this window open.", systemImage: "exclamationmark.triangle")
        Button("Retry save") { model.updateBook { _ in } }
      }
      if let error = model.plotMessage { Text(error).foregroundStyle(Color(colors.danger)) }
      if model.tool == .log && model.recording.ready {
        TripLibrary(model: model, recorder: model.recording)
      }
      if model.libraryReady {
        switch model.tool {
        case .chart:
          rows {
            Button("Measure") { model.enter(.measure) }
            Button("Library") { model.enter(.log) }
          }
          Button("Save waypoint") { model.saveMark(at: aim) }
          Button("Plan from here") { model.begin([aim]) }
        case .new:
          Button("Change destination") { model.compareStops(projection) }
          titleEntry
          BoatLibrary(model: model, colors: colors)
          Text("\(model.seed.count) starting points · Outward")
          Button("Create passage") {
            model.updateBook { try $0.start(model.workingName, points: model.seed) }
            if model.plotMessage == nil { model.enter(.passage) }
          }.buttonStyle(critical)
        case .mark:
          titleEntry
          precise
          Button(model.waypoint == nil ? "Save waypoint" : "Save changes") {
            position { p in
              model.updateBook {
                try $0.mark(id: model.waypoint?.id, name: model.workingName, position: p)
              }
              if model.plotMessage == nil { model.enter(model.previousTool) }
            }
          }.buttonStyle(critical)
          if let mark = model.waypoint {
            Button("Remove waypoint") {
              model.updateBook { $0.waypoints.removeAll { $0.id == mark.id } }
              model.enter(.log)
            }
          }
          Button("Cancel") { model.enter(model.previousTool) }
        case .log: library
        case .measure: measure
        case .passage:
          if let trip = book.current { passage(trip) }
        }
        if model.tool != .chart && model.tool != .mark && model.departures == nil {
          Button("Back to chart") {
            if book.current != nil { model.updateBook { $0.openPassage(nil) } }
            model.enter(.chart)
          }
        }
      } else {
        Text("Personal library unavailable")
      }
    }.disabled(model.savingReview)
      .onAppear {
        if model.tool == .passage, model.issueIndex == nil, let n = model.focusReturn {
          restored = n
          model.focusReturn = nil
        }
      }
  }

  private var library: some View {
    VStack(alignment: .leading, spacing: 8) {
      BoatLibrary(model: model, colors: colors)
      Text("Passages").font(.headline)
      ForEach(book.plans) { trip in
        Button(trip.name + (trip.hasDraft(.out) || trip.hasDraft(.home) ? " · Draft" : "")) {
          model.updateBook { $0.openPassage(trip.id) }
          model.enter(.passage)
          if let p = trip.path(.out).first { model.pan(p) }
        }
      }
      Text("Waypoints").font(.headline)
      ForEach(book.waypoints) { mark in
        Button(mark.title + " · " + mark.position.minutes) {
          model.pan(mark.position)
          model.saveMark(at: mark.position, existing: mark)
        }
        Button("Plan from " + mark.title) { model.begin([mark.position]) }
      }
    }
  }

  private var measure: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(String(format: "Total %.3f NM", model.ruler.nm)).font(.title2.bold()).monospacedDigit()
      Text("Ruler only · Coverage unchecked")
      rows {
        Button("Add point") {
          model.plotMessage = model.ruler.add(aim) ? nil : "Move away from the last point."
        }.buttonStyle(critical)
        Button("Remove last") { model.ruler.removeLast() }
        Button("Clear") { model.ruler.clear() }
      }
      ForEach(Array(model.ruler.legs.enumerated()), id: \.offset) { i, leg in
        Button("Leg \(i+1) · " + leg.reading) { model.ruler.selected = i }
          .accessibilityAddTraits(model.ruler.selected == i ? .isSelected : [])
      }
      if let offset = model.ruler.project(aim), let i = model.ruler.selected {
        Text("On leg \(i+1) · " + offset.point.minutes)
        Text(
          String(format: "%.1f m along · %.1f m ", offset.along, abs(offset.lateral))
            + (abs(offset.lateral) < 0.05 ? "on line" : offset.lateral > 0 ? "starboard" : "port"))
        if abs(offset.beyond) > 0.05 {
          Text(
            String(format: "%.1f m ", abs(offset.beyond))
              + (offset.beyond < 0 ? "before start" : "past end"))
        }
      }
      Button("Convert whole line to passage") { model.begin(model.ruler.points) }.disabled(
        model.ruler.points.count < 2)
    }
  }

  @ViewBuilder private func stopReadout(_ stop: StopLink) -> some View {
    Text(stop.label).font(.system(.title3, design: .rounded, weight: .semibold))
    Text("Place · " + stop.place.minutes).monospacedDigit()
    Text("Boat · " + stop.water.minutes).monospacedDigit()
    if model.finder.index != nil {
      if let listing = model.listing(stop.id) {
        if listing.name != stop.label || listing.point != stop.place {
          Text("Listing changed · Saved name and position kept")
        }
      } else {
        Text("Listing unavailable · Saved name and position kept")
      }
    }
  }

  @ViewBuilder private func passage(_ trip: Voyage) -> some View {
    let side = book.direction
    let points = book.path
    if let panel = model.departures {
      DepartureSheet(model: model, panel: panel, projection: projection, colors: colors)
    } else if model.searching {
      ProgressView("Searching saved water…")
      Button("Cancel") { model.cancelSearch() }.buttonStyle(critical)
    } else if let suggestion = model.suggestion {
      comparison(trip, suggestion)
    } else if editingWidth {
      widthEditor
    } else if let move = model.stopMove {
      stopReadout(move.stop)
      Text("Keep this stop at the new boat point? The route still needs review.")
      Button("Reconfirm water point") { model.finishStopMove(keep: true) }.buttonStyle(critical)
      Button("Detach label and keep ordinary point") { model.finishStopMove(keep: false) }
      Button("Cancel") {
        model.stopMove = nil
        model.plotMessage = nil
      }
    } else if let next = model.proposed {
      Text("Shared endpoint · Outward and Return").font(.headline)
      ForEach(Course.allCases, id: \.self) { course in
        let path = trip.path(course)
        let start = path.first?.minutes ?? "—"
        let end = path.last?.minutes ?? "—"
        Text(verbatim: "\(course.rawValue) · \(start) → \(end)")
      }
      let start = next.first?.minutes ?? "—"
      let end = next.last?.minutes ?? "—"
      Text(verbatim: "Change \(side.rawValue) to \(start) → \(end)")
      Button("Update both drafts") { model.revise(next, shared: .both) }
      Button("Keep other as disconnected draft") { model.revise(next, shared: .disconnect) }
      Button("Cancel") { model.proposed = nil }
    } else {
      Text(
        side.rawValue
          + (trip.hasDraft(side) || (trip.paired && trip.hasDraft(side.other))
            ? " · Draft" : " · Selected")
      ).font(.headline)
      if let stop = trip.stop { stopReadout(stop) }
      if let selected = trip.selectedStop, trip.stop != selected {
        Text("Selected stop · " + selected.label + " · " + selected.water.minutes).monospacedDigit()
      }
      if !trip.path(.home).isEmpty && !trip.connected {
        Label("Disconnected · Endpoints differ", systemImage: "arrow.triangle.branch")
      }
      if let failure = model.failure {
        recovery(failure)
      }
      if model.issueIndex == nil {
        Button {
          model.openSearch(projection)
        } label: {
          Label("Search places", systemImage: "magnifyingglass")
        }.disabled(model.searching || model.failedSave)
        Button("Change destination") { model.compareStops(projection) }
          .buttonStyle(critical).disabled(model.searching || model.failedSave)
        PassageBoatEditor(model: model, trip: trip, colors: colors)
        if !trip.path(.out).isEmpty {
          Button("Choose boat") { model.startComparison(chooseBoat: true) }
          Button("Compare departures") { model.startComparison() }.buttonStyle(critical)
        }
        if !trip.revisions.isEmpty {
          DisclosureGroup("Selected history · \(trip.revisions.count)") {
            ForEach(trip.revisions.reversed()) { revision in
              Button(
                revision.selectedAt.chartTime + " · "
                  + (revision.version.timing?.summary ?? "Untimed")
              ) {
                model.startComparison(revision)
              }
            }
          }.frame(minHeight: 44)
        }
        if let pair = model.displayed?.preview {
          if let warning = pair.headline {
            Text(warning).foregroundStyle(Color(colors.danger))
            Text("Hypothetical times · Review on hold")
          }
          Text(pair.timing.summary)
          Text(pair.clearanceSummary)
          Text("Home " + pair.timing.label(pair.schedule.home) + " · " + pair.schedule.marginLabel)
          if pair.limit?.canReview == false { Text("Return blocked at limit") }
        }
        rows {
          if points.count >= 2 {
            Button("Suggest") { model.suggest(.whole, in: projection) }
              .buttonStyle(critical).disabled(model.failedSave)
          }
          Button("Passage width") {
            beamEdited = false
            beam = trip.width.beam.map { String($0) } ?? ""
            extra = trip.width.extra.map { String($0) } ?? ""
            editingWidth = true
          }
        }
        Text(trip.width.reading).monospacedDigit()
        if trip.width != trip.selectedWidth && (!trip.outbound.isEmpty || !trip.home.isEmpty) {
          Text("Selected · " + trip.selectedWidth.reading).font(.subheadline)
        }
      }
      summary(trip)
      rows {
        Button(model.editPoint.label) { model.place(aim) }.buttonStyle(critical)
        Button("Undo") {
          model.leaveIssue()
          model.editPoint = .append
          model.updateBook { $0.undo() }
        }.disabled(!trip.canUndo(side))
        Button("Save waypoint") { model.saveMark(at: aim) }
      }
      if case .append = model.editPoint {
      } else {
        Button("Cancel placement") { model.editPoint = .append }
      }
      Text(aim.minutes).monospacedDigit()
      DisclosureGroup("Inspect at crosshair") {
        let features = model.snapshot.matches(
          aim, tolerance: model.snapshot.span * 22 / projection.width)
        if features.isEmpty { Text("No chart object here") }
        ForEach(features) { feature in
          Text(feature.title).font(.headline)
          Text((feature.facts + feature.chartFacts).joined(separator: " · "))
        }
      }.frame(minHeight: 44)
      if let edge = model.previewLeg { Text("Preview · " + edge.reading).monospacedDigit() }
      DisclosureGroup("Precise position") {
        precise
        Button("Aim at position") {
          position {
            model.pan($0)
            model.plotMessage = nil
          }
        }
      }.frame(minHeight: 44)
      if !book.waypoints.isEmpty {
        DisclosureGroup("Aim at waypoint") {
          ForEach(book.waypoints) { mark in
            Button(mark.title + " · " + mark.position.minutes) { model.pan(mark.position) }
          }
        }.frame(minHeight: 44)
      }
      if trip.path(.home).isEmpty && trip.hasDraft(.home) && side == .out {
        Button("Repair return · Start at stop") { addReturn(false) }
      } else if !trip.path(.home).isEmpty || trip.hasDraft(.home) {
        Button("Open " + side.other.rawValue) {
          model.leaveIssue()
          model.updateBook { $0.openPassage(trip.id, side.other) }
          model.enter(.passage)
        }
      } else if points.count >= 2 && side == .out {
        DisclosureGroup("Add return") {
          Button("Suggest return") { model.suggest(.newReturn, in: projection) }
            .buttonStyle(critical).disabled(model.failedSave)
          Button("Start at stop") { addReturn(false) }
          Button("Reverse as unchecked draft") { addReturn(true) }
        }.frame(minHeight: 44)
      }
      ForEach(points.indices, id: \.self) { i in pointRow(points, i) }
      if trip.hasDraft(side) {
        Button(trip.paired ? "Discard both drafts" : "Discard draft") {
          model.leaveIssue()
          model.updateBook { $0.discard() }
          model.enter(model.personal.current == nil ? .log : .passage)
        }
      }
      Button("Remove passage") { remove = true }.disabled(
        !trip.activeAreas.isEmpty || model.recording.view.active?.guidance?.route.planID == trip.id
      )
      .helmDialog(model.recording, "Remove this passage and its drafts?", isPresented: $remove) {
        Button("Remove passage", role: .destructive) {
          remove = false
          model.updateBook { $0.removePassage() }
          model.enter(.log)
        }
      }
    }
  }

  private func addReturn(_ reverse: Bool) {
    model.leaveIssue()
    model.updateBook { try $0.addReturn(reverse: reverse) }
    model.enter(.passage)
    if let p = model.personal.path.last { model.pan(p) }
  }

  private func pointRow(_ points: [Point], _ i: Int) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      if i > 0, let leg = Geodesic(points[i - 1], points[i]) {
        Text("Leg \(i) → " + leg.reading).font(.headline.monospacedDigit())
      }
      let role =
        book.current?.generated(book.direction).contains(i) == true ? "Suggested turn" : "Required"
      Button("Point \(i+1) · " + role + " · " + points[i].minutes) { model.pan(points[i]) }
      DisclosureGroup("Point options · \(i+1)") {
        rows {
          Button("Move") {
            model.editPoint = .move(i)
            model.pan(points[i])
          }
          Button("Insert before") {
            model.editPoint = .insert(i)
            model.pan(points[i])
          }
          Button("Remove") { model.revise(Array(points.prefix(i) + points.dropFirst(i + 1))) }
        }
        rows {
          if i > 0 {
            Button("Earlier") {
              var p = points
              p.swapAt(i, i - 1)
              model.revise(p, reorderedFrom: i)
            }
          }
          if i + 1 < points.count {
            Button("Later") {
              var p = points
              p.swapAt(i, i + 1)
              model.revise(p, reorderedFrom: i)
            }
          }
          Button("Save waypoint") { model.saveMark(at: points[i]) }
        }
      }.frame(minHeight: 44)
    }
  }

  @ViewBuilder private func summary(_ trip: Voyage) -> some View {
    if let result = model.displayed {
      let check = result.active
      let stops = check.issues.indices.filter { check.issues[$0].blocking }
      let total = check.distanceNM
      Text(String(format: "%.3f NM", total)).font(.title2.bold()).monospacedDigit()
      if let i = model.issueIndex, check.issues.indices.contains(i) {
        let issue = check.issues[i]
        Text("Leg \(issue.leg) · \(i+1) of \(check.issues.count)").font(.headline)
        if issue.isEstimate { Text(issue.crossingLabel).monospacedDigit() }
        Text(verbatim: issue.caption).monospacedDigit().fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, 6).foregroundStyle(Color(colors.ink)).background(Color(colors.land))
          .accessibilityLabel(issue.spoken).id("issue-caption")
          .accessibilityIdentifier("issue-focus")
        if let visit = check.encounters.first(where: { $0.indices.contains(i) }) {
          Text(result.direction.rawValue + " · Limiting · " + visit.title).bold()
          ForEach(visit.indices.filter { $0 != i }, id: \.self) { part in
            let item = check.issues[part]
            Text("Leg \(item.leg) · " + item.crossingLabel + " · " + item.reason)
              .monospacedDigit()
          }
          if visit.remaining <= 0 {
            let pending = result.pendingEstimates.contains(visit.limiting)
            if model.suggestion != nil {
              Text("Preview · Decisions available in the draft")
              if model.showingSuggestion {
                Button("Use in draft") { model.useSuggestion() }.buttonStyle(critical)
              }
            } else {
              Text(pending ? "Decision pending" : "Acknowledged · Shortfall remains").bold()
                .foregroundStyle(Color(colors.ink)).background(Color(colors.land))
              if pending && check.canReview && result.canDecide {
                Button("Acknowledge this estimate") { model.acknowledge(visit.limiting) }
                  .buttonStyle(critical).disabled(model.failedSave)
              } else if !check.canReview {
                Text("Resolve blocks in this direction first")
              }
              if let next = result.pendingEstimates.first(where: { $0 > visit.limiting })
                ?? result.pendingEstimates.first(where: { $0 != visit.limiting })
              {
                Button("Next pending estimate") { model.walk(next, projection) }
              }
            }
          }
        }
        rows {
          Button("Previous") {
            if let n = result.step(from: i, by: -1) { model.walk(n, projection) }
          }.disabled(i == 0)
          Button("Next") { if let n = result.step(from: i, by: 1) { model.walk(n, projection) } }
            .disabled(i + 1 == check.issues.count)
          Button("Back") { model.leaveIssue() }
        }
        if model.suggestion == nil {
          if issue.blocking || issue.shortfall {
            Button("Suggest for leg \(issue.leg)") {
              model.suggest(.leg(issue.leg), in: projection)
            }
            .buttonStyle(critical).disabled(model.failedSave)
            Button("Suggest whole direction") { model.suggest(.whole, in: projection) }
              .disabled(model.failedSave)
          }
          rows {
            Button("Edit leg") {
              model.editPoint = .insert(issue.leg)
              model.pan(issue.start)
            }
            if issue.kind == .gap { Button("Download") { model.area() } }
          }
        }
      } else {
        if let i = check.issues.firstIndex(where: { $0.kind == .stop }) ?? stops.first {
          Button("View first block · \(stops.count) to resolve") {
            model.walk(i, projection)
            model.focusReturn = -1
          }
          .accessibilityIdentifier("first-block")
          .accessibilityFocused($restored, equals: -1)
          .buttonStyle(critical)
        } else if book.path.count < 2 {
          Text("Aim the crosshair and add at least two points.")
        }
        if !check.issues.isEmpty {
          Text(check.clearanceSummary).foregroundStyle(Color(colors.unknown)).font(
            .subheadline.bold())
          ForEach(result.changes.indices, id: \.self) { n in
            Text(result.changes[n]).monospacedDigit()
          }
          ForEach(check.encounters, id: \.limiting) { visit in
            let pending = result.pendingEstimates.contains(visit.limiting)
            let action =
              visit.remaining > 0 ? "Inspect" : pending ? "Review estimate" : "Acknowledged"
            Button {
              model.walk(visit.limiting, projection)
            } label: {
              Label(
                action + " · " + visit.title,
                systemImage: visit.remaining > 0 ? "ruler" : "exclamationmark.triangle"
              )
              .monospacedDigit()
            }.buttonStyle(InstrumentButton(colors: colors, critical: pending))
          }
          DisclosureGroup("All stretches · \(check.issues.count)", isExpanded: $model.issueListOpen)
          { issueList(result) }.frame(
            minHeight: 44)
        }
        if !check.unplaced.isEmpty {
          DisclosureGroup("Notices without a mapped position") {
            ForEach(check.unplaced.indices, id: \.self) { n in Text(check.unplaced[n]) }
          }.frame(minHeight: 44)
        }
        if model.suggestion != nil {
          Text(
            check.canReview ? "Review available in draft" : "Resolve remaining blocks before review"
          )
        } else if let hold = result.hold {
          Text("Review on hold · " + hold)
        } else if !result.pendingEstimates.isEmpty && check.canReview {
          Text("\(result.pendingEstimates.count) separate decisions pending")
        } else if result.reviewed {
          Label("Route reviewed", systemImage: "checkmark.circle")
        } else if check.canReview {
          let selected = trip.selection(book.direction)
          if !selected.isEmpty && selected != book.path {
            Text(result.difference).monospacedDigit()
          }
          if trip.timing != nil && !trip.home.isEmpty && trip.path(.home).isEmpty {
            Text("This selection removes the return path.")
          }
          if let timing = trip.timing {
            Text("Selected · " + (trip.selectedTime?.summary ?? "Untimed"))
            Text("Draft · " + timing.summary)
          }
          if check.staleDetail { Text("Chart check overdue · Review this direction again.").bold() }
          if trip.paired && !result.renewal {
            Text(
              result.readyToReplace
                ? "Other direction reviewed · Replace both together"
                : "Previous pair kept until both directions are reviewed.")
          }
          Button(
            result.renewal
              ? "Renew route review"
              : result.confirmTime
                ? "Confirm checks and replace"
                : result.readyToReplace
                  ? "Review and replace both"
                  : trip.paired || selected.isEmpty ? "Review route" : "Review and replace"
          ) {
            model.approve()
          }.buttonStyle(critical).disabled(model.failedSave)
        } else if book.path.count >= 2 {
          Text("Review unavailable · Edit or download detail")
        }
        if model.suggestion == nil && trip.paired && result.reviewed
          && (trip.hasDraft(.out) || trip.hasDraft(.home))
        {
          Text("Pair pending · Open the other direction to finish.")
        }
      }
    } else {
      Text("Checking passage…")
    }
  }

  private func issueList(_ result: PassageResult) -> some View {
    let check = result.active
    return VStack(alignment: .leading, spacing: 8) {
      ForEach(result.legs, id: \.self) { leg in
        let indices = check.issues.indices.filter { check.issues[$0].leg == leg }
        Text("Leg \(leg)").font(.headline)
        if let length = Geodesic(check.path[leg - 1], check.path[leg])?.meters {
          Canvas { ctx, size in
            for i in indices.sorted(by: { check.issues[$0].rank < check.issues[$1].rank }) {
              let item = check.issues[i]
              let x = item.lower / length * size.width
              let end = item.upper / length * size.width
              let stroke = Path { p in
                p.move(to: CGPoint(x: x, y: 8))
                p.addLine(to: CGPoint(x: max(x + 2, end), y: 8))
              }
              ctx.stroke(
                stroke, with: .color(Color(item.kind == .stop ? colors.danger : colors.unknown)),
                style: StrokeStyle(
                  lineWidth: item.blocking ? 12 : 4, lineCap: .round,
                  dash: item.kind == .stop ? [] : [6, 6]))
            }
          }.frame(height: 16).padding(.horizontal, 8).accessibilityHidden(true)
        }
        ForEach(indices, id: \.self) { i in
          let item = check.issues[i]
          Button {
            model.walk(i, projection)
          } label: {
            Label(
              item.caption,
              systemImage: item.kind == .stop ? "minus.octagon.fill" : "line.diagonal.dashed")
          }.accessibilityLabel("Leg \(leg) · " + item.caption).accessibilityFocused(
            $restored, equals: i)
        }
      }
    }
  }
}

extension LegIssue {
  var spoken: String {
    caption.replacingOccurrences(of: " m ", with: " metres ").replacingOccurrences(
      of: " m\n", with: " metres\n")
  }
  var rank: Int { kind == .stop ? 3 : blocking ? 2 : shortfall ? 1 : 0 }
  var caption: String {
    let range =
      String(format: "%.1f", lower) + (upper > lower ? String(format: "–%.1f", upper) : "")
    return (kind == .stop ? "Stop · " : kind == .gap ? "Gap · " : "") + reason + " · " + range
      + " m along"
  }
}

extension PassageWidth {
  var reading: String {
    let hull = beam.map { "Beam \($0) m" } ?? "Width unchecked"
    let clearance = extra.map { " · Extra \($0) m per side" } ?? ""
    return hull + clearance
  }
}

extension PlotSheet {
  private var widthEditor: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Passage width · Both directions").font(.headline)
      Text(
        "Half the beam plus extra room on each side, including turns. Charted obstacles also allow for documented position uncertainty. Unknown accuracy stays unchecked."
      )
      Text("Leave both blank to check the line with documented uncertainty alone.")
      Text("Beam (m)").bold()
      TextField(
        "Optional beam",
        text: Binding(
          get: { beam },
          set: {
            beam = $0
            beamEdited = true
          })
      ).accessibilityLabel("Beam in metres")
        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(minHeight: 44)
      Text("Extra room per side (m)").bold()
      TextField("Optional extra room", text: $extra).accessibilityLabel(
        "Extra room per side in metres"
      )
      .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(minHeight: 44)
      let width = try? PassageWidth(beamText: beam, extraText: extra)
      if width == nil {
        Text("Use a positive beam and zero or more extra metres. Leave unknown values blank.")
          .foregroundStyle(Color(colors.danger))
      }
      rows {
        Button("Apply width") {
          if let width {
            model.updateBook { try $0.setWidth(width, beamEdited: beamEdited) }
            editingWidth = false
          }
        }.buttonStyle(critical).disabled(width == nil)
        Button("Cancel") { editingWidth = false }
      }
    }
  }

  @ViewBuilder private func recovery(_ failure: SuggestionFailure) -> some View {
    let home = failure.request == .newReturn
    Label(
      home ? "Return search stopped · Outward points" : "Search stopped",
      systemImage: "exclamationmark.triangle"
    )
    .font(.headline)
    Text(failure.message)
    rows {
      Button("Edit point \(failure.first+1)") {
        model.editPoint = .move(failure.first)
        model.pan(book.path[failure.first])
      }
      if failure.last != failure.first {
        Button("Edit point \(failure.last+1)") {
          model.editPoint = .move(failure.last)
          model.pan(book.path[failure.last])
        }
      }
    }
    if failure.detail { Button("Expand download") { model.area() } }
    Button("Retry") { model.suggest(failure.request, in: projection) }.disabled(model.failedSave)
  }

  @ViewBuilder private func comparison(_ trip: Voyage, _ suggestion: Suggestion) -> some View {
    let original = trip.hasDraft(book.direction) ? "Draft" : "Selected"
    let showing = model.showingSuggestion
    let current = suggestion.line(suggested: showing)
    Text(current.direction.rawValue + " · " + (showing ? "Suggestion" : original))
      .font(.headline).accessibilityIdentifier("compared-line")
    if model.issueIndex == nil {
      rows {
        Button("Suggestion") { model.compare(true) }
          .buttonStyle(InstrumentButton(colors: colors, critical: showing))
          .accessibilityAddTraits(showing ? .isSelected : [])
        Button(original) { model.compare(false) }
          .buttonStyle(InstrumentButton(colors: colors, critical: !showing))
          .accessibilityAddTraits(showing ? [] : .isSelected)
      }
      if let before = suggestion.previous.preview, let after = suggestion.proposal.preview {
        Text(original + " · " + before.estimate.summary).monospacedDigit()
        Text("Suggestion · " + after.estimate.summary).monospacedDigit()
      }
      if suggestion.incomplete { Text("Detour search incomplete").bold() }
      if let pair = suggestion.proposal.preview {
        if let block = pair.headline { Text(block).bold() }
        Text(
          "Return · " + pair.timing.label(pair.schedule.leave) + " · " + pair.back.clearanceSummary)
        Text("Home " + pair.timing.label(pair.schedule.home) + " · " + pair.schedule.marginLabel)
      }
      let baseline = book.direction.rawValue + " " + original.lowercased()
      Text(String(format: "Suggestion %+.3f NM", suggestion.deltaNM) + " vs " + baseline)
        .monospacedDigit()
      Text(trip.width.reading)
      Text("Distance sketch only · Safe passage unknown").font(.subheadline.bold())
      rows {
        Button("Use in draft") { model.useSuggestion() }.buttonStyle(critical)
          .disabled(!showing || model.failedSave)
        Button("Dismiss") { model.cancelSearch() }
      }
    }
    summary(trip)
    if model.issueIndex == nil {
      let points = current.active.path
      let turns = showing ? suggestion.generated : trip.generated(book.direction)
      ForEach(points.indices, id: \.self) { i in
        if i > 0, let leg = Geodesic(points[i - 1], points[i]) {
          Text("Leg \(i) → " + leg.reading).monospacedDigit()
        }
        let role = turns.contains(i) ? "Suggested turn" : "Required"
        Button("Point \(i+1) · " + role + " · " + points[i].minutes) { model.pan(points[i]) }
      }
    }
  }
}
