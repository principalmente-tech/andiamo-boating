import Coast
import SwiftUI

struct TideSheet: View {
  let model: ChartModel
  let panel: TidePanel
  let colors: ChartColors
  @State private var showSamples = false
  @State private var fields: Date?
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let options = panel.options {
        if let match = panel.chosen, let reading = panel.reading {
          station(match, reading)
          timeControls(match, reading)
        } else if options.match(panel.chosen) == nil && panel.separate == nil {
          Text("Local tide unavailable").font(.title2.bold()).accessibilityIdentifier("tide-gap")
          if let lost = panel.chosen {
            Text(
              lost.station.name + " is no longer available here. Choose another station for "
                + panel.instant.chartTime)
          } else {
            Text(options.reason)
          }
          if options.local.isEmpty && !options.saved.isEmpty {
            Text("Inspect a station separately").font(.headline)
            Text("The chart moves to the gauge. Back restores this point.")
            ForEach(options.saved) { match in
              Button(title(match)) { panel.choose(match, from: model.strip.position) }
            }
          }
        } else {
          ProgressView("Calculating tide")
        }
        if panel.separate == nil {
          ForEach(options.local.filter { $0 != panel.chosen }) { match in
            Button(title(match)) { panel.choose(match) }
          }
        }
      } else {
        ProgressView("Checking saved stations")
      }
      Text("From " + panel.point.coordinates + " · Straight-line distances")
      Text(Ticon.credit).font(.footnote).textSelection(.enabled)
    }
    .monospacedDigit()
    .onChange(of: panel.chosen) { _, _ in fields = nil }
  }

  private func title(_ match: TideMatch) -> String {
    match.title + " · " + (model.areas.first { $0.id == match.area }?.name ?? "")
  }

  @ViewBuilder private func station(_ match: TideMatch, _ day: TideDay) -> some View {
    if panel.separate != nil { Text("At the gauge · Separate inspection").bold() }
    Text(title(match)).font(.system(.title3, design: .rounded).bold()).accessibilityIdentifier(
      "tide-station"
    ).accessibilityLabel(title(match).replacingOccurrences(of: " NM", with: " nautical miles"))
    Text((panel.following ? "Now · " : "") + day.clock.label(day.date))
      .accessibilityLabel(
        (panel.following ? "Now, " : "") + day.clock.name + ", " + day.clock.label(day.date))
    if let value = day.height {
      Text(TideDay.reading(value)).font(.largeTitle.bold())
        .accessibilityLabel(TideDay.reading(value, spoken: true))
    } else {
      Text("Prediction unavailable at this time").font(.headline)
      Button("First supported minute") { panel.select(Harmonics.range.lowerBound) }
      Button("Last supported minute") { panel.select(Harmonics.range.upperBound - 60) }
    }
    Text("Station prediction · " + TideDay.reference).bold()
    Text("Eight astronomical constituents. Depth and clearance unknown.")
    if day.height != nil {
      Text("Next high and low").font(.headline)
      ForEach(day.next, id: \.date) { turn in event(turn, day.clock) }
      if day.next.count < 2 { Text("Next turns incomplete within the prediction range.") }
    }
    TideCurve(day: day, colors: colors) { panel.select($0) }
  }

  @ViewBuilder private func timeControls(_ match: TideMatch, _ day: TideDay) -> some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    layout {
      Button("−15 min") { panel.select(day.date - 900) }.accessibilityLabel("Back fifteen minutes")
      Button("Now") { panel.select(Date(), now: true) }
      Button("+15 min") { panel.select(day.date + 900) }.accessibilityLabel(
        "Forward fifteen minutes")
    }
    layout {
      Button("Previous day") { panel.select(day.clock.day(day.day.start - 1).start) }
      Button("Next day") { panel.select(day.day.end) }
    }
    Text("Station clock · " + day.clock.name).font(.headline)
    let edit = Binding<Date>(get: { fields ?? day.clock.wall(day.date) }, set: { fields = $0 })
    VStack(alignment: .leading) {
      DatePicker("Visit date", selection: edit, displayedComponents: .date).frame(minHeight: 44)
      DatePicker("Visit time", selection: edit, displayedComponents: .hourAndMinute).frame(
        minHeight: 44)
    }
    .helmDates(model.recording.view.canMOB)
    .environment(\.timeZone, .gmt).environment(\.locale, Locale(identifier: "en_GB"))
    if let fields {
      let choices = day.clock.instants(for: fields)
      if choices.isEmpty { Text("This minute does not exist here. Choose another time.") }
      ForEach(choices, id: \.self) { date in
        Button("Use " + day.clock.label(date)) {
          self.fields = nil
          panel.select(date)
        }
      }
      Button("Cancel time edit") { self.fields = nil }
    }
    if let window = model.areas.first(where: { $0.id == match.area })?.chart.request {
      Text("Saved period · " + window.start.chartTime + " – " + window.end.chartTime)
      Button("Saved start") { panel.select(window.start) }
    }
    Text(
      "Prediction range · " + Harmonics.range.lowerBound.chartTime + " – "
        + (Harmonics.range.upperBound - 60).chartTime)
    if let layer = model.tideLayers[match.area], let date = layer.retrieved {
      Text("Stations downloaded " + date.chartTime + " · " + layer.message)
    }
    Text("Day’s highs and lows").font(.headline)
    if day.turns.isEmpty { Text("Turn timing unavailable") }
    ForEach(day.turns, id: \.date) { turn in event(turn, day.clock) }
    Button(showSamples ? "Hide quarter-hour readings" : "Show quarter-hour readings") {
      showSamples.toggle()
    }
    if showSamples {
      ForEach(day.samples, id: \.date) { sample in
        Button(
          day.clock.label(sample.date) + " · "
            + (sample.metres.map { TideDay.reading($0, spoken: true) } ?? "Unavailable")
        ) {
          panel.select(sample.date)
        }
      }
    }
  }

  @ViewBuilder private func event(_ turn: TideTurn, _ clock: TideClock) -> some View {
    let kind = turn.high ? "High" : "Low"
    let height = TideDay.reading(turn.metres)
    let spoken = TideDay.reading(turn.metres, spoken: true)
    if turn.reliable {
      let minute = turn.date
      let text = kind + " · " + clock.label(minute)
      Button(text + " · " + height) { panel.select(minute) }.accessibilityLabel(
        text + ", " + spoken)
    } else {
      let date = String(clock.label(turn.date).prefix(11))
      Text(verbatim: "\(kind) · \(date) · \(height) · Timing unavailable")
        .accessibilityLabel(Text(verbatim: "\(kind), \(date), \(spoken), timing unavailable"))
    }
  }
}

private struct TideCurve: View {
  let day: TideDay
  let colors: ChartColors
  let select: (Date) -> Void
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let levels = day.samples.compactMap(\.metres)
    let peak = max(abs(day.height ?? 0), levels.map { abs($0) }.max() ?? 0)
    let bound = max(0.01, ceil(peak * 100) / 100)
    VStack(alignment: .leading, spacing: 4) {
      Text(day.clock.name + " · " + String(Int(day.day.duration / 3600)) + " h")
      if levels.count < day.samples.count { Text("Gaps · Outside prediction range") }
      if !levels.isEmpty {
        Text(TideDay.reading(bound))
        GeometryReader { frame in
          Canvas { context, size in
            func mark(_ date: Date, _ height: Double) -> CGPoint {
              CGPoint(
                x: size.width * date.timeIntervalSince(day.day.start) / day.day.duration,
                y: size.height * (1 - height / bound) / 2)
            }
            var zero = Path()
            zero.move(to: mark(day.day.start, 0))
            zero.addLine(to: mark(day.day.end, 0))
            context.stroke(
              zero, with: .color(Color(colors.ink)), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            var trace = Path()
            var gap = true
            for sample in day.samples {
              guard let value = sample.metres else {
                gap = true
                continue
              }
              let position = mark(sample.date, value)
              if gap { trace.move(to: position) } else { trace.addLine(to: position) }
              gap = false
            }
            context.stroke(
              trace, with: .color(Color(colors.track)), lineWidth: contrast == .increased ? 5 : 3)
            if let value = day.height {
              let p = mark(day.date, value)
              var staff = Path()
              staff.move(to: CGPoint(x: p.x, y: 0))
              staff.addLine(to: CGPoint(x: p.x, y: size.height))
              context.stroke(staff, with: .color(Color(colors.ink)), lineWidth: 2)
              context.fill(
                Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                with: .color(Color(colors.ink)))
            }
          }
          .contentShape(Rectangle())
          .onTapGesture { p in
            if let sample = day.sample(at: Double(p.x / max(1, frame.size.width))) {
              select(sample.date)
            }
          }
          .accessibilityHidden(true)
        }.frame(height: 122).padding(.horizontal, 6)
        HStack {
          Text(TideDay.reading(-bound))
          Spacer()
          Text("00:00 → 24:00")
        }.monospacedDigit()
        Text("Midnight to midnight · Dashed line at harmonic zero. Tap a quarter hour.")
          .font(.subheadline)
      }
    }
    .padding(10).background(Color(colors.water))
  }
}
