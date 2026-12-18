import Coast
import SwiftUI

struct AlarmChoices: View {
  let recorder: Recording
  var body: some View {
    let muted = AlarmClass.allCases.filter { recorder.view.muted.contains($0) }
    DisclosureGroup {
      VStack(alignment: .leading, spacing: 8) {
        Text(
          "Foreground only. Sound and vibration depend on your device, silent mode and Focus. Muting keeps the facts and blocks in place."
        )
        ForEach(AlarmClass.allCases, id: \.self) { item in
          Toggle(
            item.rawValue,
            isOn: Binding(
              get: { !recorder.view.muted.contains(item) },
              set: { recorder.send(.muteAlarm(item, !$0)) })
          )
          .frame(minHeight: 56)
        }
      }
    } label: {
      Text(
        muted.isEmpty
          ? "Alarms · All enabled" : "Muted · " + muted.map(\.rawValue).joined(separator: ", ")
      ).frame(minHeight: 44)
    }
  }
}

extension Recording {
  var focused: TripAlarm? {
    let facts = view.alarms + view.laterAlarms
    guard let inspectedAlarm else { return nil }
    return facts.first {
      $0.id == inspectedAlarm && $0.leg == inspectedLeg && $0.returning == inspectingReturn
    }
      ?? facts.first { $0.id == inspectedAlarm && $0.returning == inspectingReturn }
  }
}

struct AlarmOverlay: View {
  let recorder: Recording
  let projection: ChartProjection
  let colors: ChartColors
  var body: some View {
    let state = recorder.view
    if let item = recorder.focused ?? state.alarms.first, let a = item.from {
      let start = CGPoint(x: projection.x(a), y: projection.y(a))
      let b = item.to ?? a
      let end = CGPoint(x: projection.x(b), y: projection.y(b))
      let ink = Color(item.blocking ? colors.danger : colors.unknown)
      let mark = Path { path in
        if hypot(end.x - start.x, end.y - start.y) < 8 {
          path.addEllipse(in: CGRect(x: start.x - 17, y: start.y - 17, width: 34, height: 34))
        } else {
          path.move(to: start)
          path.addLine(to: end)
        }
      }
      ZStack {
        mark.stroke(Color(colors.land), style: StrokeStyle(lineWidth: 10, lineCap: .round))
        mark.stroke(ink, style: StrokeStyle(lineWidth: 5, dash: item.certain ? [] : [6, 4]))
        Label(
          item.location(state.alarmLeg),
          systemImage: item.blocking ? "octagon.fill" : "exclamationmark.triangle.fill"
        )
        .font(.caption.bold()).fixedSize().padding(3).foregroundStyle(ink).background(
          Color(colors.land)
        )
        .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 32)
      }.allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

struct AlarmInspector: View {
  let model: ChartModel
  let colors: ChartColors
  let projection: ChartProjection
  let bulletin: ChartBulletin
  private var recorder: Recording { model.recording }
  private var state: TripView { recorder.view }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        Button("Back") { recorder.closeAlarm() }.buttonStyle(critical)
        Text(state.status.rawValue + (state.guidanceHold.map { " · " + $0 } ?? "")).font(.headline)
        if state.offer?.outdated == true { Text("Preview out of date · Update comparison").bold() }
        if let alarm = recorder.focused {
          detail(alarm)
        } else if let id = recorder.inspectedAlarm, let notice = model.board.notice(id),
          let end = notice.endedAt, end <= state.now
        {
          Text((notice.action == .cancel ? "Cancelled · " : "Expired · ") + end.chartTime).bold()
        } else if let end = recorder.inspectedEnd, end <= state.now {
          Text("Ended · " + end.chartTime).bold()
        } else {
          Text("No longer in the active checks · Review position, timing and coverage.")
        }
        if state.canContinueLeg {
          Button("Continue on this leg") { recorder.send(.continueLeg) }.buttonStyle(critical)
        }
        if let fix = state.currentBoat ?? state.active?.last {
          Text(
            (state.currentBoat == nil ? "Last recorded" : "GPS")
              + String(
                format: " · ±%.0f m · %.0f s ago", ceil(fix.error),
                max(0, state.now.timeIntervalSince(fix.time))))
        }
        ForEach(state.alarms.filter { $0.id != recorder.inspectedAlarm }) { other in
          Button(
            other.location(state.alarmLeg) + " · " + other.title
              + (state.muted.contains(other.category) ? " · Muted" : "")
          ) {
            recorder.inspect(other)
          }
        }
        AlarmChoices(recorder: recorder)
        Button("Area warnings and coverage") {
          recorder.closeAlarm()
          if !model.expanded { model.toggleWarnings(bulletin) }
        }
      }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Color(colors.land))
    .accessibilitySortPriority(ReadingPriority.alert)
    .accessibilityIdentifier("trip-alerts")
  }

  @ViewBuilder private func detail(_ alarm: TripAlarm) -> some View {
    let muted = state.muted.contains(alarm.category)
    let leg = alarm.leg.map { " · Leg \($0)" } ?? ""
    Label(
      alarm.location(state.alarmLeg) + leg,
      systemImage: alarm.blocking ? "octagon.fill" : "exclamationmark.triangle.fill"
    )
    .font(.system(.headline, design: .rounded)).foregroundStyle(Color(colors.danger))
    Text(alarm.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    Text(alarm.category.rawValue + (muted ? " · Muted" : " · Enabled"))
    if alarm.blocking { Text("Entry blocked").bold() }
    if alarm.quiet {
      Text(alarm.category == .hazard ? "Reviewed estimate" : "Upcoming · Timing pending")
    }
    if let distance = alarm.distance {
      Text(String(format: "%.2f NM ahead", distance / 1852)).monospacedDigit()
    }
    if alarm.contact {
      Text(alarm.certain ? "Inside affected water" : "Possible contact · Uncertainty overlaps")
    }
    if let from = alarm.from {
      let bounds =
        alarm.contact ? alarm.notice?.bounds ?? Bounds(from, from) : Bounds(from, alarm.to ?? from)
      Text(from.minutes + (alarm.to.map { " → " + $0.minutes } ?? "")).monospacedDigit()
      Button("Show affected water") { recorder.alarmFrame = bounds }.buttonStyle(critical)
    }
    if let start = alarm.start {
      Text("Effective " + start.chartTime + " – " + (alarm.end?.chartTime ?? "End unknown"))
    }
    if !alarm.contact && alarm.leg != nil {
      if let entry = alarm.entry, let exit = alarm.exit {
        Text("Crossing " + entry.chartTime + " – " + exit.chartTime)
      } else {
        Text("Passage time unknown")
      }
    }
    if let checked = alarm.checked {
      Text(
        "Checked " + checked.chartTime
          + String(format: " · %.0f min ago", max(0, state.now.timeIntervalSince(checked) / 60)))
    }
    if let notice = alarm.notice {
      Text(notice.wording)
      Text(notice.scope).font(.subheadline)
      if notice.credit.hasPrefix("[PING]"),
        let url = URL(string: "https://portail.ping-info-nautique.fr/")
      {
        Link(notice.credit, destination: url).frame(minHeight: 44)
      } else {
        Text(notice.credit).font(.subheadline)
      }
      if notice.review { Text("Reports disagree · Review before entry").bold() }
    }
    if alarm.category == .deviation { Text(state.deviationStatus) }
    if state.active?.guidance != nil && alarm.blocking {
      if !state.canDetour {
        Text("Check GPS and detail at the boat before replanning.")
        if alarm.contact { Text("Start obstructed · No checked escape from the current position.") }
        Button("Check area") {
          recorder.closeAlarm()
          model.area()
        }
      }
      if model.selection.editing || model.exploring || model.tide != nil || model.inspection != nil
        || model.stopPanel != nil || model.bays != nil
      {
        Text("Return to the helm after closing the current task to replan.")
      } else if state.offer != nil || recorder.selection != nil {
        Text("Close the current preview before replanning.")
      } else {
        Button("Replan") {
          model.returnToHelm()
          model.replan()
        }.buttonStyle(critical).disabled(!state.canDetour)
        Button("Change destination") {
          model.returnToHelm()
          model.changeDestination(projection)
        }.disabled(!state.canDetour)
      }
    }
  }
}
