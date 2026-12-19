import Coast
import SwiftUI

struct InstrumentStrip: View {
  let model: ChartModel
  let chart: Snapshot
  let colors: ChartColors
  let projection: ChartProjection
  @Binding var appearance: Appearance
  let bulletin: ChartBulletin
  @Environment(\.dynamicTypeSize) private var size

  @State private var query = ""
  @State private var stopScroll = ScrollPosition(edge: .top)
  @State private var renaming: UUID?
  @State private var name = ""
  @State private var confirm = false
  @State private var choosingAppearance = false

  private var idleChart: Bool {
    model.tool == .chart && !model.showingStops && !model.comparingBays && !model.exploring
      && model.tide == nil && model.inspection == nil && !model.expanded
      && !model.selection.editing && !model.library && model.overlap == nil
      && model.selection.matches.isEmpty && model.recording.selected == nil
      && model.recording.view.status == .idle && model.recording.view.offer == nil
      && (chart.selected == nil || model.strip.position == .collapsed)
  }

  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if idleChart {
            handle
            planningActions
          }
          if model.recording.ready && (model.tool != .new || model.recording.view.status != .idle)
            && !model.showingStops && !model.comparingBays
            && !model.exploring && model.tide == nil && model.inspection == nil && !model.expanded
            && !model.selection.editing && model.overlap == nil
            && ((!model.library && model.tool != .log) || model.recording.selected != nil)
          {
            TripStrip(
              model: model, recorder: model.recording, colors: colors, projection: projection)
          }
          if let state = model.bays, model.comparingBays, state.preview == nil,
            let first = [BayGroup.matches, .pending, .unknown].compactMap({
              state.panel.rows($0).first
            }).first
          {
            Button("Show local results") { reader.scrollTo(first.id, anchor: .top) }
              .accessibilityIdentifier("bay-results")
          }
          if !idleChart { handle }
          if model.comparingBays, let state = model.bays {
            if let offer = model.recording.view.offer, offer.detour != nil {
              FollowReview(model: model, offer: offer, colors: colors, projection: projection).id(
                offer.id)
            } else {
              BaySheet(
                model: model, state: state, panel: state.panel, projection: projection,
                colors: colors
              )
            }
            movement
          } else if model.showingStops, let panel = model.stopPanel {
            StopSheet(
              model: model, panel: panel, finder: model.finder, projection: projection,
              colors: colors)
            movement
          } else if model.exploring {
            SeabedSheet(model: model, projection: projection, colors: colors)
            movement
          } else if let tide = model.tide {
            TideSheet(model: model, panel: tide, colors: colors)
          } else {
            if model.inspection != nil {
              WarningDetails(
                model: model, bulletin: bulletin, projection: projection, colors: colors)
            } else if model.expanded {
              DisclosureGroup("Map notices · \(model.notices.count)") { notices }.frame(
                minHeight: 44)
              WarningList(model: model, bulletin: bulletin, projection: projection, colors: colors)
            } else if let box = model.overlap {
              Text("Choose a warning or mark").font(.headline)
              ForEach(
                bulletin.matches(box)
              ) { notice in
                WarningRow(
                  model: model, notice: notice, bulletin: bulletin, projection: projection,
                  colors: colors)
              }
              ForEach(model.overlapStops, id: \.self) { id in
                if let stop = model.listing(id) {
                  Button(stop.name + " · " + stop.summary + " · " + stop.point.minutes) {
                    model.inspectStop(stop)
                  }
                }
              }
              ForEach(chart.matches(box.center, tolerance: (box.east - box.west) / 2)) { mark in
                if !model.overlapStops.contains(model.listing(mark.id)?.id ?? "") {
                  candidate(mark)
                }
              }
              Button("Back to chart") { model.leaveBulletin() }
            } else if model.selection.editing {
              editor
            } else if model.library {
              savedAreas
            } else if model.tool != .chart && !model.exploring {
              PlotSheet(model: model, projection: projection, colors: colors)
                .accessibilitySortPriority(ReadingPriority.leg)
            } else if !model.selection.matches.isEmpty {
              candidates
            } else if let feature = chart.selected, model.strip.position != .collapsed {
              inspector(feature)
            }
            if model.inspection == nil && !model.selection.editing && !model.library {
              if !model.expanded && model.overlap == nil && !model.exploring && model.tool == .chart
              {
                if !idleChart { planningActions }
                PlotSheet(model: model, projection: projection, colors: colors)
                DisclosureGroup("Layers") {
                  ForEach(ChartLayer.allCases, id: \.self) { layer in
                    Toggle(
                      layer.rawValue,
                      isOn: Binding(
                        get: { !model.hidden.contains(layer) },
                        set: { visible in
                          if visible {
                            model.hidden.remove(layer)
                          } else {
                            model.hidden.insert(layer)
                          }
                        })
                    ).frame(minHeight: 44)
                  }
                  Text("Dangers and restrictions stay on. Enlarging a chart adds no precision.")
                    .font(
                      .subheadline)
                  DisclosureGroup("Survey credits") {
                    surveyCredits("rimini")
                    surveyCredits("muro")
                  }.frame(minHeight: 44)
                  conflicts
                }.frame(minHeight: 44)
                Button("Save private gem at crosshair") {
                  let panel = StopPanel()
                  panel.edit(Gem(name: "", point: chart.center))
                  model.stopPanel = panel
                  model.stopHeight(.inspection)
                }.disabled(!model.libraryReady)
                Button("Explore · Seabed overview") { model.explore() }
                Button("Tide at crosshair") { model.openTide(chart.center) }
              }
              if model.tool == .chart {
                Button {
                  model.clearReview()
                  model.leaveBulletin()
                  model.library = true
                  model.show(.list)
                } label: {
                  Label("Saved areas · \(model.areas.count)", systemImage: "square.stack")
                }
              }
              if let job = model.jobs.first {
                Text(job.name + " · " + job.state.rawValue + " · " + bytes(job.stats.bytes))
              }
            }
            movement
            if !model.selection.editing && model.inspection == nil && model.tool == .chart {
              actions
            }
            Text(chart.center.coordinates)
              .font(.subheadline.monospacedDigit())
              .accessibilityLabel("Crosshair, \(chart.center.coordinates)")
            if let downloaded = chart.downloaded,
              model.inspection == nil && !model.selection.editing && !model.library
            {
              if model.areas.count <= 1
                && (chart.selected == nil || model.strip.position == .collapsed)
              {
                Text("Downloaded " + downloaded.chartTime).font(.subheadline)
              }
              Button("Zoom to latest saved area") { model.fit(projection) }
            }
            if model.strip.position == .list && !model.selection.editing && model.inspection == nil
              && model.selection.matches.isEmpty
            {
              nearby
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }
      .background(Color(colors.land))
      .safeAreaInset(edge: .bottom, spacing: 8) {
        if model.recording.selection != nil || model.recording.view.offer?.detour != nil {
          Button("Cancel " + (model.recording.selection == nil ? "review" : "rejoin")) {
            if let selection = model.recording.selection {
              selection.cancel(model)
            } else {
              model.recording.send(.cancelFollow)
              model.recording.replan = nil
              model.leaveBays()
            }
          }.buttonStyle(InstrumentButton(colors: colors, critical: true))
            .frame(maxWidth: .infinity).background(Color(colors.land))
        } else if model.comparingBays, let state = model.bays {
          Button {
            model.leaveBays()
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "arrow.uturn.backward")
              if !size.isAccessibilitySize {
                Text(state.preview == nil ? "Close" : "Cancel preview")
              }
            }.frame(maxWidth: .infinity)
          }.buttonStyle(InstrumentButton(colors: colors, critical: true)).disabled(state.saving)
            .padding(.horizontal, 12).padding(.vertical, 4).background(Color(colors.land))
            .accessibilityLabel(state.preview == nil ? "Close" : "Cancel preview")
            .accessibilityIdentifier("bay-cancel")
        } else if model.showingStops, let panel = model.stopPanel {
          StopReturn(model: model, panel: panel, colors: colors)
        }
      }
      .onChange(of: model.recording.view.active?.openStop?.arrival) { _, _ in
        stopScroll.scrollTo(edge: .top)
      }
      .onChange(of: model.recording.view.homeReview?.id) { _, _ in stopScroll.scrollTo(edge: .top) }
      .onChange(of: model.recording.view.offer?.id) { _, id in
        if id != nil { stopScroll.scrollTo(edge: .top) }
      }
      .onChange(of: model.recording.view.status) { _, _ in
        if !model.showingStops && !model.comparingBays { stopScroll.scrollTo(edge: .top) }
      }
      .onChange(of: model.recording.selected) { _, _ in stopScroll.scrollTo(edge: .top) }
      .scrollDismissesKeyboard(.interactively)
      .scrollPosition($stopScroll)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top
      } action: { _, offset in
        if model.comparingBays, let state = model.bays, state.preview == nil {
          state.offset = max(0, offset)
        }
        if model.showingStops, let panel = model.stopPanel, panel.page == .results {
          panel.listOffset = max(0, offset)
        }
      }
      .onChange(of: model.showingFuel) { _, expanded in
        if expanded {
          stopScroll.scrollTo(edge: .top)
        } else if model.departures != nil {
          reader.scrollTo("fuel-details", anchor: .center)
        }
      }
      .task(id: model.issueIndex) {
        guard model.issueIndex != nil else { return }
        await Task.yield()
        reader.scrollTo("issue-caption", anchor: .top)
      }
      .task(id: model.bays?.restore) {
        guard let state = model.bays, let id = state.restore else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        if let offset = state.savedOffset, state.listGeneration == state.panel.generation,
          state.savedPending == state.panel.pending
        {
          stopScroll.scrollTo(y: offset)
        } else {
          reader.scrollTo(id, anchor: .top)
        }
        state.savedOffset = nil
      }
      .task(id: model.finder.busy) {
        guard model.showingStops, let panel = model.stopPanel, panel.page == .results,
          !model.finder.busy, let anchor = model.finder.anchor
        else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        if let y = panel.returnOffset, panel.returnCount == model.finder.hits.count {
          stopScroll.scrollTo(y: y)
          panel.returnOffset = nil
        } else {
          reader.scrollTo(anchor, anchor: .center)
        }
      }
    }
  }

  private var planningActions: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    return layout {
      Button {
        model.openSearch(projection)
      } label: {
        Label("Search", systemImage: "magnifyingglass").frame(maxWidth: .infinity, minHeight: 56)
      }.accessibilityIdentifier("search-stops")
      Button {
        model.begin([])
      } label: {
        Label("Plan", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
          .frame(maxWidth: .infinity, minHeight: 56)
      }.disabled(!model.libraryReady || model.savingReview)
    }
    .buttonStyle(InstrumentButton(colors: colors))
  }

  @ViewBuilder private var handle: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
    layout {
      if model.exploring {
        Button("Back") { model.leaveExplore() }
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
        Spacer(minLength: 0)
      } else if model.tide != nil {
        Button("Back") { model.closeTide() }
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
        Spacer(minLength: 0)
      } else if model.inspection != nil {
        Button {
          model.back()
        } label: {
          Label("Back", systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(InstrumentButton(colors: colors, critical: true))
        .accessibilityIdentifier("warning-back")
        .accessibilityHint("Restore chart center, scale and selection")
        Spacer(minLength: 0)
      } else if model.expanded {
        Text("Warnings").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
      } else if model.comparingBays {
        Text(model.bays?.preview == nil ? "Compare stops" : "Stop preview").font(.title3.bold())
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if model.showingStops {
        Text(model.stopPanel?.page == .results ? "Search" : "Stop")
          .font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
      } else if let panel = model.departures, let row = panel.current, model.stretch == nil,
        model.strip.position == .collapsed, !size.isAccessibilitySize,
        let margin = row.schedule.margin
      {
        HStack(spacing: 8) {
          DeadlineLine(margin: margin, colors: colors).frame(width: 44)
          VStack(alignment: .leading, spacing: 1) {
            Text(
              (panel.atLimit ? "Planned " : "") + "Home "
                + row.timing.crossingTime(row.schedule.home))
            Text(row.schedule.marginLabel).bold()
          }.font(.subheadline).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
      } else if model.tool != .chart && !model.selection.editing && !model.library {
        Text(model.tool == .passage ? model.personal.current?.name ?? "Plan" : model.tool.rawValue)
          .font(.system(.title3, design: .rounded).weight(.semibold)).frame(
            maxWidth: .infinity, alignment: .leading)
      } else if let id = chart.selectedID, let stop = model.listing(id), !model.selection.editing,
        !model.library, model.overlap == nil
      {
        Button(stop.name) { model.inspectStop(stop) }
          .font(.system(.title3, design: .rounded).weight(.semibold))
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .buttonStyle(.plain)
          .accessibilityIdentifier("selected-feature")
      } else if let mark = chart.selected, !model.selection.editing, !model.library,
        model.overlap == nil
      {
        Button {
          model.expanded = false
          model.show(.inspection)
          model.recenter()
        } label: {
          Text(mark.title)
            .font(.system(.title3, design: .rounded).weight(.semibold))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("selected-feature")
        .accessibilityHint("Recenter and inspect")
        .accessibilitySortPriority(ReadingPriority.nearby)
      } else {
        Text(
          model.selection.editing
            ? "Download area" : model.library ? "Saved areas" : "Mediterranean"
        )
        .font(.system(.title3, design: .rounded).weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: 8) {
        ForEach(StripPosition.allCases, id: \.self) { level in
          Button {
            let previous = model.strip.position
            model.show(level)
            if previous != level { model.frameNotice(projection, from: previous) }
          } label: {
            let symbol =
              level == .collapsed
              ? "chevron.down" : (level == .inspection ? "scope" : "list.bullet")
            Image(systemName: symbol).imageScale(.medium)
          }
          .accessibilityLabel(level.rawValue)
          .accessibilityIdentifier(level.rawValue)
          .accessibilityAddTraits(model.strip.position == level ? .isSelected : [])
          .buttonStyle(InstrumentButton(colors: colors, critical: model.strip.position == level))
        }
        appearanceControl
      }
    }
    if choosingAppearance {
      layout {
        ForEach(Appearance.allCases, id: \.self) { option in
          Button {
            selectAppearance(option)
          } label: {
            HStack(spacing: 4) {
              if appearance == option { Image(systemName: "checkmark") }
              Text(option.rawValue)
            }.frame(maxWidth: .infinity)
          }
          .accessibilityLabel(option.rawValue)
          .accessibilityAddTraits(appearance == option ? .isSelected : [])
        }
      }
    }
  }

  private var notices: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(model.notices.enumerated()), id: \.offset) { _, message in
        Label(message, systemImage: "info.circle")
      }
      Text(
        "Dashed ochre marks the coverage limit. A solid blue line encloses your saved area. Stripes show gaps."
      )
      .font(.subheadline)
    }
    .accessibilitySortPriority(ReadingPriority.alert)
  }

  private var movement: some View {
    let directions = ChartDirection.allCases
    let symbols = ["arrow.left", "arrow.up", "arrow.down", "arrow.right"]
    return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
      GridRow {
        ForEach(Array(directions.enumerated()), id: \.offset) { index, direction in
          Button {
            model.pan(projection.move(direction))
          } label: {
            Image(systemName: symbols[index]).rotationEffect(.degrees(-projection.rotation))
          }
          .accessibilityLabel("Move crosshair \(direction.rawValue)")
          .accessibilityIdentifier(direction.rawValue)
        }
      }
      GridRow {
        Button {
          model.zoom(projection.zoom(by: 0.5))
        } label: {
          Image(systemName: "minus")
        }
        .accessibilityLabel("Zoom out")
        Button {
          model.zoom(projection.zoom(by: 2))
        } label: {
          Image(systemName: "plus")
        }
        .accessibilityLabel("Zoom in")
        Button {
          if model.inspection != nil {
            model.frameNotice(projection, from: model.strip.position)
          } else {
            model.recenter()
          }
        } label: {
          Image(systemName: "viewfinder")
        }
        .accessibilityLabel(model.inspection == nil ? "Recenter" : "Frame warning")
        .disabled(model.inspection != nil && !model.canFrameWarning)
        if model.recording.ready && model.tool != .log && !model.library && !model.selection.editing
          && model.recording.view.controls.contains(.locate)
          && model.recording.selected == nil && !model.exploring && model.inspection == nil
        {
          Button {
            model.recording.send(.locate(model.recording.access))
          } label: {
            Image(systemName: "location")
          }.accessibilityLabel("Locate").accessibilityIdentifier("locate")
        }
      }
    }
    .accessibilitySortPriority(ReadingPriority.instrument)
  }

  private var actions: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    return layout {
      Button {
        model.tap(chart.center, projection: projection, bulletin: bulletin)
      } label: {
        Label("Inspect", systemImage: "scope").frame(maxWidth: .infinity)
      }
      .accessibilityIdentifier("inspect-center")
      .accessibilityLabel("Inspect at crosshair")
      Button {
        model.area()
      } label: {
        Label("Download area", systemImage: "rectangle.dashed").frame(maxWidth: .infinity)
      }
      .accessibilityIdentifier("area")
      .buttonStyle(InstrumentButton(colors: colors, critical: true))
    }
  }

  private var editor: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    return VStack(alignment: .leading, spacing: 8) {
      if let warning = model.warning {
        Text(warning).foregroundStyle(Color(colors.unknown))
      }
      if chart.first == nil || chart.second == nil {
        Text("Tap a corner on the chart or move the crosshair.")
        Button("Set corner \(chart.first == nil ? "A" : "B")") {
          model.tap(chart.center, projection: projection, bulletin: bulletin)
        }
        .accessibilityIdentifier("set-corner")
        .buttonStyle(InstrumentButton(colors: colors, critical: true))
      } else if chart.selection == nil {
        Text("Choose two opposite corners with different latitudes and longitudes.")
      } else if !chart.canDownload {
        Text("Outside coverage. Move the striped part inside the dashed edge.")
          .foregroundStyle(Color(colors.unknown)).bold()
      }
      layout {
        ForEach(Corner.allCases, id: \.self) { corner in
          Button("Reset \(corner.rawValue)") { model.reset(corner) }
            .accessibilityIdentifier("reset-\(corner.rawValue)")
            .accessibilityValue(
              (corner == .a ? chart.first : chart.second)?.coordinates ?? "Unset"
            )
            .disabled((corner == .a ? chart.first : chart.second) == nil)
        }
      }
      if let bounds = chart.selection {
        Text(bounds.dimensions).font(.title3.monospacedDigit().bold())
        Text(
          Point(bounds.west, bounds.south).coordinates + " to "
            + Point(bounds.east, bounds.north).coordinates)
      }
      forCorners
      impact
      dates.helmDates(model.recording.view.canMOB)
      if let cost = model.estimate { costPreview(cost) }
      if let bounds = chart.selection, chart.canDownload {
        WarningTransfer(bounds: bounds)
        ForecastBudget(model: model, bounds: bounds, window: model.window, colors: colors)
      }
      Text(
        "Transfer totals include public chart blocks, places, seabed, tides, warnings and forecasts. Downloading reveals the general area and your network address."
      ).font(.subheadline)
      if model.cooling {
        Label("Wait for the phone to cool before downloading.", systemImage: "thermometer.high")
      }
      if model.link == .offline {
        Text("Offline. Connect to download this area.")
      }
      if model.link == .mobile {
        Label("Using mobile data", systemImage: "antenna.radiowaves.left.and.right")
      }
      if model.link == .constrained {
        Text("Limited connection. Transfer will wait for manual resume.")
      }
      if let id = model.replacing, let saved = model.areas.first(where: { $0.id == id }) {
        Button(saved.chart.area == chart.selection ? "Update" : "Replace") { confirm = true }
          .disabled(!canStart)
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
          .helmDialog(
            model.recording,
            "Replace " + saved.name + "? Crosses mark detail that will be lost.",
            isPresented: $confirm
          ) {
            Button("Replace") {
              confirm = false
              model.download()
            }
          }
      }
      Button(model.replacing == nil ? "Download" : "Save as new") { model.download(asNew: true) }
        .buttonStyle(InstrumentButton(colors: colors, critical: true))
        .disabled(!canStart)
        .accessibilityIdentifier("download")
      Button("Cancel") { model.finish() }
    }
  }

  private var canStart: Bool {
    model.ready && !model.cooling && chart.canDownload && model.window.valid
      && (model.sample || model.estimate != nil)
  }

  private var forCorners: some View {
    ForEach(Corner.allCases, id: \.self) { corner in
      if let point = corner == .a ? chart.first : chart.second {
        Text("Move " + corner.rawValue + " · " + point.coordinates).font(
          .subheadline.monospacedDigit())
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
          ForEach(Array(ChartDirection.allCases.enumerated()), id: \.offset) { index, direction in
            Button {
              model.move(first: corner == .a, to: projection.step(point, direction))
            } label: {
              Image(systemName: ["arrow.left", "arrow.up", "arrow.down", "arrow.right"][index])
            }
            .accessibilityLabel("Move corner " + corner.rawValue + " " + direction.rawValue)
          }
        }
      }
    }
  }

  private var dates: some View {
    @Bindable var binding = model
    return VStack(alignment: .leading, spacing: 8) {
      Text("Requested dates · UTC").font(.headline)
      DatePicker("Start", selection: $binding.window.start)
      DatePicker("End", selection: $binding.window.end)
      Text(model.window.start.chartTime + " – " + model.window.end.chartTime).monospacedDigit()
      if !model.window.valid {
        Text("Choose an end after the start.").bold()
      } else if model.window.isPast(Date()) {
        Text("The start is in the past.").bold()
      }
      Button("Next 48 hours") { model.window = RequestWindow(Date()) }
      Text("Includes current warnings and known notices for these dates. Map age is independent.")
        .font(.subheadline)
    }
    .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
    .onChange(of: model.window) { _, _ in model.preview() }
  }

  private func bytes(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .decimal)
  }

  @ViewBuilder private func costPreview(_ cost: Estimate) -> some View {
    if let bounds = chart.selection, chart.canDownload {
      let cost = Estimate(seabed: bounds)
      Text(
        "Includes seabed · " + bytes(cost.high) + " · " + String(cost.requests) + " public requests"
      )
    }
    if let tide = model.tideEstimate {
      Text(
        "Includes tides · " + bytes(tide.high) + " · " + String(tide.requests) + " public requests")
    }
    Text("Transfer · " + bytes(cost.low) + " – " + bytes(cost.high)).bold()
    Text("Already on device " + bytes(cost.retained) + " · Peak " + bytes(cost.peak))
    Text("Needs " + bytes(cost.additional) + " free · Available " + bytes(model.free))
    Text("About \(cost.requests) free requests · Cost \(cost.cost) units · Chart limit unpublished")
    if cost.additional > model.free { Text("Free space or resize before downloading.").bold() }
  }

  @ViewBuilder private var impact: some View {
    if let id = model.replacing {
      if chart.lostDetail(replacing: id, proposal: chart.selection).isEmpty {
        Text("No loss of map coverage expected.")
      } else {
        Label("Crosses show where saved detail would be lost.", systemImage: "xmark")
      }
    }
    if !model.impact.isEmpty {
      Text("Solid saved · Dashed proposed · Dotted uncovered").font(.subheadline)
      ForEach(Array(model.impact.enumerated()), id: \.offset) { _, line in Text(line) }
    }
  }

  private var savedAreas: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Back to chart") {
        model.library = false
        model.recording.selected = nil
        model.clearReview()
        model.show(.inspection)
      }
      AutomaticChecks(model: model)
      if let message = model.warning { Text(message) }
      if let selected = model.pendingRemoval {
        review(selected)
      } else {
        ForEach(model.jobs) { job in
          if let area = model.areas.first(where: { $0.id == job.target }) { savedLine(area) }
          transfer(job)
          Divider()
        }
        impact
        TextField("Find a saved mark", text: $query).textFieldStyle(.roundedBorder).frame(
          minHeight: 44)
        ForEach(chart.lookup(query).prefix(20)) { mark in candidate(mark) }
        ForEach(model.areas) { area in
          if model.jobs.contains(where: { $0.target == area.id }) {
            Text(area.name).font(.headline)
          } else {
            savedLine(area)
          }
          areaActions(area)
          Divider()
        }
        if model.areas.isEmpty && model.jobs.isEmpty { Text("No areas saved yet.") }
      }
    }.monospacedDigit()
  }

  @ViewBuilder private func savedLine(_ area: SavedArea) -> some View {
    Text(area.name).font(.system(.title3, design: .rounded).weight(.semibold))
    Label(
      "Saved · " + (area.chart.downloaded?.chartTime ?? "Date unknown"),
      systemImage: "checkmark.square"
    )
    .accessibilityIdentifier("saved-date")
    if area.chart.listingsIncomplete {
      Text("Partial listings · Update area for an estimate").bold()
    }
    Text(area.release.summary(at: model.board.now)).font(.subheadline)
    if let box = area.chart.area {
      Text(box.dimensions + " · " + box.center.coordinates).font(.subheadline)
    }
    if !area.chart.holes.isEmpty {
      Text("Incomplete · \(area.chart.holes.count) missing sections").bold()
    }
    ForEach(Array(area.chart.messages.enumerated()), id: \.offset) { _, message in Text(message) }
    if let window = area.chart.request {
      Text("Requested " + window.start.chartTime + " – " + window.end.chartTime).font(.subheadline)
      ForEach(area.chart.layers ?? [], id: \.subject) { layer in
        Text(layer.subject).bold()
        if let failure = layer.failure { Text(failure.rawValue) }
        if layer.failure == nil || layer.retained || layer.failure == .incomplete {
          Text("Downloaded " + layer.downloaded.chartTime)
        }
        if let valid = layer.valid {
          Text("Valid for " + valid.start.chartTime + " – " + valid.end.chartTime)
          ForEach(layer.missing(window), id: \.self) { gap in
            Text("Missing " + gap.start.chartTime + " – " + gap.end.chartTime)
          }
        }
        if !layer.missingFields.isEmpty {
          Text("Missing " + layer.missingFields.joined(separator: ", "))
        }
        if !layer.gaps.isEmpty { Text("\(layer.gaps.count) sections unavailable") }
      }
    }
  }

  @ViewBuilder private func areaActions(_ area: SavedArea) -> some View {
    let id = area.id
    if let grid = model.gridLayers[id] {
      Text("Seabed overview · " + grid.message).bold()
      Text(bytes(grid.bytes) + " · " + String(grid.requests) + " requests")
      if !model.jobs.contains(where: { $0.target == id }) {
        let cost = Estimate(seabed: grid.bounds)
        Text("Up to " + bytes(cost.high) + " · " + String(cost.requests) + " free requests")
        Text("Needs " + bytes(cost.additional) + " free · Available " + bytes(model.free))
        Button(grid.attempted ? "Retry seabed" : "Add seabed") {
          model.perform { try await $0.enqueueSeabed(id) }
        }.disabled(cost.additional > model.free)
      }
    }
    ForecastRepair(model: model, area: area, colors: colors)
    if let layer = model.tideLayers[id] {
      Text("Tides · " + layer.message).bold()
      Text(bytes(layer.bytes) + " · " + String(layer.requests) + " requests")
      if let date = layer.retrieved {
        Text("Stations downloaded " + date.chartTime)
        ForEach(layer.stations) { station in
          Button("Inspect " + station.name) { model.openTide(station.point, direct: id) }
        }
        Text(Ticon.credit).font(.footnote).textSelection(.enabled)
      } else if let cost = model.tideEstimate, !model.jobs.contains(where: { $0.target == id }) {
        Text("Tides · " + bytes(cost.high) + " · " + String(cost.requests) + " free requests")
        Text("Needs " + bytes(cost.additional) + " free · Available " + bytes(model.free))
        Button(layer.attempted ? "Retry tides" : "Add tides") {
          model.perform { try await $0.enqueueTides(id) }
        }.disabled(cost.additional > model.free)
      }
    }
    Button("Show outline") { model.frame(area, projection) }
    Button("Warnings · " + area.name) { model.toggleWarnings(bulletin, area: id) }
    ForEach(model.board.summary([id]).checks, id: \.family) { check in
      Text(check.family.rawValue + " · " + check.status)
      if let date = check.successful { Text("Last checked " + date.chartTime) }
    }
    if let bounds = area.chart.area {
      WarningTransfer(bounds: bounds)
      if model.board.refreshing.contains(id)
        && model.jobs.contains(where: { $0.target == id && $0.state == .running })
      {
        Text("Checking warnings with the map download. Use Pause to stop both.")
      } else if model.board.refreshing.contains(id) {
        Button("Cancel warning check") { model.perform { await $0.cancelWarnings(id) } }
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
      } else {
        let mobile = model.link == .mobile
        Button(mobile ? "Refresh warnings on mobile" : "Refresh warnings") {
          model.perform { try await $0.refreshWarnings(id, mobile: mobile) }
        }
        .accessibilityIdentifier("refresh-warnings")
        .buttonStyle(InstrumentButton(colors: colors, critical: true))
        .disabled(
          model.link == .constrained || model.link == .offline || model.sample
            || WarningBudget(bounds).requests == 0)
        if model.link == .constrained { Text("Limited connection. Refresh when unrestricted.") }
        if model.link == .offline { Text("Offline. A refresh needs a connection.") }
        if mobile { Text("Uses mobile data for this warning check only.") }
      }
    }
    if renaming == id {
      TextField("Local name", text: $name).textFieldStyle(.roundedBorder).frame(minHeight: 44)
      Button("Save name") {
        let value = name
        model.perform { try await $0.rename(id, name: value) }
        renaming = nil
      }
    } else {
      Button("Rename") {
        name = area.name
        renaming = id
      }
    }
    Button(area.release.updateAvailable ? "Update chart" : "Update or resize") {
      model.frame(area, projection)
      model.area(area)
    }
    if area.hasRecovery {
      Button("Release recovery copy · " + bytes(area.recoveryBytes)) {
        model.review(area, projection, release: true)
      }
    }
    if let pin = area.pinnedChart {
      Text("Trip map held for review · " + (pin.downloaded?.chartTime ?? "Date unknown"))
    }
    if model.personal.pins(id) || model.recording.view.active?.guidance?.editions[id] != nil {
      Text("End the active trip before removing this area.")
    } else if area.pinnedChart != nil {
      Button("Finish review and release trip copy") {
        model.perform { try await $0.releasePin(id) }
      }
    } else {
      Button("Remove area · " + bytes(area.reclaimable + area.forecastBytes)) {
        model.review(area, projection, release: false)
      }
    }
  }

  @ViewBuilder private func review(_ area: SavedArea) -> some View {
    savedLine(area)
    if model.releaseOnly {
      Text("Free " + bytes(area.recoveryBytes) + ". The previous map can no longer be restored.")
    } else {
      Text(
        "Free " + bytes(area.reclaimable + area.forecastBytes)
          + ". This removes the saved map, recovery copy and unfinished updates. Plans and personal records stay."
      )
      impact
    }
    Button(model.releaseOnly ? "Confirm release" : "Confirm removal") {
      let recovery = model.releaseOnly
      model.perform { try await $0.remove(area.id, recoveryOnly: recovery) }
      model.clearReview()
    }.buttonStyle(InstrumentButton(colors: colors, critical: true))
    Button("Cancel") { model.clearReview() }
  }

  @ViewBuilder private func transfer(_ job: Download) -> some View {
    let id = job.id
    Label(job.name + " · " + job.state.rawValue, systemImage: "arrow.down.to.line")
      .font(.headline)
    if job.reservedWarnings > 0 {
      Text("Warnings · " + bytes(job.reservedWarnings) + " reserved")
      if model.board.refreshing.contains(job.target) { Text("Checking warnings…") }
      let scope = model.board.areas[job.id] == nil ? job.target : job.id
      ForEach(model.board.summary([scope]).checks, id: \.family) { item in
        Text(item.family.rawValue + " · " + item.status)
      }
    }
    Text(
      job.seabedOnly
        ? "Seabed transfer"
        : job.tidesOnly
          ? "Tide transfer"
          : job.forecastsOnly ? "Forecast transfer" : "Map, seabed, tide and forecast transfer"
    ).font(.headline)
    ProgressView(
      value: Double(job.stats.bytes), total: Double(max(1, job.revised - job.reservedWarnings)))
    Text(
      bytes(job.stats.bytes) + " received · Up to "
        + bytes(job.remaining) + " left")
    Text(
      "\(job.stats.requests) requests · \(job.stats.cost) units · " + bytes(job.stats.reused)
        + " reused")
    if job.stats.remainingRequests > 0 {
      Text("Next blocks · \(job.stats.remainingRequests) requests")
    }
    Text("Requested " + job.window.start.chartTime + " – " + job.window.end.chartTime).font(
      .subheadline)
    if !job.message.isEmpty { Text(job.message).accessibilityIdentifier("transfer-state") }
    if let date = job.stats.retryAfter { Text("Retry after " + date.chartTime) }
    if model.cooling {
      Label("Downloads paused while the phone cools.", systemImage: "thermometer.high")
    } else {
      switch job.state {
      case .queued, .running, .verifying:
        Button("Pause") { model.perform { try await $0.pause(id) } }
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
      case .approval:
        Button("Approve total " + bytes(job.revised)) {
          model.perform { try await $0.resume(id, approve: true) }
        }
      case .restart:
        costPreview(job.estimate)
        Button("Restart download") { model.perform { try await $0.restart(id) } }
      case .mobile:
        Button("Continue this download on mobile") {
          model.perform { try await $0.resume(id, mobile: true) }
        }
        Button("Resume on Wi-Fi") { model.perform { try await $0.resume(id) } }
      default:
        if job.state == .partial {
          Button("Save verified sections separately") {
            model.perform { try await $0.saveSeparately(id) }
          }
        }
        Button(job.state == .paused ? "Resume" : "Retry") {
          model.perform { try await $0.resume(id) }
        }
      }
    }
    Button("Discard unfinished download") { model.perform { try await $0.discard(id) } }
  }

  private var candidates: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Choose a mark").font(.headline)
      ForEach(model.selection.matches) { feature in
        candidate(feature)
      }
    }
    .accessibilitySortPriority(ReadingPriority.nearby)
  }

  private func candidate(_ feature: Feature) -> some View {
    Button {
      model.choose(feature)
    } label: {
      HStack {
        Text(feature.title)
          .font(.system(.body, design: .rounded).weight(.semibold))
        Spacer(minLength: 4)
        Text(feature.kind).font(.subheadline)
      }
    }
    .accessibilityIdentifier("candidate-\(feature.id)")
  }

  private var nearby: some View {
    let lower = projection.point(x: 0, y: projection.height)
    let upper = projection.point(x: projection.width, y: 0)
    let bounds = Bounds(lower, upper)
    let marks =
      model.overview.filter { $0.kind != "land" && bounds.contains($0.position) }
      + chart.features.filter { feature in
        guard feature.kind != "land", feature.kind != "water", bounds.contains(feature.position)
        else { return false }
        return chart.hasDetail(at: feature.position)
      }
    return LazyVStack(alignment: .leading, spacing: 8) {
      Text("Marks in view").font(.headline)
      ForEach(marks) { feature in candidate(feature) }
    }
    .accessibilitySortPriority(ReadingPriority.nearby)
  }

  @ViewBuilder
  private func surveyCredits(_ key: String) -> some View {
    if key == "rimini" {
      Text("Ponti & Turicchia · Rimini outport 2024 · Whole-metre contour selection, reprojected")
      Text("doi.org/10.5281/zenodo.15816282")
    } else {
      Text(
        "Criado-Sudau, Sánchez-García, González-Pérez, Soriano-González, Fernàndez-Mora & SOCIB · Muro 2024 · Survey points thinned, depths positive down"
      )
      Text("doi.org/10.5281/zenodo.20379067")
    }
    Text("CC BY 4.0 · creativecommons.org/licenses/by/4.0")
  }

  @ViewBuilder
  private var conflicts: some View {
    let older = chart.disagreements(
      at: chart.center, tolerance: 22 * projection.span / projection.width)
    if !older.isEmpty {
      Label("Charts disagree here", systemImage: "exclamationmark.triangle").bold()
        .foregroundStyle(Color(colors.unknown))
      ForEach(older) { item in
        DisclosureGroup(item.title + " · Other edition") {
          Text(item.position.coordinates).monospacedDigit()
          ForEach(item.facts + item.chartFacts, id: \.self) { Text($0) }
        }.frame(minHeight: 44)
      }
    }
  }

  private func inspector(_ feature: Feature) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let stop = model.listing(feature.id) {
        Button("Inspect " + stop.name) { model.inspectStop(stop) }
      }
      Text(feature.title).font(.system(.headline, design: .rounded).weight(.semibold))
      if feature.name != nil {
        Text(feature.kind.replacingOccurrences(of: "_", with: " ").capitalized)
      }
      Text(chart.anchor(feature).coordinates).font(.subheadline.monospacedDigit())
      ForEach(feature.facts + feature.chartFacts, id: \.self) { Text($0) }
      if let downloaded = chart.detailDate(feature.id) {
        Text("Downloaded " + downloaded.chartTime)
      } else {
        Text("Overview mark · context only")
      }
      conflicts
      if !chart.holes.isEmpty { Text("Incomplete · striped sections lack detail") }
      if feature.id.hasPrefix("survey/") {
        Text("No depth between samples is implied. Tides use a separate station reference.")
        surveyCredits(feature.id.hasPrefix("survey/rimini/") ? "rimini" : "muro")
      }
      Text("Clearance unchecked").font(.subheadline)
      Button("Tide at " + feature.title) { model.openTide(chart.anchor(feature)) }
    }
    .accessibilitySortPriority(ReadingPriority.nearby)
  }

  private func selectAppearance(_ option: Appearance) {
    appearance = option
    choosingAppearance = false
  }

  private var appearanceControl: some View {
    Button {
      choosingAppearance.toggle()
    } label: {
      Image(systemName: "circle.lefthalf.filled")
    }
    .accessibilityIdentifier("appearance")
    .accessibilityLabel("Appearance")
    .accessibilityValue(appearance.rawValue)
    .accessibilityActions {
      ForEach(Appearance.allCases, id: \.self) { option in
        Button(option.rawValue) { selectAppearance(option) }
      }
    }
  }
}

struct ForecastRepair: View {
  let model: ChartModel
  let area: SavedArea
  let colors: ChartColors
  @State private var window = RequestWindow(Date())
  @State private var coverage = [String]()
  @State private var refresh = false
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(area.forecastNotes.indices, id: \.self) { Text(area.forecastNotes[$0]) }
      if area.forecasts.isEmpty { Text("Forecasts unavailable").bold() }
      DisclosureGroup("Add forecasts · " + area.name, isExpanded: $expanded) {
        if expanded, let bounds = area.chart.area {
          VStack(alignment: .leading, spacing: 8) {
            Text(bounds.dimensions).font(.system(.title3, design: .rounded).bold())
            Text(
              Point(bounds.west, bounds.south).coordinates + " to "
                + Point(bounds.east, bounds.north).coordinates)
            if let requested = area.forecastWindow {
              Text("Requested " + requested.start.chartTime + " – " + requested.end.chartTime)
            }
            if !coverage.isEmpty {
              DisclosureGroup("Saved hours and gaps") {
                LazyVStack(alignment: .leading, spacing: 8) {
                  ForEach(coverage.indices, id: \.self) { Text(coverage[$0]) }
                }
              }.frame(minHeight: 44)
            }
            if let job = model.jobs.first(where: { $0.target == area.id }) {
              Text(job.state.rawValue + " · Manage in Saved areas")
            } else {
              DatePicker("Start · UTC", selection: $window.start).helmDates(
                model.recording.view.canMOB)
              DatePicker("End · UTC", selection: $window.end).helmDates(model.recording.view.canMOB)
              Button("Next 48 hours") { window = RequestWindow(Date()) }
              if !area.forecasts.isEmpty {
                Toggle("Refresh recent hours too", isOn: $refresh).frame(minHeight: 44)
              }
              if !window.valid {
                Text("Choose an end after the start.").bold()
              } else {
                ForecastBudget(
                  model: model, bounds: bounds, window: window, colors: colors, repair: area.id,
                  refresh: refresh)
              }
            }
            Button("Back") { expanded = false }
          }.environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .task(
              id:
                "\(String(describing: area.forecastRevision))-\(Int(model.board.now.timeIntervalSince1970 / 60))"
            ) {
              let saved = area
              let worker = Task.detached { saved.forecastCoverage(at: Date()) }
              coverage = await withTaskCancellationHandler {
                await worker.value
              } onCancel: {
                worker.cancel()
              }
            }
        }
      }.frame(minHeight: 44)
    }.monospacedDigit()
  }
}

private struct ForecastBudget: View {
  let model: ChartModel
  let bounds: Bounds
  let window: RequestWindow
  let colors: ChartColors
  var repair: UUID?
  var refresh = false
  @State private var quote: ForecastQuote?
  private struct Request: Hashable {
    let bounds: Bounds
    let window: RequestWindow
    let refresh: Bool
  }

  private func bytes(_ value: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .decimal)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let quote {
        let cost = quote.estimate
        Text("Forecasts · " + bytes(cost.high)).font(.system(.title3, design: .rounded).bold())
        Text(
          "\(cost.requests) requests · \(quote.weight) of \(quote.remaining) free units available now"
        )
        ForEach(MeteoProduct.allCases, id: \.self) { product in
          let end = quote.horizons[product]
          Text(
            product.rawValue.capitalized
              + (end.map { " through " + $0.chartTime } ?? " unavailable")
          ).bold()
          ProgressView(
            value: max(
              0,
              min(
                1,
                (end ?? window.start).timeIntervalSince(window.start)
                  / max(1, window.end.timeIntervalSince(window.start))))
          )
          .tint(Color(colors.track)).accessibilityHidden(true)
          Text(product.fields.map(\.label).joined(separator: ", ")).font(.subheadline)
          if (end ?? .distantPast) < window.end { Text("Missing later hours").bold() }
        }
        Text("Nearshore gaps possible. Downloads reveal the general area and your network address.")
        if quote.weight > quote.remaining {
          Text("Free allowance short. Try again later or reduce dates or area.").bold()
          Text(
            repair == nil
              ? "The chart can still download. Add any missing hours later."
              : "Download in batches. Resume in Saved areas as the allowance renews.")
        }
        if let repair {
          Text(
            "Forecast storage · Peak " + bytes(cost.peak) + " · Needs " + bytes(cost.additional)
              + " free")
          if cost.additional > model.free { Text("Free space or shorten the dates.").bold() }
          let mobile = model.link == .mobile
          Button(mobile ? "Download forecasts on mobile data" : "Download forecasts only") {
            let dates = window
            let replace = refresh
            model.perform {
              try await $0.enqueueForecasts(repair, window: dates, refresh: replace, mobile: mobile)
            }
          }.buttonStyle(InstrumentButton(colors: colors, critical: true))
            .disabled(
              quote.horizons.isEmpty || model.sample || cost.additional > model.free
                || (quote.remaining == 0 && quote.weight > 0))
        }
        Link(MeteoProduct.weather.credit, destination: MeteoProduct.weather.link).frame(
          minHeight: 44)
        Link("CC BY 4.0", destination: MeteoProduct.license).frame(minHeight: 44)
      } else {
        ProgressView("Checking forecast allowance…")
      }
    }.task(id: Request(bounds: bounds, window: window, refresh: refresh)) {
      quote = nil
      let result = await model.queue.forecastQuote(bounds, window: window, refresh: refresh)
      if !Task.isCancelled { quote = result }
    }
  }
}

struct AutomaticChecks: View {
  let model: ChartModel
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle(
        "Automatic refresh",
        isOn: Binding(
          get: { model.automaticRefresh }, set: { model.automatic($0) }
        )
      ).frame(minHeight: 44).disabled(model.sample)
      Text("While open, checks reveal the general area and your network address.").font(
        .subheadline)
      if !model.automaticRefresh {
        Text("Check warnings manually before leaving.").bold()
      }
    }
  }
}
