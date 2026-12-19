import Coast
import SwiftUI

struct Chart: View {
  let model: ChartModel
  let chart: Snapshot
  let colors: ChartColors
  let projection: ChartProjection
  let increased: Bool
  @Environment(\.dynamicTypeSize) private var type
  let bulletin: ChartBulletin

  @GestureState private var moving: (Corner, Point)?

  private var preview: Snapshot {
    var next = chart
    if let (corner, point) = moving {
      next.move(first: corner == .a, to: point)
      next.stretches = nil
    }
    return next
  }

  private func handle(_ event: DragGesture.Value) -> (Corner, Point)? {
    guard !model.recording.showingIncident, model.selection.editing, model.inspection == nil,
      !model.expanded,
      let corner = projection.handle(in: chart, x: event.startLocation.x, y: event.startLocation.y),
      let anchor = corner == .a ? chart.first : chart.second
    else { return nil }
    return (
      corner,
      projection.point(
        x: projection.x(anchor) + event.translation.width,
        y: projection.y(anchor) + event.translation.height)
    )
  }

  private func canvasLabel(place: Point?, boat: Point?) -> String {
    let orientation = model.atHelm ? model.recording.orientation.label : "North up"
    var parts = ["\(orientation) chart, crosshair \(projection.center.coordinates)"]
    if let stay = model.recording.view.stay {
      parts.append(stay.headline)
    } else if let leg = model.recording.shown?.guidance {
      parts.append("Active leg \(leg.leg + 1), next \(leg.target)")
    }
    if let selection = model.recording.selection {
      parts.append("Rejoin point " + selection.join.point.minutes)
    }
    if let place { parts.append("Place " + place.minutes) }
    if let boat { parts.append("Boat point " + boat.minutes) }
    return parts.joined(separator: ", ")
  }

  var body: some View {
    VStack(spacing: 0) {
      status
      let panel = model.showingStops ? model.stopPanel : nil
      let bays = model.comparingBays ? model.bays : nil
      let place = bays == nil ? chart.selectedID.flatMap { model.listing($0)?.point } : bays?.place
      let boat = bays?.boat ?? panel?.boat
      let painter = ChartPainter(
        joinPoint: model.recording.selection?.join.point
          ?? model.recording.crossingPoint(projection.center),
        stay: model.recording.view.stay,
        changed: model.recording.staySamples?.changedPoints ?? [],
        guidanceIssues: model.recording.view.liveIssues,
        proposal: model.recording.view.offer?.check,
        draft: model.recording.boatDraft,
        omitted: model.recording.omitted,
        trip: model.recording.showingIncident ? model.recording.view.active : model.recording.shown,
        live: model.recording.showingIncident || model.recording.selected == nil
          ? model.recording.view.currentBoat : nil,
        stops: model.stopScene(projection), place: place, boat: boat,
        start: bays?.panel.setup.start ?? (panel?.page == .start ? panel?.target : nil),
        seabed: model.exploring ? model.areas.compactMap { model.gridLayers[$0.id] } : nil,
        route: model.overlay, hidden: model.hidden, marks: model.personal.waypoints, p: projection,
        colors: colors, chart: preview,
        matches: model.selection.matches, replacing: model.replacing, increased: increased,
        sample: model.sample && !model.recording.ready, bulletin: bulletin,
        selected: model.inspection?.id,
        gaps: model.expanded || model.inspection != nil)
      ZStack {
        Canvas(rendersAsynchronously: true) { context, _ in painter.render(&context) }
          .id(model.showingSuggestion)
          .transition(.opacity)
        if !model.recording.showingIncident {
          AlarmOverlay(recorder: model.recording, projection: projection, colors: colors)
        }
        if let mark = model.recording.view.selectedMOB, let point = mark.fix?.point {
          Color.clear.frame(width: 1, height: 1)
            .overlay(alignment: .bottom) {
              VStack(spacing: 0) {
                Label("#\(mark.number) · " + mark.quality, systemImage: mark.symbol)
                  .font(.footnote.bold()).padding(3).background(Color(colors.land))
                Image(systemName: "arrowtriangle.down.fill").font(.caption)
                  .background(Color(colors.land))
              }
              .fixedSize()
              .foregroundStyle(Color(colors.danger))
            }
            .position(x: projection.x(point), y: projection.y(point))
            .allowsHitTesting(false)
        }
      }
      .animation(.linear(duration: 0.13), value: model.showingSuggestion)
      .background(Color(colors.water))
      .contentShape(Rectangle())
      .clipped()
      .overlay(alignment: .topLeading) {
        let detail =
          model.exploring
          ? "For context only · 1/16′ · EMODnet" : chart.detailLabel(width: projection.width)
        Text(detail)
          .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.4)
          .frame(
            maxWidth: projection.width * (model.exploring ? 0.95 : 0.48), maxHeight: 28,
            alignment: .leading
          )
          .padding(3).background(Color(colors.water)).allowsHitTesting(false)
      }
      .onTapGesture { location in
        guard !model.recording.showingIncident else { return }
        if let selection = model.recording.selection, selection.task == nil,
          model.recording.view.offer == nil
        {
          selection.join.select(projection.point(x: location.x, y: location.y))
          selection.failure = nil
          return
        }
        model.tap(
          projection.point(x: location.x, y: location.y),
          projection: projection, bulletin: bulletin)
      }
      .gesture(
        DragGesture().updating($moving) { event, state, _ in
          state = handle(event)
        }.onEnded { event in
          if let (corner, point) = handle(event) {
            model.move(first: corner == .a, to: point)
            return
          }
          model.pan(projection.pan(dx: event.translation.width, dy: event.translation.height))
        }
      )
      .simultaneousGesture(
        MagnifyGesture().onEnded { event in
          model.zoom(projection.zoom(by: event.magnification))
        }
      )
      .simultaneousGesture(
        LongPressGesture().sequenced(before: DragGesture(minimumDistance: 0)).onEnded { value in
          guard !model.recording.showingIncident else { return }
          if case .second(true, let drag?) = value {
            model.saveMark(at: projection.point(x: drag.startLocation.x, y: drag.startLocation.y))
          }
        }
      )
      .allowsHitTesting(
        model.incidentCamera != nil
          || (model.tide == nil && !model.recording.showingIncident
            && model.recording.inspectedAlarm == nil)
      )
      .accessibilityElement()
      .accessibilityIdentifier("chart-canvas")
      .accessibilityLabel(Text(verbatim: canvasLabel(place: place, boat: boat)))
      .accessibilityValue(
        model.exploring
          ? "Seabed overview, 1/16 arc minute, for context only"
          : chart.detailLabel(width: projection.width)
      )
      .accessibilityHint(
        model.tide != nil
          ? "Back returns to chart controls."
          : "Use the direction and zoom controls below to move the chart."
      )
      .accessibilitySortPriority(
        model.recording.shown?.guidance == nil ? ReadingPriority.instrument : ReadingPriority.leg
      )
      .accessibilityActions {
        if let section = model.recording.shown?.guidance {
          Button("Show " + section.target) { model.pan(section.route.path[section.leg + 1]) }
          Button("Read instruments") { model.show(.list) }
          if model.atHelm, model.recording.view.offer == nil {
            if let selection = model.recording.selection, selection.task == nil {
              Button("Select nearest point on leg") { selection.join.select(projection.center) }
            } else if model.recording.view.canDetour && model.recording.selection == nil {
              Button("Rejoin") {
                model.recording.selection = JoinSelection(model)
                model.show(.inspection)
              }
              Button("Change destination") { model.changeDestination(projection) }
            }
          }
        }
      }
      footer
    }
  }

  private func headline(_ text: String, short: String) -> some View {
    Text(verbatim: type >= .xLarge ? short : text)
      .font(.headline).lineLimit(1).minimumScaleFactor(0.35)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var status: some View {
    let warnings = !bulletin.areaIDs.isEmpty
    let state = model.recording.view
    let pause =
      state.active == nil
      ? nil
      : state.status == .recording ? state.guidanceHold ?? state.upcoming : state.status.rawValue
    let deviating = state.active?.offCourse == true && state.active?.openStop == nil
    let alarm = "Off course" + (state.deviationMuted ? " · Muted" : "")
    let first = state.alarms.first
    let lead =
      first?.title ?? (deviating ? alarm : pause ?? (warnings ? bulletin.lead : model.notices[0]))
    let summary = first.map { item in
      item.location(state.alarmLeg) + " · \(state.alarms.count)"
        + (state.muted.contains(item.category) ? " · Muted" : "")
    }
    let label =
      (deviating ? alarm + ", " + state.deviationStatus + ", " : "")
      + (warnings ? bulletin.caption : lead + ", Warnings unavailable")
    let prefix = pause.map { $0 + ", " } ?? ""
    let reading = summary.map { lead + ", " + $0 } ?? "\(label), \(model.notices.count) map notices"
    let shortened =
      lead == "Overview and seed marks · context only" ? "Overview · context only" : lead
    let compact: String = {
      if first?.blocking == true { return "Closed" }
      if first != nil { return "Alert" }
      if shortened.hasPrefix("Overview") { return "Overview" }
      if shortened.hasPrefix("Arrival confirmed") { return "Arrived" }
      if shortened.hasPrefix("Incomplete") { return "Gaps" }
      return String(shortened.prefix(while: { $0 != "·" })).trimmingCharacters(in: .whitespaces)
    }()
    let source = model.sample ? "Test · " : ""
    let secondary = summary ?? (warnings ? bulletin.count : "Warnings unavailable")
    let note =
      type.isAccessibilitySize && !warnings && summary == nil ? "No warnings feed" : secondary
    let back = model.recording.inspectedAlarm != nil || model.inspection != nil
    let icon = back ? "arrow.uturn.backward" : model.expanded ? "chevron.up" : "chevron.down"
    return HStack(spacing: 8) {
      if model.recording.view.canMOB {
        MOBButton(recorder: model.recording, colors: colors)
      }
      Button {
        if model.recording.showingIncident { return }
        if model.recording.inspectedAlarm != nil {
          model.recording.closeAlarm()
          return
        }
        if let first {
          model.recording.inspect(first)
          return
        }
        model.toggleWarnings(bulletin)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            if first != nil || bulletin.gap != nil {
              Image(
                systemName: first?.blocking == true
                  ? "octagon.fill" : "exclamationmark.triangle.fill"
              )
              .resizable().scaledToFit().frame(width: 18, height: 18)
            }
            headline(
              state.canMOB && shortened.hasPrefix("Incomplete") ? "Chart gaps" : shortened,
              short: compact)
            if first != nil && state.status != .recording {
              Image(systemName: state.status.symbol).resizable().scaledToFit().frame(
                width: 18, height: 18)
            }
            if first == nil && !bulletin.summary.regional.isEmpty {
              Image(systemName: "cloud.bolt.rain.fill").resizable().scaledToFit().frame(
                width: 20, height: 18)
            }
            Image(systemName: icon).resizable().scaledToFit().frame(width: 16, height: 16)
          }
          .frame(maxHeight: 29)
          let uncertainty =
            !bulletin.summary.uncertain.isEmpty ? "Location uncertain" : bulletin.gap
          let extra = warnings && summary == nil && uncertainty != lead ? uncertainty : nil
          Text(verbatim: source + note + (extra.map { " · " + $0 } ?? ""))
            .font(.caption).bold().monospacedDigit().lineLimit(1).minimumScaleFactor(0.35)
            .frame(maxHeight: 26)
        }
        .padding(.leading, state.canMOB ? 0 : 10)
        .frame(minWidth: 56, maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: prefix + reading))
      .accessibilityHint(
        model.recording.inspectedAlarm != nil
          ? "Back"
          : first != nil
            ? "Inspect trip alert"
            : model.inspection == nil
              ? "Show or hide warnings and map notices" : "Return to the previous chart view"
      )
      .accessibilityShowsLargeContentViewer {
        Label(
          prefix + reading, systemImage: first?.blocking == true ? "octagon.fill" : "info.circle")
      }
      .accessibilityIdentifier("status")
      .accessibilitySortPriority(ReadingPriority.alert)
      if model.atHelm && model.recording.inspectedAlarm == nil {
        let camera = model.recording.orientation
        if camera.panned != nil {
          Button {
            model.recenter()
          } label: {
            Image(systemName: "viewfinder").resizable().scaledToFit().frame(width: 26, height: 26)
              .frame(width: 56, height: 56).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Recenter")
          .accessibilityIdentifier("helm-recenter")
        }
        Button {
          model.recording.toggleNorth()
        } label: {
          VStack(spacing: 3) {
            HStack(spacing: 4) {
              north
            }
            Text(type.isAccessibilitySize && camera.label.hasSuffix("held") ? "Held" : camera.label)
              .font(.caption.bold())
              .lineLimit(1).minimumScaleFactor(0.4).frame(height: 26)
          }
          .frame(width: camera.panned == nil ? 92 : 72, height: 56)
          .padding(.trailing, 6)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(camera.manualNorth ? "Course up" : "North up")
        .accessibilityValue(
          camera.label + ", top of chart " + String(Int(projection.rotation.rounded()) % 360)
            + " degrees true"
        )
        .accessibilityIdentifier("helm-orientation")
      } else {
        north.padding(.trailing, 10).accessibilityLabel("North up")
      }
    }
    .frame(height: 64)
    .background(Color(colors.ink), ignoresSafeAreaEdges: [])
    .foregroundStyle(Color(colors.land))
  }

  private var north: some View {
    HStack(spacing: 4) {
      Image(systemName: "location.north.fill").resizable().scaledToFit()
        .frame(width: 18, height: 18).rotationEffect(.degrees(-projection.rotation))
      Text("N").font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.4)
    }.frame(width: 44, height: 26)
      .accessibilityElement(children: .combine)
  }

  private var footer: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text("\(projection.scaleNM.formatted()) NM").monospacedDigit()
          .lineLimit(1).minimumScaleFactor(0.4)
          .frame(width: max(76, projection.scalePoints), height: 30, alignment: .leading)
        HStack(spacing: 0) {
          ForEach(0..<4) { i in
            Rectangle().fill(Color(i.isMultiple(of: 2) ? colors.ink : colors.land))
          }
        }
        .frame(width: projection.scalePoints, height: 6)
        .overlay(Rectangle().stroke(Color(colors.ink)))
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Scale at crosshair, \(projection.scaleNM.formatted()) nautical miles")
      if model.recording.focused?.notice?.credit.hasPrefix("[PING]") == true
        || bulletin.summary.ordered.contains(where: {
          $0.credit.hasPrefix("[PING]") && !$0.shapes.isEmpty
        }),
        let url = URL(string: "https://portail.ping-info-nautique.fr/")
      {
        Link(destination: url) {
          Text("PING").lineLimit(1).minimumScaleFactor(0.4)
            .frame(minWidth: 44, minHeight: 44).frame(width: 52, height: 44).contentShape(
              Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("PING navigation warnings")
        .accessibilityShowsLargeContentViewer()
      }
      if let url = URL(string: "https://www.openstreetmap.org/copyright") {
        Link(destination: url) {
          Text(Overview.credit).lineLimit(2).minimumScaleFactor(0.35)
            .multilineTextAlignment(.trailing)
            .frame(minWidth: 44, minHeight: 44)
            .frame(maxWidth: .infinity, maxHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer()
      }
    }
    .padding(.horizontal, 10)
    .font(.subheadline)
    .frame(height: 44)
    .background(Color(colors.water))
  }
}

private struct ChartPainter {
  let joinPoint: Point?
  let stay: Stay?
  let changed: [Point]
  let guidanceIssues: [LegIssue]
  let proposal: FollowCheck?
  let draft, omitted: [Point]
  let trip: FreeTrip?
  let live: TripFix?

  let stops: StopScene
  let place, boat, start: Point?

  let seabed: [SeabedLayer]?
  let route: PlotOverlay
  let hidden: Set<ChartLayer>
  let marks: [Feature]
  let p: ChartProjection
  let colors: ChartColors
  let chart: Snapshot
  var overview: [Feature] { Overview.features }
  let matches: [Feature]
  let replacing: UUID?
  let increased: Bool
  let sample: Bool
  let bulletin: ChartBulletin
  let selected: String?
  let gaps: Bool
  var frame: CGRect { CGRect(x: 0, y: 0, width: p.width, height: p.height) }
  var stroke: CGFloat { increased ? 2.5 : 1.5 }

  func position(_ point: Point) -> CGPoint { CGPoint(x: p.x(point), y: p.y(point)) }

  func boundary(_ area: Bounds) -> Path {
    Path { line in
      line.move(to: position(Point(area.west, area.north)))
      line.addLine(to: position(Point(area.east, area.north)))
      line.addLine(to: position(Point(area.east, area.south)))
      line.addLine(to: position(Point(area.west, area.south)))
      line.closeSubpath()
    }
  }

  func path(_ feature: Feature) -> Path {
    Path { result in
      for ring in feature.paths {
        guard let first = ring.first else { continue }
        result.move(to: position(first))
        for point in ring.dropFirst() { result.addLine(to: position(point)) }
        if first == ring.last { result.closeSubpath() }
      }
    }
  }

  func hatch(_ context: inout GraphicsContext, box: Path) {
    let visible = box.boundingRect.intersection(frame)
    guard !visible.isNull else { return }
    var lines = context
    lines.clip(to: box)
    let stripes = Path { path in
      for x in stride(from: visible.minX - visible.height, through: visible.maxX, by: 10) {
        path.move(to: CGPoint(x: x, y: visible.maxY))
        path.addLine(to: CGPoint(x: x + visible.height, y: visible.minY))
      }
    }
    lines.stroke(stripes, with: .color(Color(colors.unknown)), lineWidth: stroke)
  }

  func symbol(
    _ feature: Feature, in context: inout GraphicsContext, size: CGFloat, selected: Bool = false
  ) {
    let point = position(feature.position)
    guard frame.contains(point) else { return }
    let mark = MarkShape(feature.kind)
    let path = Path { result in
      if mark == .circle {
        result.addEllipse(
          in: CGRect(x: point.x - size, y: point.y - size, width: size * 2, height: size * 2))
      } else {
        let count = mark == .star ? 10 : (mark == .triangle ? 3 : 4)
        for i in 0..<count {
          let angle = Double(i) * 2 * .pi / Double(count) + (mark == .square ? .pi / 4 : 0)
          let radius = mark == .star && !i.isMultiple(of: 2) ? size / 2 : size
          let vertex = CGPoint(x: point.x + radius * sin(angle), y: point.y - radius * cos(angle))
          if i == 0 { result.move(to: vertex) } else { result.addLine(to: vertex) }
        }
        result.closeSubpath()
      }
    }
    context.fill(path, with: .color(Color(selected ? colors.track : colors.land)))
    context.stroke(
      path, with: .color(Color(selected ? colors.land : colors.ink)), lineWidth: stroke)
  }

  func mask(_ regions: [Bounds]) -> Path {
    Path { path in
      for region in regions { path.addPath(boundary(region)) }
    }
  }

  func detail(
    _ context: inout GraphicsContext, regions: [Bounds], features: [Feature], base: Bool = false
  ) {
    guard regions.contains(where: { boundary($0).boundingRect.intersects(frame) }) else { return }
    var clipped = context
    clipped.clip(to: mask(regions))
    for hole in chart.holes { clipped.clip(to: boundary(hole), options: .inverse) }
    if base {
      for layer in ["land", "water"] {
        for shape in features where shape.kind == layer {
          clipped.fill(
            path(shape), with: .color(Color(layer == "land" ? colors.land : colors.water)),
            style: FillStyle(eoFill: true))
        }
      }
      return
    }
    var occupied = [CGRect(x: frame.midX - 24, y: frame.midY - 24, width: 48, height: 48)]
    if let pair = route.pair {
      for mark in [pair.out, pair.back].compactMap({ $0 }) {
        let center = position(mark.point)
        occupied.append(CGRect(x: center.x - 105, y: center.y - 76, width: 210, height: 152))
      }
    }
    if let trip {
      let home = position(trip.home.point)
      occupied.append(CGRect(x: home.x - 64, y: home.y - 55, width: 128, height: 66))
      if let guidance = trip.guidance {
        let target = position(guidance.route.path[guidance.leg + 1])
        occupied.append(CGRect(x: target.x - 100, y: target.y - 80, width: 200, height: 100))
      }
    }
    if let live {
      let boat = position(live.point)
      occupied.append(CGRect(x: boat.x - 32, y: boat.y - 32, width: 64, height: 64))
    }
    for shape in features where shape.kind != "land" && shape.kind != "water" {
      guard !shape.plainListing, shape.visible(hiding: hidden) else { continue }
      let line = path(shape)
      let danger =
        shape.prohibited
        || ["danger", "hazard", "rock", "wreck", "obstruction", "restricted_area", "restriction"]
          .contains(shape.kind)
      let ink = Color(danger ? colors.danger : colors.ink)
      clipped.stroke(line, with: .color(ink), lineWidth: danger ? stroke + 1 : stroke)
      let point = position(shape.position)
      guard frame.contains(point) else { continue }
      if danger {
        let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        clipped.fill(ring, with: .color(Color(colors.land)))
        clipped.stroke(ring, with: .color(ink), lineWidth: stroke)
        clipped.draw(Text("!").font(.caption.bold()).foregroundColor(ink), at: point)
      } else if shape.paths.first?.count == 1 || ["pier", "light", "marina"].contains(shape.kind) {
        symbol(shape, in: &clipped, size: p.span < 0.2 ? 6 : 3)
      }
      guard p.span < 0.12, !hidden.contains(.names), let name = shape.name else { continue }
      let label = clipped.resolve(
        Text(name).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundColor(
          ink))
      let size = label.measure(in: frame.size)
      let box = CGRect(
        x: point.x - size.width / 2, y: point.y + 10, width: size.width, height: size.height)
      guard frame.contains(box), !occupied.contains(where: { $0.intersects(box) }) else { continue }
      clipped.fill(Path(box.insetBy(dx: -2, dy: -1)), with: .color(Color(colors.land)))
      clipped.draw(label, in: box)
      occupied.append(box.insetBy(dx: -5, dy: -3))
    }
  }

  func seed(_ context: inout GraphicsContext) {
    var occupied: [CGRect] = []
    for mark in overview.reversed() where mark.kind != "land" {
      guard mark.visible(hiding: hidden) else { continue }
      let point = position(mark.position)
      guard frame.contains(point) else { continue }
      if mark.kind != "place" {
        guard p.span < 18 else { continue }
        if chart.hasDetail(at: mark.position) {
          continue
        }
        symbol(mark, in: &context, size: 4)
      }
      guard !hidden.contains(.names) else { continue }
      let label = context.resolve(
        Text(mark.title).font(.system(.subheadline, design: .rounded).weight(.semibold))
          .foregroundColor(Color(colors.ink)))
      let size = label.measure(in: frame.size)
      let box = CGRect(
        x: point.x - size.width / 2, y: point.y + 6, width: size.width, height: size.height)
      guard frame.contains(box), !occupied.contains(where: { $0.intersects(box) }) else { continue }
      context.fill(Path(box.insetBy(dx: -2, dy: -1)), with: .color(Color(colors.land)))
      context.draw(label, in: box)
      occupied.append(box.insetBy(dx: -8, dy: -4))
    }
  }

  func render(_ context: inout GraphicsContext) {
    if let seabed {
      drawSeabed(&context, layers: seabed, projection: p, colors: colors)
      return
    }
    for land in overview where land.kind == "land" {
      let polygon = path(land)
      context.fill(polygon, with: .color(Color(colors.land)), style: FillStyle(eoFill: true))
      context.stroke(polygon, with: .color(Color(colors.ink)), lineWidth: stroke)
    }
    let edge = boundary(.basin)
    context.stroke(
      edge, with: .color(Color(colors.unknown)),
      style: StrokeStyle(lineWidth: stroke, dash: [6, 4]))
    if p.span < 5 {
      if let patches = chart.detail {
        for patch in patches {
          detail(&context, regions: patch.regions, features: patch.features, base: true)
        }
      } else if let area = chart.area {
        detail(&context, regions: [area], features: chart.features, base: true)
      }
    }
    drawStops(&context)
    if let patches = chart.detail {
      if p.span < 5 {
        for patch in patches {
          detail(&context, regions: patch.regions, features: patch.features)
        }
      }
      for patch in patches where !patch.restrictions.isEmpty {
        var warning = context
        warning.clip(to: mask(patch.verified))
        for old in patch.restrictions {
          warning.stroke(
            path(old), with: .color(Color(colors.unknown)),
            style: StrokeStyle(lineWidth: stroke + 1, dash: [2, 5]))
          let point = position(old.position)
          warning.stroke(
            Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18)),
            with: .color(Color(colors.unknown)), lineWidth: stroke + 1)
        }
      }
      for hole in chart.holes { hatch(&context, box: boundary(hole)) }
      if let replacing {
        for loss in chart.lostDetail(replacing: replacing, proposal: chart.selection) {
          let visible = boundary(loss).boundingRect.intersection(frame)
          guard !visible.isNull else { continue }
          var marks = context
          marks.clip(to: boundary(loss))
          let crosses = Path { path in
            for x in stride(from: visible.minX + 5, through: visible.maxX, by: 20) {
              for y in stride(from: visible.minY + 5, through: visible.maxY, by: 20) {
                path.move(to: CGPoint(x: x - 3, y: y - 3))
                path.addLine(to: CGPoint(x: x + 3, y: y + 3))
                path.move(to: CGPoint(x: x + 3, y: y - 3))
                path.addLine(to: CGPoint(x: x - 3, y: y + 3))
              }
            }
          }
          marks.stroke(crosses, with: .color(Color(colors.unknown)), lineWidth: stroke)
        }
      }
      for patch in patches {
        context.stroke(
          boundary(patch.area), with: .color(Color(colors.ink)), lineWidth: stroke + 1)
      }
    } else if let area = chart.area {
      if p.span < 5 { detail(&context, regions: [area], features: chart.features) }
      context.stroke(boundary(area), with: .color(Color(colors.track)), lineWidth: stroke + 1)
      var coverage = context
      coverage.clip(to: boundary(area))
      for hole in chart.holes { hatch(&coverage, box: boundary(hole)) }
    }
    if gaps { unchecked(&context) }
    seed(&context)
    if !hidden.contains(.personal) {
      for mark in marks where frame.contains(position(mark.position)) {
        let at = position(mark.position)
        context.draw(Text("⚑").font(.headline.bold()).foregroundColor(Color(colors.track)), at: at)
        if !hidden.contains(.names), p.span < 1 {
          context.draw(
            Text(mark.title).font(.subheadline).foregroundColor(Color(colors.ink)),
            at: CGPoint(x: at.x, y: at.y + 16))
        }
      }
    }
    for stretch in chart.stretches ?? [] {
      let segment = Path { path in
        path.move(to: position(stretch.start))
        for point in Geodesic(stretch.start, stretch.end)?.vertices ?? [stretch.end] {
          path.addLine(to: position(point))
        }
      }
      let dash: [CGFloat]
      switch stretch.state {
      case .saved: dash = []
      case .proposed: dash = [10, 7]
      case .uncovered: dash = [1, 7]
      }
      context.stroke(segment, with: .color(Color(colors.land)), lineWidth: stroke + 6)
      let ink = stretch.state == .uncovered ? colors.unknown : colors.track
      context.stroke(
        segment, with: .color(Color(ink)),
        style: StrokeStyle(lineWidth: stroke + 2, lineCap: .round, dash: dash))
    }
    if let selection = chart.selection {
      let box = boundary(selection)
      var unsupported = context
      unsupported.clip(to: edge, options: .inverse)
      hatch(&unsupported, box: box)
      context.stroke(box, with: .color(Color(colors.land)), lineWidth: 5)
      context.stroke(
        box, with: .color(Color(colors.track)),
        style: StrokeStyle(lineWidth: 3, dash: [9, 4]))
    }
    for (key, value) in [("A", chart.first), ("B", chart.second)] {
      guard let value else { continue }
      let point = position(value)
      let box = CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
      let shape = key == "A" ? Path(box) : Path(ellipseIn: box)
      context.stroke(shape, with: .color(Color(colors.land)), lineWidth: 5)
      context.fill(shape, with: .color(Color(colors.track)))
      context.draw(Text(key).font(.headline.bold()).foregroundColor(Color(colors.land)), at: point)
    }
    for feature in matches + [chart.selected].compactMap({ $0 })
    where feature.visible(hiding: hidden) && !feature.plainListing {
      var highlight = context
      if let area = chart.area, chart.features.contains(where: { $0.id == feature.id }) {
        let regions =
          chart.detail?.filter { $0.features.contains(feature) }.flatMap(\.regions) ?? [area]
        highlight.clip(to: mask(regions))
        for hole in chart.holes { highlight.clip(to: boundary(hole), options: .inverse) }
      }
      highlight.stroke(path(feature), with: .color(Color(colors.land)), lineWidth: 6)
      highlight.stroke(path(feature), with: .color(Color(colors.track)), lineWidth: 3)
      symbol(feature, in: &highlight, size: 9, selected: true)
    }
    drawTargets(&context)
    notices(&context)
    plot(&context)
    let center = position(p.center)
    let reticle = Path { path in
      for sign in [-1.0, 1.0] {
        path.move(to: CGPoint(x: center.x + 11 * sign, y: center.y))
        path.addLine(to: CGPoint(x: center.x + 23 * sign, y: center.y))
        path.move(to: CGPoint(x: center.x, y: center.y + 11 * sign))
        path.addLine(to: CGPoint(x: center.x, y: center.y + 23 * sign))
      }
    }
    if let pair = route.pair {
      for (home, mark) in [(false, pair.out), (true, pair.back)] {
        guard let mark else { continue }
        let at = position(mark.point)
        let sign: CGFloat = home ? 1 : -1
        let tick = Path { path in
          path.move(to: CGPoint(x: at.x - 10, y: at.y + sign * 12))
          path.addLine(to: at)
          path.addLine(to: CGPoint(x: at.x + 10, y: at.y + sign * 12))
          path.move(to: CGPoint(x: at.x - 14, y: at.y))
          path.addLine(to: CGPoint(x: at.x + 14, y: at.y))
        }
        let ink = Color(home ? colors.ink : colors.track)
        context.stroke(tick, with: .color(Color(colors.land)), lineWidth: 7)
        context.stroke(tick, with: .color(ink), lineWidth: 3)
        let title = context.resolve(
          Text(home ? "Home" : "Outward").font(.caption.bold()).foregroundColor(ink))
        let size = title.measure(in: frame.size)
        let box = CGRect(
          x: min(max(4, at.x - size.width / 2), frame.width - size.width - 4),
          y: at.y + sign * (17 + size.height / 2) - size.height / 2,
          width: size.width, height: size.height)
        if frame.contains(at), frame.contains(box) {
          context.fill(Path(box.insetBy(dx: -3, dy: -1)), with: .color(Color(colors.land)))
          context.draw(title, in: box)
        }
      }
    } else {
      context.stroke(reticle, with: .color(Color(colors.land)), lineWidth: 6)
      context.stroke(reticle, with: .color(Color(colors.track)), lineWidth: 3)
    }
    drawRecording(&context)
    if sample {
      let boat = CGPoint(x: p.width * 0.32, y: p.height * 0.8)
      let course = Path { path in
        path.move(to: boat)
        path.addLine(to: CGPoint(x: p.width * 0.21, y: p.height * 0.45))
      }
      context.stroke(course, with: .color(Color(colors.land)), lineWidth: 7)
      context.stroke(course, with: .color(Color(colors.track)), lineWidth: 3)
      context.draw(Image(systemName: "location.north.fill"), at: boat)
      guard bulletin.areaIDs.isEmpty else { return }
      var alert = context.resolve(Image(systemName: "exclamationmark.triangle.fill"))
      alert.shading = .color(Color(colors.danger))
      context.draw(
        alert,
        at: CGPoint(x: p.width * 0.7, y: p.height * 0.25))
    }
  }
}

extension ChartPainter {
  func drawRecording(_ context: inout GraphicsContext) {
    for segment in trip?.segments ?? [] {
      let path = Path { line in
        guard let first = segment.path.first else { return }
        line.move(to: position(first.point))
        for sample in segment.path.dropFirst() { line.addLine(to: position(sample.point)) }
      }
      context.stroke(path, with: .color(Color(colors.land)), lineWidth: stroke + 6)
      context.stroke(path, with: .color(Color(colors.track)), lineWidth: stroke + 2)
      if let at = segment.samples.first {
        let point = position(at.point)
        let mark = Path(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
        context.fill(mark, with: .color(Color(colors.land)))
        context.stroke(mark, with: .color(Color(colors.track)), lineWidth: 2)
      }
    }
    drawGuidance(&context)
    if let trip {
      let home = position(trip.home.point)
      let destination = trip.guidance.map { $0.route.path[$0.leg + 1] }
      if destination != trip.home.point {
        let label = context.resolve(
          Text("Home").font(.caption.bold()).foregroundColor(Color(colors.ink)))
        let size = label.measure(in: frame.size)
        let box = CGRect(
          x: home.x - size.width / 2, y: home.y - 12 - size.height, width: size.width,
          height: size.height)
        if frame.contains(box) {
          context.fill(Path(box.insetBy(dx: -4, dy: -2)), with: .color(Color(colors.land)))
          context.draw(label, in: box)
        }
      }
      if trip.end == nil && (live == nil || trip.openGap != nil) {
        let at = position(trip.last.point)
        let ring = Path(ellipseIn: CGRect(x: at.x - 11, y: at.y - 11, width: 22, height: 22))
        context.stroke(ring, with: .color(Color(colors.land)), lineWidth: 6)
        context.stroke(
          ring, with: .color(Color(colors.unknown)), style: StrokeStyle(lineWidth: 3, dash: [4, 3]))
      }
    }
    if let live {
      let at = position(live.point)
      if let course = live.courseTrue, let speed = live.speedKnots, speed >= 2 {
        let angle = (course - p.rotation) * .pi / 180
        let bow = Path { line in
          line.move(to: at)
          line.addLine(to: CGPoint(x: at.x + sin(angle) * 18, y: at.y - cos(angle) * 18))
        }
        context.stroke(bow, with: .color(Color(colors.land)), lineWidth: 8)
        context.stroke(bow, with: .color(Color(colors.track)), lineWidth: 4)
      }
      let dot = Path(ellipseIn: CGRect(x: at.x - 7, y: at.y - 7, width: 14, height: 14))
      context.stroke(dot, with: .color(Color(colors.land)), lineWidth: 6)
      context.fill(dot, with: .color(Color(colors.track)))
    }
  }

  func unchecked(_ context: inout GraphicsContext) {
    for check in bulletin.summary.checks where check.gap != nil {
      let box = boundary(check.bounds).boundingRect.intersection(frame)
      guard !box.isNull else { continue }
      var clipped = context
      clipped.clip(to: boundary(check.bounds))
      let pattern = Path { marks in
        for x in stride(from: box.minX + 8, through: box.maxX, by: 32) {
          for y in stride(from: box.minY + 8, through: box.maxY, by: 32) {
            if check.family == .navigation {
              marks.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
            } else {
              marks.move(to: CGPoint(x: x + 12, y: y + 14))
              marks.addLine(to: CGPoint(x: x + 18, y: y + 14))
            }
          }
        }
      }
      clipped.stroke(pattern, with: .color(Color(colors.unknown)), lineWidth: stroke)
    }
  }

  func notices(_ context: inout GraphicsContext) {
    let all = bulletin.summary.current + bulletin.summary.upcoming
    let sequence = all.reversed().filter { $0.id != selected } + all.filter { $0.id == selected }
    let current = Set(bulletin.summary.current.map(\.id))
    var labels = [CGRect(x: frame.midX - 26, y: frame.midY - 26, width: 52, height: 52)]
    for notice in all {
      for shape in notice.shapes {
        let anchor: Point?
        switch shape {
        case .point(let p): anchor = p
        case .line(let points): anchor = points.first
        case .polygon(let rings): anchor = rings.first?.first
        }
        if let anchor {
          let p = position(anchor)
          labels.append(CGRect(x: p.x - 18, y: p.y - 18, width: 36, height: 36))
        }
      }
    }
    for notice in sequence where notice.intersects(bulletin.viewport) {
      let active = current.contains(notice.id)
      let ink = Color(active ? colors.danger : colors.unknown)
      let surface = Color(colors.land)
      let focused = notice.id == selected
      for shape in notice.shapes {
        let paths: [[Point]]
        switch shape {
        case .polygon(let rings): paths = rings
        case .line(let route): paths = [route]
        case .point(let point): paths = [[point]]
        }
        let outline = path(Feature(id: notice.id, kind: "notice", paths: paths))
        let width = stroke + (focused ? 3 : 1)
        if focused {
          context.stroke(outline, with: .color(Color(colors.track)), lineWidth: width + 8)
        }
        context.stroke(outline, with: .color(surface), lineWidth: width + 3)
        context.stroke(
          outline, with: .color(ink),
          style: StrokeStyle(lineWidth: width, dash: active ? [] : [8, 5]))
        guard let first = paths.first?.first else { continue }
        let point = position(first)
        guard frame.contains(point) else { continue }
        let radius = focused ? 14.0 : 10.0
        let badge = Path { path in
          let sides = active ? 8 : 4
          for i in 0..<sides {
            let angle = (Double(i) + (active ? 0.5 : 0)) * 2 * .pi / Double(sides)
            let v = CGPoint(x: point.x + radius * sin(angle), y: point.y - radius * cos(angle))
            if i == 0 { path.move(to: v) } else { path.addLine(to: v) }
          }
          path.closeSubpath()
        }
        if focused { context.stroke(badge, with: .color(Color(colors.track)), lineWidth: 8) }
        context.stroke(badge, with: .color(surface), lineWidth: 5)
        context.fill(badge, with: .color(active ? ink : surface))
        context.stroke(badge, with: .color(ink), lineWidth: stroke)
        let glyph = !active ? "+" : (notice.kind == .closure ? "−" : "!")
        context.draw(
          Text(glyph).font(.system(size: 15, weight: .bold)).foregroundColor(
            active ? surface : ink), at: point)
        let text = context.resolve(
          Text(active ? "Now" : "Later").font(.caption.bold()).foregroundColor(ink))
        let size = text.measure(in: frame.size)
        for side in [1.0, -1.0] {
          let x = side > 0 ? point.x + 30 : point.x - 30 - size.width
          let box = CGRect(
            x: x, y: point.y - size.height / 2, width: size.width, height: size.height)
          let plate = box.insetBy(dx: -2, dy: -2)
          if frame.contains(plate), !labels.contains(where: { $0.intersects(plate) }) {
            context.fill(Path(plate), with: .color(surface))
            context.draw(text, in: box)
            labels.append(plate)
            break
          }
        }
      }
    }
  }
}

struct PlotOverlay: Sendable {
  var points: [Point] = []
  var issues: [LegIssue] = []
  var focus: Int?
  var measuring = false
  var preview: [Geodesic] = []
  var rulerLeg: Int?
  var foot: Point?
  var companion: [Point] = []
  var pair: SeaPair?
}

extension ChartPainter {
  private func compassArrow(_ degrees: Double) -> String {
    ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"][Int((degrees / 45).rounded()) % 8]
  }
  func plot(_ context: inout GraphicsContext) {
    func track(_ a: Point, _ b: Point) -> Path {
      Path { line in
        line.move(to: position(a))
        for v in Geodesic(a, b)?.vertices ?? [b] { line.addLine(to: position(v)) }
      }
    }
    let surface = Color(colors.land)
    let ink = Color(colors.track)
    let danger = Color(colors.danger)
    let unchecked = Color(colors.unknown)
    for (a, b) in zip(route.companion, route.companion.dropFirst()) {
      let line = track(a, b)
      context.stroke(line, with: .color(surface), lineWidth: stroke + 6)
      context.stroke(line, with: .color(Color(colors.ink)), lineWidth: stroke)
    }
    for (i, pair) in zip(route.points, route.points.dropFirst()).enumerated() {
      let line = track(pair.0, pair.1)
      let width = stroke + (route.rulerLeg == i ? 4 : 1)
      context.stroke(line, with: .color(surface), lineWidth: width + 8)
      if !route.measuring && route.issues.isEmpty {
        context.stroke(
          line, with: .color(unchecked), style: StrokeStyle(lineWidth: width + 6, dash: [8, 6]))
      }
      context.stroke(line, with: .color(surface), lineWidth: width + 2)
      context.stroke(line, with: .color(ink), lineWidth: width)
      if let leg = Geodesic(pair.0, pair.1) {
        let at = position(leg.point(at: leg.meters / 2))
        if frame.contains(at) {
          let label = Text(" \(i+1) " + compassArrow(leg.bearing)).font(.caption.bold())
            .foregroundColor(ink)
          context.fill(
            Path(CGRect(x: at.x - 19, y: at.y - 10, width: 38, height: 20)), with: .color(surface))
          context.draw(label, at: at)
        }
      }
    }
    for gap in route.issues where gap.clearanceGap {
      let line = track(gap.start, gap.end)
      context.stroke(
        line, with: .color(unchecked), style: StrokeStyle(lineWidth: stroke + 7, dash: [8, 6]))
      context.stroke(line, with: .color(surface), lineWidth: stroke + 3)
      context.stroke(line, with: .color(ink), lineWidth: stroke + 1)
    }
    for leg in route.preview {
      context.stroke(
        track(leg.start, leg.end), with: .color(ink),
        style: StrokeStyle(lineWidth: stroke + 1, dash: [3, 5]))
    }
    for (i, v) in route.points.enumerated() {
      let at = position(v)
      let rect = CGRect(x: at.x - 7, y: at.y - 7, width: 14, height: 14)
      let badge = i == 0 ? Path(rect) : Path(ellipseIn: rect)
      context.fill(badge, with: .color(surface))
      context.stroke(badge, with: .color(ink), lineWidth: stroke + 1)
    }
    if let foot = route.foot {
      context.stroke(
        track(chart.center, foot), with: .color(unchecked),
        style: StrokeStyle(lineWidth: stroke, dash: [3, 3]))
      context.stroke(
        Path(ellipseIn: CGRect(x: p.x(foot) - 6, y: p.y(foot) - 6, width: 12, height: 12)),
        with: .color(ink), lineWidth: 3)
    }
    for i in route.issues.indices.sorted(by: { route.issues[$0].rank < route.issues[$1].rank }) {
      let issue = route.issues[i]
      let focused = route.focus == i
      guard issue.blocking || focused || issue.shortfall else { continue }
      let line = track(issue.start, issue.end)
      let stop = issue.kind == .stop
      if focused {
        context.stroke(line, with: .color(Color(colors.ink)), lineWidth: 18)
        context.stroke(line, with: .color(surface), lineWidth: 14)
      }
      if issue.shortfall {
        context.stroke(line, with: .color(surface), lineWidth: 14)
        context.stroke(
          line, with: .color(unchecked), style: StrokeStyle(lineWidth: 12, dash: [4, 3]))
        context.stroke(line, with: .color(ink), lineWidth: 2)
      } else if issue.isEstimate {
        context.stroke(line, with: .color(ink), lineWidth: 6)
        continue
      } else {
        context.stroke(
          line, with: .color(stop ? danger : unchecked),
          style: StrokeStyle(
            lineWidth: focused ? 10 : 6, lineCap: .round, dash: stop ? [] : [6, 8]))
      }
      for point in [issue.start, issue.end] {
        let at = position(point)
        let radius = focused ? 14.0 : 10
        let badge = Path { path in
          for n in 0..<8 {
            let a = (Double(n) + 0.5) * Double.pi / 4
            let v = CGPoint(x: at.x + radius * cos(a), y: at.y + radius * sin(a))
            if n == 0 { path.move(to: v) } else { path.addLine(to: v) }
          }
          path.closeSubpath()
        }
        context.stroke(badge, with: .color(surface), lineWidth: 4)
        context.fill(badge, with: .color(stop ? danger : unchecked))
        context.draw(
          Text(stop ? "−" : issue.shortfall ? "!" : "?").font(.headline.bold()).foregroundColor(
            surface), at: at)
      }
    }
  }
}

extension ChartPainter {
  func drawStops(_ context: inout GraphicsContext) {
    for group in stops.groups {
      let point = position(group.point)
      let ink = Color(group.personal ? colors.track : colors.ink)
      let side: Double = group.ids.count == 1 ? 12 : 24
      let rect = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
      let box = Path(roundedRect: rect, cornerRadius: group.personal ? 0 : 5)
      context.fill(box, with: .color(Color(colors.land)))
      context.stroke(box, with: .color(ink), lineWidth: stroke)
      if group.ids.count > 1 {
        context.draw(
          Text(group.ids.count > 99 ? "+" : String(group.ids.count)).font(.caption.bold())
            .foregroundColor(ink), at: point)
      } else if group.personal {
        context.fill(Path(rect.insetBy(dx: 3, dy: 3)), with: .color(ink))
      }
    }
  }

  func drawTargets(_ context: inout GraphicsContext) {
    for (index, mark) in [place, boat, start].enumerated() {
      guard let mark else { continue }
      let point = position(mark)
      let x = point.x
      let y = point.y
      let outline = Path { path in
        switch index {
        case 0: path.addRect(CGRect(x: x - 16, y: y - 16, width: 32, height: 32))
        case 1:
          path.move(to: CGPoint(x: x, y: y - 10))
          path.addLine(to: CGPoint(x: x + 8, y: y + 9))
          path.addLine(to: CGPoint(x: x - 8, y: y + 9))
          path.closeSubpath()
        default: path.addEllipse(in: CGRect(x: x - 9, y: y - 9, width: 18, height: 18))
        }
      }
      context.stroke(outline, with: .color(Color(colors.land)), lineWidth: stroke + 5)
      context.stroke(
        outline, with: .color(Color(index == 0 ? colors.ink : colors.track)), lineWidth: stroke + 1)
    }
  }
}

extension ChartPainter {
  func drawGuidance(_ context: inout GraphicsContext) {
    let surface = Color(colors.land)
    let track = Color(colors.track)
    let unknown = Color(colors.unknown)
    func path(_ a: Point, _ b: Point) -> Path {
      Path { line in
        line.move(to: position(a))
        for vertex in Geodesic(a, b)?.vertices ?? [b] { line.addLine(to: position(vertex)) }
      }
    }
    func line(_ points: [Point], _ color: Color, _ dash: [CGFloat]) {
      for (a, b) in zip(points, points.dropFirst()) {
        context.stroke(
          path(a, b), with: .color(color), style: StrokeStyle(lineWidth: stroke + 1, dash: dash))
      }
    }
    for section in trip?.sections ?? [] where section.end != nil {
      line(section.route.path, Color(colors.ink), [2, 7])
    }
    line(omitted, unknown, [2, 5])
    if let proposal {
      line(proposal.route.back, Color(colors.ink), [2, 4, 9, 4])
      line(proposal.route.path, Color(colors.ink), [9, 6])
    } else {
      line(draft, Color(colors.ink), [9, 6])
    }
    if let stay {
      line(stay.path, surface, [])
      line(stay.path, track, [10, 5])
      for point in changed {
        let at = position(point)
        let glyph = Path(CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12))
        context.stroke(glyph, with: .color(surface), lineWidth: 7)
        context.stroke(glyph, with: .color(Color(colors.ink)), lineWidth: 3)
      }
      if let held = trip?.guidance { line(held.route.path, Color(colors.ink), [2, 7]) }
    }
    let active = stay == nil ? trip?.guidance : nil
    if let active {
      let points = active.route.path
      if let trip, trip.offCourse || joinPoint != nil {
        let diameter = trip.deviationNM * 2 * p.scalePoints / p.scaleNM
        if diameter.isFinite, diameter < 1_000_000 {
          let limit = path(points[active.leg], points[active.leg + 1]).strokedPath(
            StrokeStyle(lineWidth: diameter, lineCap: .round, lineJoin: .round))
          context.stroke(limit, with: .color(surface), lineWidth: stroke + 3)
          context.stroke(
            limit, with: .color(unknown), style: StrokeStyle(lineWidth: stroke, dash: [5, 5]))
        }
      }
      for i in (active.leg..<(points.count - 1)).reversed() {
        let course = path(points[i], points[i + 1])
        let width = stroke + (i == active.leg ? 4 : 0)
        context.stroke(course, with: .color(surface), lineWidth: width + 10)
        context.stroke(
          course, with: .color(unknown), style: StrokeStyle(lineWidth: width + 7, dash: [9, 6]))
        context.stroke(course, with: .color(surface), lineWidth: width + 3)
        context.stroke(course, with: .color(track), lineWidth: width)
      }
    }
    if let proposal {
      for point in proposal.route.path.dropFirst().dropLast() {
        let at = position(point)
        let bend = Path(CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12))
        context.fill(bend, with: .color(surface))
        context.stroke(bend, with: .color(Color(colors.ink)), lineWidth: stroke + 1)
      }
    }
    let issues =
      (active == nil ? [] : guidanceIssues) + (proposal?.active.issues ?? [])
      + (proposal?.back?.issues ?? [])
    let returnIssues = stay?.clock?.rows.flatMap { $0.checks.issues } ?? []
    for issue in (issues + returnIssues).sorted(by: { $0.rank < $1.rank }) {
      if !issue.blocking && !issue.shortfall {
        let route = path(issue.start, issue.end)
        context.stroke(
          route, with: .color(unknown), style: StrokeStyle(lineWidth: stroke, dash: [2, 9]))
        continue
      }
      let danger = issue.kind == .stop
      let route = path(issue.start, issue.end)
      context.stroke(route, with: .color(surface), lineWidth: 13)
      context.stroke(
        route, with: .color(danger ? Color(colors.danger) : unknown),
        style: StrokeStyle(lineWidth: 10, dash: danger ? [] : issue.shortfall ? [3, 4] : [9, 7]))
      if danger {
        var symbol = context.resolve(Image(systemName: "octagon.fill"))
        symbol.shading = .color(Color(colors.danger))
        context.draw(symbol, at: position(issue.start))
      }
    }
    if let joinPoint {
      let at = position(joinPoint)
      let ring = Path(ellipseIn: CGRect(x: at.x - 16, y: at.y - 16, width: 32, height: 32))
      context.stroke(ring, with: .color(surface), lineWidth: 8)
      context.stroke(ring, with: .color(Color(colors.ink)), lineWidth: 4)
    }
    guard let active else { return }
    let point = position(active.route.path[active.leg + 1])
    let diamond = Path { line in
      line.move(to: CGPoint(x: point.x, y: point.y - 10))
      line.addLine(to: CGPoint(x: point.x + 10, y: point.y))
      line.addLine(to: CGPoint(x: point.x, y: point.y + 10))
      line.addLine(to: CGPoint(x: point.x - 10, y: point.y))
      line.closeSubpath()
    }
    context.stroke(diamond, with: .color(surface), lineWidth: 5)
    context.fill(diamond, with: .color(track))
    let text = context.resolve(
      Text(active.target).font(.subheadline.bold()).foregroundColor(surface))
    let size = text.measure(in: CGSize(width: min(210, p.width - 16), height: 100))
    var box = CGRect(
      x: max(4, min(point.x - size.width / 2 - 6, p.width - size.width - 16)),
      y: max(4, min(point.y - size.height - 20, p.height - size.height - 10)),
      width: size.width + 12, height: size.height + 6)
    if let live {
      let boat = position(live.point)
      if box.insetBy(dx: -28, dy: -28).contains(boat) {
        box.origin.y = boat.y > p.height / 2 ? max(4, boat.y - 32 - box.height) : boat.y + 32
      }
    }
    context.fill(Path(box), with: .color(track))
    context.draw(text, in: box.insetBy(dx: 6, dy: 3))
  }
}
