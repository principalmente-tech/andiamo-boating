import Coast
import SwiftUI

private func textRows(_ lines: [String]) -> some View {
  ForEach(lines.indices, id: \.self) { i in Text(lines[i]) }
}

private func caption(_ sample: SeaSample?, _ timing: TripTiming) -> String {
  guard let sample else { return "Path missing" }
  let time = timing.crossingTime(sample.time)
  return (sample.singleTime ? "Single time " : "") + time + " · " + sample.compact
}

private struct PreviewKey: Equatable {
  let anchor: Landmark
  let time: TripTiming
  let generation: Int
}

struct DayCrossing: View {
  let panel: DeparturePanel
  let row: DeparturePreview
  let anchor: Landmark
  @State private var pair: SeaPair?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let pair {
        Text("Outward · " + caption(pair.out, row.timing))
        Text("Home · " + caption(pair.back, row.timing))
      } else {
        Text("Checking forecasts…")
      }
    }.task(id: PreviewKey(anchor: anchor, time: row.timing, generation: panel.forecastGeneration)) {
      pair = nil
      let next = await panel.dayPair(row, anchor: anchor)
      if !Task.isCancelled { pair = next }
    }
  }
}

private struct DayWeatherKey: Equatable {
  let version: PassageVersion
  let timing: TripTiming
  let generation: Int
}

struct DayWeather: View {
  let panel: DeparturePanel
  let row: DeparturePreview
  @State private var lines = [String]()

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      textRows(lines)
    }.task(
      id: DayWeatherKey(
        version: row.version, timing: row.timing, generation: panel.forecastGeneration)
    ) {
      lines = []
      let next = await panel.dayWeather(row)
      if !Task.isCancelled { lines = next }
    }
  }
}

private struct ReturnToCrossing {
  let anchor: Landmark
  let center: Point
  let span: Double
  let height: StripPosition
  let crossing: Crossing
  let limit: Bool
  let sourceList: Bool?
  let expanded: Bool?
  let stop: Bool
  let visit: Int
}

struct CrossingStrip: View {
  let model: ChartModel
  let panel: DeparturePanel
  let row: DeparturePreview
  let projection: ChartProjection
  let colors: ChartColors
  @State private var announcedShared: Bool?
  @State private var expanded: Bool?
  @State private var stop = false
  @State private var restore: ReturnToCrossing?
  @State private var listing: Bool?
  @State private var visit = 0
  @State private var readingLimits = false
  @State private var pulse: [String] = []
  @State private var previous: SeaPair?
  @State private var previousStop: SeaSample?
  @AccessibilityFocusState private var countFocus: Bool?
  @AccessibilityFocusState private var stopFocus: Bool
  @AccessibilityFocusState private var active: Bool?
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var t: TripTiming { row.timing }
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let failure = panel.forecastFailure { Text(failure) }
      if panel.frameNeeded {
        Button("Frame trip") { frame(row.version.out + row.version.back, select: true) }
      } else if let sea = panel.sea {
        if t.knots == nil { Text("Single time · Set speed for passage times") }
        if panel.atLimit {
          if row.limit?.canReview == false {
            Label("Return blocked at limit · Hypothetical", systemImage: "minus.octagon.fill")
              .foregroundStyle(Color(colors.danger)).bold()
          }
          Text(
            "At limit · Leave by (travel time only) " + t.label(row.schedule.limit, atStop: true)
          ).bold()
        }
        if let pair = panel.pair, pair.displacement > 0 {
          Text(String(format: "Nearest point · %.3f NM from original", pair.displacement))
        }
        if panel.comparison?.saved != nil {
          Button {
            panel.inspectSaved(!panel.savedReadings)
          } label: {
            Text(panel.savedReadings ? "Saved · Show Latest" : "Latest · Show Saved").frame(
              minHeight: 48)
          }
          .accessibilityIdentifier("comparison-version")
          if panel.savedReadings {
            Text("Original intervals only · Expired or unavailable readings left blank")
          }
        }
        if let comparison = panel.comparison {
          changes(comparison)
        }
        if !pulse.isEmpty {
          Text("Updated · " + pulse.joined(separator: ", ")).bold().transition(.opacity)
        }
        instrument(sea.out, home: false)
        instrument(panel.atLimit ? sea.limit : sea.back, home: true)
        weather(sea)
        if let margin = row.schedule.margin,
          model.strip.position != .collapsed || type.isAccessibilitySize
        {
          HStack(spacing: 8) {
            DeadlineLine(margin: margin, colors: colors).frame(maxWidth: 65)
            Text(
              "Planned Home " + t.crossingTime(row.schedule.home) + " · " + row.schedule.marginLabel
            )
            .bold()
          }
        }
        if let pair = panel.pair {
          let points = [pair.out?.point, pair.back?.point].compactMap { $0 }
          if points.contains(where: { projection.direction(to: $0) != nil }) {
            Button("Frame both marks") { frame(points) }
          }
          if !model.sample && panel.hasForecasts {
            HStack(spacing: 8) {
              Link(MeteoProduct.weather.credit, destination: MeteoProduct.weather.link)
              Link("CC BY 4.0", destination: MeteoProduct.license)
            }.font(.subheadline).frame(minHeight: 44)
          }
        }
        if row.schedule.limit != nil {
          Button(panel.atLimit ? "Restore Home" : "At limit") {
            panel.showLimit(!panel.atLimit)
            model.crossing = panel.atLimit ? .limit : .back
          }.buttonStyle(critical)
        }
        if sea.stop.samples.isEmpty {
          Text("Visit unavailable · Set departure and speed")
        } else {
          DisclosureGroup(
            "At the stop · " + t.label(row.schedule.arrival, atStop: true), isExpanded: $stop
          ) {
            if stop {
              VisitReadings(
                model: model, leg: sea.stop, timing: t, colors: colors,
                comparison: panel.comparison,
                index: $visit, close: { if restore != nil { back() } else { stop = false } }
              )
              .accessibilityFocused($stopFocus)
            }
          }.frame(minHeight: 44)
        }
        if !model.sample {
          ForEach(model.areas) { area in
            ForecastRepair(model: model, area: area, colors: colors)
          }
        }
      } else if panel.forecastFailure == nil {
        ProgressView("Reading local forecasts…")
      }
    }.onAppear {
      panel.aim(projection)
      rememberReadings()
    }
    .onChange(of: panel.landmark) { _, _ in previous = nil }
    .onChange(of: panel.pair?.out?.time) { _, _ in rememberReadings() }
    .onChange(of: panel.pair?.back?.time) { _, _ in rememberReadings() }
    .onChange(of: visit) { _, _ in rememberReadings() }
    .onChange(of: panel.savedReadings) { _, _ in previous = nil }
    .task(id: panel.comparison?.id) {
      guard panel.comparison != nil else { return }
      let out = panel.pair?.out?.changedReadings(from: previous?.out, boat: row.version.boat) ?? []
      let home =
        panel.pair?.back?.changedReadings(from: previous?.back, boat: row.version.boat) ?? []
      let stay = visitMark?.changedReadings(from: previousStop, boat: row.version.boat) ?? []
      rememberReadings()
      pulse = ForecastField.allCases.filter {
        out.contains($0) || home.contains($0) || (stop && stay.contains($0))
      }.map(\.label)
      if !pulse.isEmpty {
        UIAccessibility.post(
          notification: .announcement, argument: "Updated · " + pulse.joined(separator: ", "))
        try? await Task.sleep(for: .seconds(3))
        if !Task.isCancelled { pulse = [] }
      }
    }
    .onChange(of: panel.pair?.shared, initial: true) { _, after in
      guard let after else { return }
      defer { announcedShared = after }
      if let before = announcedShared, before != after {
        UIAccessibility.post(
          notification: .announcement, argument: after ? "Shared crossing" : "Separate positions")
      }
    }
    .animation(.easeInOut(duration: reduce ? 0.1 : 0.16), value: expanded)
    .animation(.easeInOut(duration: reduce ? 0.1 : 0.16), value: pulse)
    .monospacedDigit()
  }

  private var visitMark: SeaSample? {
    guard let samples = panel.sea?.stop.samples, samples.indices.contains(visit) else { return nil }
    return samples[visit]
  }

  private func rememberReadings() {
    previous = panel.pair
    previousStop = visitMark
  }

  private func rememberPosition() {
    guard restore == nil, let anchor = panel.landmark else { return }
    restore = ReturnToCrossing(
      anchor: anchor, center: projection.center, span: projection.span,
      height: model.strip.position, crossing: model.crossing, limit: panel.atLimit,
      sourceList: listing,
      expanded: expanded, stop: stop, visit: visit)
  }

  private func back() {
    guard let restore else { return }
    model.pan(restore.center)
    model.zoom(restore.span)
    model.show(restore.height)
    model.crossing = restore.crossing
    panel.showLimit(restore.limit)
    panel.restore(restore.anchor)
    expanded = restore.expanded
    visit = restore.visit
    stop = restore.stop
    self.restore = nil
    if let source = restore.sourceList {
      countFocus = source
    } else {
      active = restore.expanded
    }
  }

  @ViewBuilder private func weather(_ sea: SeaPassage) -> some View {
    let parts: [(CrossingPart, SeaLeg)] = [
      (.out, sea.out), (.stop, sea.stop), (.back, sea.back), (.limit, sea.limit),
    ]
    let planned = sea.out.weather.over + sea.stop.weather.over + sea.back.weather.over
    let equal =
      sea.out.weather.findings.count + sea.stop.weather.findings.count
      + sea.back.weather.findings.count - planned
    let missing = parts.prefix(3).contains { !$0.1.weather.gaps.isEmpty }
    let title =
      sea.out.weather.summary == "No limit set"
      ? "Weather · No limit set" : "Weather · Over \(planned) · At personal limit \(equal)"
    DisclosureGroup(isExpanded: $readingLimits) {
      VStack(alignment: .leading, spacing: 8) {
        ForEach([TripBoatField.windLimit, .gustLimit, .waveLimit], id: \.self) { field in
          let amount = row.version.boat.value(field)
          Text(field.title + " · " + (amount.map { "\($0) " + field.unit } ?? "No limit set"))
            .accessibilityLabel(
              field.title + ", " + (amount.map { "\($0) " + field.spokenUnit } ?? "No limit set"))
        }
        ForEach(parts.indices, id: \.self) { i in
          let part = parts[i].0
          let leg = parts[i].1
          if part != .limit || row.limit != nil {
            Text(part.rawValue + (part == .limit ? " · Hypothetical" : "")).font(.headline)
            Text(leg.weather.summary)
            ForEach(leg.weather.findings.indices, id: \.self) { n in
              let finding = leg.weather.findings[n]
              Button {
                readingLimits = false
                jump(part, leg.samples[finding.index])
              } label: {
                Label(
                  finding.label, systemImage: finding.over ? "greaterthan.circle" : "equal.circle")
              }.accessibilityLabel(part.rawValue + ", " + finding.spoken)
                .accessibilityHint("Inspect paired readings at this point")
            }
          }
        }
      }
    } label: {
      Label(title + (missing ? " · Gaps" : ""), systemImage: "wind").font(
        .system(.subheadline, design: .rounded, weight: .semibold)
      ).frame(minHeight: 44)
    }
  }

  private func jump(_ part: CrossingPart, _ target: SeaSample) {
    rememberPosition()
    listing = nil
    let limit = part == .limit
    let home = limit || part == .back
    panel.showLimit(limit)
    model.crossing = limit ? .limit : home ? .back : .out
    stop = part == .stop
    expanded = stop ? nil : home
    if stop {
      if let sample = panel.sea?.out.samples.last { panel.choose(sample, home: false) }
      visit = panel.sea?.stop.samples.firstIndex { $0.time == target.time } ?? 0
      stopFocus = true
    } else {
      panel.choose(target, home: home)
      active = home
    }
    if let center = projection.following(target.point) { model.pan(center) }
  }

  @ViewBuilder private func changes(_ comparison: CrossingComparison) -> some View {
    if !comparison.firstCoverage.isEmpty {
      DisclosureGroup("No saved forecast · Coverage and gaps") {
        textRows(comparison.firstCoverage)
      }.frame(minHeight: 44)
    } else {
      changeCount(comparison.planned, comparable: comparison.hasComparable, limit: false)
      if row.schedule.limit != nil {
        changeCount(comparison.limit, comparable: comparison.limitComparable, limit: true)
      }
      if restore?.sourceList != nil {
        Button {
          back()
        } label: {
          Text("Back to crossing").frame(minHeight: 60)
        }.buttonStyle(critical).accessibilityIdentifier(
          "change-back")
      }
    }
  }

  @ViewBuilder private func changeCount(_ changes: [PassageChange], comparable: Bool, limit: Bool)
    -> some View
  {
    let title = limit ? "At limit" : "Planned"
    if changes.isEmpty {
      Text(title + (comparable ? " · Unchanged" : " · Nothing comparable"))
        .accessibilityFocused($countFocus, equals: limit)
    } else {
      let count = changes.count
      Button {
        listing = listing == limit ? nil : limit
      } label: {
        Text(title + " · " + String(count) + (count == 1 ? " change" : " changes")).frame(
          minHeight: 48)
      }.accessibilityFocused($countFocus, equals: limit)
        .accessibilityIdentifier(limit ? "limit-changes" : "planned-changes")
      if listing == limit {
        ForEach(changes.indices, id: \.self) { i in
          let change = changes[i]
          Button {
            jump(change.part, change.target)
          } label: {
            Text(verbatim: change.label).frame(minHeight: 48)
          }
          .accessibilityIdentifier(limit ? "limit-change-\(i)" : "planned-change-\(i)")
          .accessibilityValue(
            change.target.spoken(t) + ", " + change.target.age(at: model.board.now)
          )
          .accessibilityHint("Inspect this stretch. Back restores the chart.")
        }
      }
    }
  }

  private func frame(_ points: [Point], select: Bool = false) {
    guard let first = points.first else { return }
    let box = points.reduce(Bounds(first, first)) { box, p in
      Bounds(
        west: min(box.west, p.lon), south: min(box.south, p.lat), east: max(box.east, p.lon),
        north: max(box.north, p.lat))
    }
    let span = projection.fit(box)
    model.pan(box.center)
    model.zoom(span)
    if select {
      panel.aim(
        ChartProjection(
          center: box.center, span: span, width: projection.width, height: projection.height),
        near: box.center)
    }
  }

  private func move(_ leg: SeaLeg, _ index: Int?, _ home: Bool) {
    guard let index, leg.samples.indices.contains(index) else { return }
    let sample = leg.samples[index]
    panel.choose(sample, home: home)
    if let center = projection.following(sample.point) { model.pan(center) }
  }

  private func instrumentLabel(_ leg: SeaLeg, _ mark: SeaSample?, _ home: Bool, _ heading: String)
    -> some View
  {
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: heading).font(
        .system(.subheadline, design: .rounded, weight: .semibold))
      if let mark {
        let direction = projection.direction(to: mark.point)
        if panel.pair?.shared != true || direction != nil {
          let distance = String(format: "%.2f NM", mark.nm)
          let suffix = direction.map { " · " + $0 + " off screen" } ?? ""
          Text(verbatim: distance + suffix)
        }
      }
      if let mark, !mark.readings.isEmpty {
        Text(mark.age(at: model.board.now)).font(.footnote)
      }
      rail(leg, mark, home)
    }.frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).contentShape(Rectangle())
  }

  @ViewBuilder private func instrument(_ leg: SeaLeg, home: Bool) -> some View {
    let mark = home ? panel.pair?.back : panel.pair?.out
    let title = home ? (panel.atLimit ? "At limit" : "Home") : "Outward"
    let passes = (home ? panel.pair?.homePasses : panel.pair?.outwardPasses) ?? []
    let previous = mark.flatMap { leg.step(from: $0.nm, forward: false) }
    let next = mark.flatMap { leg.step(from: $0.nm, forward: true) }
    let label = mark == nil && !leg.samples.isEmpty ? "Reading…" : caption(mark, t)
    if !leg.samples.isEmpty {
      let heading: String = title + " · " + label
      let spoken: String = mark?.spoken(t) ?? "Unavailable"
      let age: String = mark.map { ", " + $0.age(at: model.board.now) } ?? ""
      Button {
        expanded = expanded == home ? nil : home
      } label: {
        instrumentLabel(leg, mark, home, heading)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier(home ? "crossing-home" : "crossing-out")
      .accessibilityLabel(Text(verbatim: heading))
      .accessibilityValue(Text(verbatim: spoken + age))
      .accessibilityFocused($active, equals: home)
      .accessibilityHint("Adjust along the route or open readings and gaps")
      .accessibilityAdjustableAction { change in
        move(leg, change == .increment ? next : previous, home)
      }
      if passes.count > 1 {
        Text("\(passes.count) passes · Choose passage time")
        ForEach(passes.indices, id: \.self) { i in
          Button("Pass \(i+1) · " + t.label(passes[i].time)) { panel.choose(passes[i], home: home) }
        }
      }
      if expanded == home {
        let buttons =
          type.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        buttons {
          Button("Previous") { move(leg, previous, home) }.disabled(previous == nil)
          Button("Next") { move(leg, next, home) }.disabled(next == nil)
          Button("Back") {
            if restore != nil {
              back()
            } else {
              expanded = nil
              active = home
            }
          }
        }.buttonStyle(critical)
        if let mark, let comparison = panel.comparison {
          PairedReadings(comparison: comparison, mark: mark, clock: model.board.now)
        }
        if !leg.coverage.isEmpty { Text("Covered time by reading").font(.headline) }
        textRows(leg.coverage)
        textRows(leg.rain)
        ForEach(leg.jumps.indices, id: \.self) { i in
          let jump = leg.jumps[i]
          Button(jump.label) {
            rememberPosition()
            move(leg, jump.index, home)
            active = home
          }
        }
      }
    } else {
      Text(title + " · Path missing")
    }
  }

  private func rail(_ leg: SeaLeg, _ mark: SeaSample?, _ home: Bool) -> some View {
    GeometryReader { proxy in
      Canvas { context, size in
        let line = CGRect(x: 0, y: 4, width: size.width, height: 4)
        context.fill(Path(line), with: .color(Color(colors.track)))
        for gap in leg.gaps {
          let left = gap.start * size.width
          let right = gap.end * size.width
          for x in stride(from: left, to: right, by: 6) {
            let dash = Path { path in
              path.move(to: CGPoint(x: x, y: 12))
              path.addLine(to: CGPoint(x: min(x + 4, right), y: 0))
            }
            context.stroke(dash, with: .color(Color(colors.unknown)), lineWidth: 3)
          }
        }
        if let comparison = panel.comparison {
          let part: CrossingPart = home ? (panel.atLimit ? .limit : .back) : .out
          let changes = part == .limit ? comparison.limit : comparison.planned
          for change in changes where change.part == part {
            let x = change.start * size.width
            let end = max(x + 3, change.end * size.width)
            let bracket = Path { path in
              path.move(to: CGPoint(x: x, y: 15))
              path.addLine(to: CGPoint(x: x, y: 20))
              path.addLine(to: CGPoint(x: end, y: 20))
              path.addLine(to: CGPoint(x: end, y: 15))
            }
            context.stroke(bracket, with: .color(Color(colors.ink)), lineWidth: 3)
          }
        }
        if let mark, let total = leg.samples.last?.nm, total > 0 {
          let x = mark.nm / total * size.width
          let box = CGRect(x: x - 6, y: 0, width: 12, height: 12)
          context.fill(home ? Path(box) : Path(ellipseIn: box), with: .color(Color(colors.ink)))
        }
      }.contentShape(Rectangle().inset(by: -16))
        .simultaneousGesture(
          DragGesture(minimumDistance: 4).onChanged { value in
            if abs(value.translation.width) > abs(value.translation.height) {
              move(leg, leg.index(at: value.location.x / max(1, proxy.size.width)), home)
            }
          })
    }.frame(height: 23)
  }
}

private struct VisitReadings: View {
  let model: ChartModel
  let leg: SeaLeg
  let timing: TripTiming
  let colors: ChartColors
  let comparison: CrossingComparison?
  @Binding var index: Int
  let close: () -> Void
  @State private var tide: TideOptions?

  var body: some View {
    let n = min(index, leg.samples.count - 1)
    let sample = leg.samples[n]
    VStack(alignment: .leading, spacing: 8) {
      Text("Local shelter unknown").bold()
      Text(timing.label(sample.time, atStop: true)).bold()
      Text(sample.compact)
      Text(sample.age(at: model.board.now)).font(.footnote)
      if timing.stay == nil { Text("Arrival only · Add a stay to inspect the visit") }
      if leg.samples.count > 1 {
        Text("Changes during the visit").font(.headline)
        textRows(leg.changes)
        textRows(leg.coverage)
        ForEach(leg.jumps.indices, id: \.self) { i in
          Button(leg.jumps[i].label) { index = leg.jumps[i].index }
        }
        textRows(leg.rain)
        Button("Earlier") { index = max(0, n - 1) }.disabled(n == 0)
        Button("Later") { index = n + 1 }.disabled(n + 1 >= leg.samples.count)
      }
      if let tide {
        if let station = tide.local.first, let time = sample.time,
          let height = Harmonics.height(station.station, at: time)
        {
          Text(station.title + " · " + TideDay.reading(height))
          Text(TideDay.reference)
          Text(Ticon.credit).font(.footnote)
        } else {
          Text("Local tide unavailable · " + tide.reason)
          if let station = tide.saved.first, let time = sample.time,
            let height = Harmonics.height(station.station, at: time)
          {
            DisclosureGroup("Separate station · " + station.title) {
              Text(TideDay.reading(height) + " · " + TideDay.reference)
              Text(Ticon.credit).font(.footnote)
            }.frame(minHeight: 44)
          }
        }
      }
      if let comparison {
        PairedReadings(comparison: comparison, mark: sample, clock: model.board.now)
      }
      Button("Back to crossing", action: close).buttonStyle(
        InstrumentButton(colors: colors, critical: true))
    }.task(id: sample.point) {
      let sources = model.areas.map { ($0, model.tideLayers[$0.id]?.stations ?? []) }
      let point = sample.point
      let worker = Task.detached { TideOptions(point: point, sources: sources) }
      let result = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      if !Task.isCancelled { tide = result }
    }
  }
}

private struct ReadingKey: Equatable {
  let comparison: UUID
  let point: Point
  let nm: Double
  let time: Date?
  let minute: Int
}

private struct PairedReadings: View {
  let comparison: CrossingComparison
  let mark: SeaSample
  let clock: Date
  @State private var rendered: ReadingKey?
  @State private var lines: [String] = []

  var body: some View {
    let key = ReadingKey(
      comparison: comparison.id, point: mark.point, nm: mark.nm, time: mark.time,
      minute: Int(clock.timeIntervalSince1970 / 60))
    VStack(alignment: .leading, spacing: 8) {
      if rendered == key { textRows(lines) } else { Text("Checking this sample…") }
    }.task(id: key) {
      let worker = Task.detached(priority: .userInitiated) { [comparison, mark, clock] in
        comparison.details(mark, clock: clock)
      }
      let rows = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      rendered = key
      lines = rows
    }
  }
}
