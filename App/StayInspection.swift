import Coast
import SwiftUI

struct StayInspectionState {
  var showingChanges = false
  var leave = false
  var stay = false
  var limit = false
}

struct StayInspection: View {
  let samples: StaySamples
  let clock: StayClock
  let colors: ChartColors
  let center: Point
  @Binding var selectedNM: Double?
  @Binding var inspection: StayInspectionState
  let jump: (Point) -> Void
  @Environment(\.dynamicTypeSize) private var type
  @AccessibilityFocusState private var focused: Bool

  private var index: Int { samples.index(near: center, selectedNM: selectedNM) }

  private func select(_ i: Int, focus: Bool = false) {
    guard samples.leave.samples.indices.contains(i) else { return }
    let target = samples.leave.samples[i]
    jump(target.point)
    selectedNM = target.nm
    if focus {
      inspection.showingChanges = false
      focused = true
    }
  }

  var body: some View {
    let i = index
    let mark = samples.leave.samples[i]
    let passes = samples.passes(at: i)
    VStack(alignment: .leading, spacing: 8) {
      let position = String(format: "%.2f NM", mark.nm)
      Text("Return crossing · " + position)
        .font(.system(.headline, design: .rounded))
        .accessibilityFocused($focused)
      reading(clock.now, samples.leave.samples[i])
      rails(i)
      reading(clock.later, samples.stay.samples[i])
      Text("Hatching marks gaps · Brackets mark changes").font(.footnote)
      let layout =
        type.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
      layout {
        Button("Previous") { select(i - 1) }.disabled(i == 0)
        Button("Next") { select(i + 1) }.disabled(i == samples.leave.samples.count - 1)
        Button("Locate") { select(i) }
      }
      if passes.count > 1 {
        ForEach(passes.indices, id: \.self) { n in
          let pass = samples.leave.samples[passes[n]]
          Button("Pass \(n + 1) · " + samples.timing.label(pass.time)) {
            select(passes[n], focus: true)
          }.accessibilityAddTraits(passes[n] == i ? .isSelected : [])
        }
      }
      if let limit = samples.limit, let row = clock.limit {
        reading(row, limit.samples[i])
      }
      if !samples.changes.isEmpty {
        DisclosureGroup(isExpanded: $inspection.showingChanges) {
          ForEach(samples.changes.indices, id: \.self) { n in
            let change = samples.changes[n]
            Button(change.label) { select(change.index, focus: true) }
              .accessibilityHint("Inspect this stretch on both departures")
          }
        } label: {
          Text("Changed stretches · \(samples.changes.count)").frame(minHeight: 44)
        }
      }
      report(clock.now, samples.leave, index: i, expanded: $inspection.leave)
      report(clock.later, samples.stay, index: i, expanded: $inspection.stay)
      if let limit = samples.limit, let row = clock.limit {
        report(row, limit, index: i, expanded: $inspection.limit, atLimit: true)
      }
      Link(MeteoProduct.weather.credit, destination: MeteoProduct.weather.link).frame(minHeight: 44)
      Link("CC BY 4.0", destination: MeteoProduct.license).frame(minHeight: 44)
    }.onAppear {
      if selectedNM == nil { selectedNM = mark.nm }
    }.buttonStyle(InstrumentButton(colors: colors)).monospacedDigit()
  }

  private func reading(_ row: StayRow, _ sample: SeaSample) -> some View {
    let margin = row.margin.map(Schedule.marginText) ?? "Margin unknown"
    let caution = row.blocked || row.missing ? row.status + " · " : ""
    let age = sample.age(at: samples.now)
    return VStack(alignment: .leading, spacing: 3) {
      Text(row.name + " · " + samples.timing.crossingTime(sample.time) + " · " + caution + margin)
        .font(.system(.body, design: .rounded, weight: .semibold))
      Text(sample.compact)
      Text(age).font(.footnote)
    }.accessibilityElement(children: .ignore)
      .accessibilityLabel(row.name + ", " + caution + margin)
      .accessibilityValue(sample.spoken(samples.timing) + ", " + age)
  }

  private func report(
    _ row: StayRow, _ leg: SeaLeg, index: Int, expanded: Binding<Bool>, atLimit: Bool = false
  ) -> some View {
    DisclosureGroup(isExpanded: expanded) {
      if expanded.wrappedValue {
        VStack(alignment: .leading, spacing: 8) {
          Text(leg.weather.summary)
          ForEach(leg.weather.findings.indices, id: \.self) { n in
            let finding = leg.weather.findings[n]
            Button(finding.label) { select(finding.index, focus: true) }
              .accessibilityLabel(row.name + ", " + finding.spoken)
          }
          ForEach(leg.jumps.indices, id: \.self) { n in
            let jump = leg.jumps[n]
            Button(jump.label) { select(jump.index, focus: true) }
              .accessibilityLabel(row.name + ", " + jump.label)
          }
          Text("Covered time by reading").font(.headline)
          ForEach(leg.coverage, id: \.self) { Text($0) }
          ForEach(leg.rain, id: \.self) { Text($0) }
          let lines = samples.details(leg, index: index, atLimit: atLimit)
          ForEach(lines.indices, id: \.self) { n in Text(lines[n]) }
        }
      }
    } label: {
      Text(row.name + " · Readings, peaks and gaps").frame(minHeight: 44)
    }
  }

  private func rails(_ index: Int) -> some View {
    let mark = samples.leave.samples[index]
    let total = samples.leave.samples.last?.nm ?? 1
    return GeometryReader { proxy in
      Canvas { context, size in
        for (leg, y) in [(samples.leave, CGFloat(9)), (samples.stay, CGFloat(35))] {
          let line = CGRect(x: 0, y: y - 2, width: size.width, height: 4)
          context.fill(Path(line), with: .color(Color(colors.track)))
          for gap in leg.gaps {
            let right = gap.end * size.width
            for x in stride(from: gap.start * size.width, to: right, by: 6) {
              let dash = Path { p in
                p.move(to: CGPoint(x: x, y: y + 6))
                p.addLine(to: CGPoint(x: min(x + 4, right), y: y - 6))
              }
              context.stroke(dash, with: .color(Color(colors.unknown)), lineWidth: 3)
            }
          }
        }
        for change in samples.changes {
          let x = change.start * size.width
          let end = max(x + 3, change.end * size.width)
          let bracket = Path { p in
            p.move(to: CGPoint(x: x, y: 18))
            p.addLine(to: CGPoint(x: x, y: 24))
            p.addLine(to: CGPoint(x: end, y: 24))
            p.addLine(to: CGPoint(x: end, y: 18))
          }
          context.stroke(bracket, with: .color(Color(colors.ink)), lineWidth: 3)
        }
        let x = (mark.nm / total) * size.width
        let cursor = CGRect(x: x - 2, y: 0, width: 4, height: 44)
        context.fill(Path(cursor.insetBy(dx: -2, dy: 0)), with: .color(Color(colors.land)))
        context.fill(Path(cursor), with: .color(Color(colors.ink)))
      }.contentShape(Rectangle()).simultaneousGesture(
        DragGesture(minimumDistance: 3).onChanged { drag in
          if abs(drag.translation.width) > abs(drag.translation.height),
            let i = samples.leave.index(at: drag.location.x / max(1, proxy.size.width))
          {
            select(i)
          }
        })
    }.frame(height: 44)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Return crossing")
      .accessibilityValue(String(format: "%.2f nautical miles", mark.nm))
      .accessibilityAdjustableAction { select(index + ($0 == .increment ? 1 : -1)) }
  }
}
