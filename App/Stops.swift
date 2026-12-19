import Coast
import SwiftUI

@MainActor @Observable
final class StopPanel {
  enum Page: String {
    case results = "Search results"
    case detail = "Stop details"
    case gem = "Private gem"
    case aim = "Choose boat point"
    case choice = "Point confirmed. Route unchecked."
    case start = "Choose passage start"
    case shared = "Shared return start"
  }
  var refreshArea: UUID?
  var origin = StripPosition.collapsed
  var page = Page.results
  var selected: Stop?
  var fromResults = false
  var listLevel = StripPosition.list
  @ObservationIgnored var listOffset: CGFloat = 0
  @ObservationIgnored var returnOffset: CGFloat?
  @ObservationIgnored var returnCount = 0
  var gem: Gem?
  var target: Point?
  var entry = ""
  var title = ""
  var message: String?
  var saving = false
  var confirmation: StopConfirmation?
  var pending: StopEdit?
  var missing = false

  func aim(_ point: Point) {
    target = point
    entry = point.minutes
    message = nil
    missing = false
  }

  func prepare(_ next: Page) {
    page = next
    message = nil
    missing = false
    target = nil
    entry = ""
    if next == .aim { confirmation = nil }
  }

  func edit(_ pin: Gem) {
    gem = pin
    page = .gem
    aim(pin.point)
  }

  var boat: Point? {
    if page == .aim { return target }
    return confirmation?.stop.water
  }
}

struct StopSheet: View {
  let model: ChartModel
  @Bindable var panel: StopPanel
  @Bindable var finder: StopBrowser
  let projection: ChartProjection
  let colors: ChartColors
  @State private var deleting = false
  private var critical: InstrumentButton { InstrumentButton(colors: colors, critical: true) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let message = panel.message {
        Text(message).bold().foregroundStyle(Color(colors.unknown))
      }
      if panel.page == .results {
        results
      } else if panel.page == .gem, panel.gem != nil {
        editor
      } else if let prior = panel.selected {
        if finder.index == nil {
          ProgressView("Updating places")
        } else if let stop = model.listing(prior.id), stop.point == prior.point,
          stop.name == prior.name,
          stop.roles.filter({ $0 != "Private gem" }) == prior.roles.filter({ $0 != "Private gem" })
        {
          if panel.page == .detail { detail(stop) } else { planning(stop) }
        } else {
          Text(
            "This listing changed or is no longer saved. Search again before choosing a boat point."
          )
        }
      }
    }.disabled(panel.saving)
      .accessibilitySortPriority(ReadingPriority.nearby)
      .onChange(of: panel.message) { _, message in
        if let message { UIAccessibility.post(notification: .announcement, argument: message) }
      }
  }

  @ViewBuilder private var results: some View {
    TextField("Search", text: $finder.query)
      .accessibilityHint("Local name, category or private note")
      .autocorrectionDisabled().textInputAutocapitalization(.never)
      .frame(minHeight: 44).padding(.horizontal, 8)
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(colors.ink)))
      .accessibilityIdentifier("stop-search")
    Button("Search this area") { finder.capture(projection) }
      .disabled(!finder.changed(projection))
    Text("Straight-line NM from search center · \(finder.scope?.center.minutes ?? "")")
      .font(.subheadline.monospacedDigit())
    if finder.busy {
      ProgressView("Searching this phone")
    } else {
      Text(finder.coverage).font(.subheadline)
      if let scope = finder.scope {
        ForEach(model.areas) { area in
          if area.chart.listingsIncomplete, area.chart.area?.intersects(scope) == true {
            Button("Estimate update · " + area.name) { model.area(area) }
          }
        }
      }
      if finder.hits.isEmpty { Text("No local matches. Try another name or area.") }
      let hits = finder.hits
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(Array(hits.enumerated()), id: \.element.id) { i, hit in
          if i == 0 || hits[i - 1].section != hit.section {
            Text(hit.section).font(.headline).accessibilityAddTraits(.isHeader)
          }
          Button {
            finder.anchor = hit.id
            model.inspectStop(hit.stop)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              title(hit.stop)
              Text(hit.stop.summary)
              Text(String(format: "%.2f NM · ", hit.nm) + hit.stop.point.minutes)
                .font(.subheadline.monospacedDigit())
              if let reason = hit.reason { Text(reason).foregroundStyle(Color(colors.unknown)) }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .padding(.vertical, 6).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityIdentifier("stop-" + hit.id).id(hit.id)
          Divider()
        }
      }
    }
    Button("Download area") { model.area() }
  }

  @ViewBuilder private func title(_ stop: Stop) -> some View {
    Text(stop.name).font(.system(.title3, design: .rounded).weight(.semibold))
    if let pin = stop.gem {
      Label(stop.feature == nil ? "Private gem" : pin.name, systemImage: "lock.fill")
    }
    if !stop.aliases.isEmpty { Text(stop.aliases.joined(separator: " · ")).font(.subheadline) }
  }

  @ViewBuilder private func detail(_ stop: Stop) -> some View {
    title(stop)
    Text(stop.summary).bold()
    Text(stop.point.minutes).monospacedDigit()
    if stop.reference {
      Text(stop.overview ? "Overview only" : "Geographic reference")
      Button("Search this area") {
        finder.query = ""
        finder.capture(projection)
        panel.fromResults = true
        panel.selected = nil
        panel.page = .results
        model.stopHeight(.list)
      }
      Button("Download area") { model.area() }
    } else {
      Button("Compare stops") { model.compareStops(projection, opening: stop) }
        .buttonStyle(critical).disabled(!model.libraryReady)
      if let feature = stop.feature, !feature.plainListing {
        Text(feature.kind.replacingOccurrences(of: "_", with: " ").capitalized).bold()
        ForEach(feature.facts + feature.chartFacts, id: \.self) { Text($0) }
      }
      ForEach(stop.details, id: \.self) { Text($0) }
      if let pin = stop.gem, !pin.note.isEmpty {
        Text("Private note").font(.headline)
        Text(pin.note)
      }
      Button("Choose boat point") {
        panel.selected = stop
        panel.title = stop.name
        panel.prepare(.aim)
      }.buttonStyle(critical).disabled(!model.libraryReady)
      Button(stop.gem == nil ? "Save private gem" : "Edit private gem") {
        panel.edit(stop.gem ?? Gem(name: stop.name, point: stop.point, listing: stop.feature))
      }.disabled(!model.libraryReady)
    }
  }

  @ViewBuilder private var editor: some View {
    Text("Private gem").font(.headline)
    if let pin = panel.gem {
      Text("Gem name").font(.subheadline)
      TextField(
        "Name", text: Binding(get: { panel.gem?.name ?? "" }, set: { panel.gem?.name = $0 })
      ).frame(minHeight: 44)
      Text("Private note").font(.subheadline)
      TextField(
        "Private note",
        text: Binding(get: { panel.gem?.note ?? "" }, set: { panel.gem?.note = $0 }),
        axis: .vertical
      ).frame(minHeight: 44)
      positions
      if pin.point != panel.target {
        Text("Moving this pin clears its link and remembered boat point.")
      }
      if let water = pin.water {
        Button("Forget boat point · " + water.minutes) { panel.gem?.water = nil }
      }
      if let target = panel.target {
        Text("Pin · " + target.minutes).monospacedDigit()
      }
      Button("Save gem") {
        if let point = panel.target {
          panel.gem?.point = point
          model.savePrivate(panel)
        }
      }.buttonStyle(critical).disabled(panel.target == nil)
      if model.personal.gems.contains(where: { $0.id == pin.id }) {
        Button("Delete gem") { deleting = true }
          .helmDialog(
            model.recording,
            "Delete this gem and note?", isPresented: $deleting
          ) {
            Button("Delete gem", role: .destructive) {
              deleting = false
              model.savePrivate(panel, delete: true)
            }
          }
      }
    }
  }

  @ViewBuilder private var positions: some View {
    Button("Use crosshair · " + projection.center.minutes) { panel.aim(projection.center) }
    Text("WGS84 · Degrees and minutes").font(.subheadline)
    TextField(
      "40 30.000 N 014 15.000 E",
      text: Binding(
        get: { panel.entry },
        set: { text in
          panel.entry = text
          panel.target = Point(minutes: text, original: panel.target)
          panel.missing = false
          panel.message = nil
        }), axis: .vertical
    ).autocorrectionDisabled().monospacedDigit().frame(minHeight: 44).accessibilityIdentifier(
      "boat-coordinate")
    if panel.target == nil && !panel.entry.isEmpty {
      Text("Use WGS84 degrees and minutes with N or S and E or W.")
    }
    if !model.personal.waypoints.isEmpty {
      DisclosureGroup("Copy saved waypoint") {
        ForEach(model.personal.waypoints) { mark in
          Button(mark.title + " · " + mark.position.minutes) { panel.aim(mark.position) }
        }
      }.frame(minHeight: 44)
    }
  }

  private func confirm(_ stop: Stop, water: Point) {
    panel.saving = true
    let link = StopLink(id: stop.id, label: stop.name, place: stop.point, water: water)
    let areas = model.areas
    let book = model.personal
    let board = model.board
    Task {
      defer { panel.saving = false }
      do {
        let checked = try await Task.detached(priority: .userInitiated) {
          try StopConfirmation(link, book: book, areas: areas, board: board)
        }.value
        guard model.listing(stop.id) == stop else {
          panel.message = "Listing changed. Check the place again."
          return
        }
        panel.confirmation = checked
        panel.prepare(.choice)
      } catch let error as StopError {
        panel.message = error.reason
        panel.missing = error.missing
      } catch { panel.message = "Couldn’t check this point. Adjust and retry." }
    }
  }

  @ViewBuilder private func planning(_ stop: Stop) -> some View {
    Text("□ Place · " + stop.name).font(.system(.title3, design: .rounded).weight(.semibold))
    Text(stop.point.minutes).monospacedDigit()
    if let direction = projection.direction(to: stop.point) {
      Button("Place off chart · " + direction) { model.pan(stop.point) }
    }
    if let boat = panel.boat {
      if let direction = projection.direction(to: boat) {
        Button("Boat point off chart · " + direction) { model.pan(boat) }
      }
      Text(
        (panel.confirmation == nil ? "Proposed boat point · " : "Confirmed boat point · ")
          + boat.minutes
      )
      .bold().monospacedDigit().foregroundStyle(Color(colors.track))
      Button("Frame both marks") {
        let box = Bounds(stop.point, boat)
        model.pan(box.center)
        model.zoom(min(47, max(0.004, projection.fit(box) * 1.5)))
      }
    }
    if panel.page == .aim {
      Text(
        "Aim with a tap or choose coordinates. Check which side of the breakwater you’re on. The point check doesn’t check the route or grant landing permission."
      )
      if let saved = stop.preferredWater {
        Button("Aim at remembered point · " + saved.minutes) { panel.aim(saved) }
      }
      if let point = stop.waterCandidate {
        Button("Aim at pin · " + point.minutes) { panel.aim(point) }
      }
      positions
      Button("Confirm boat point") {
        if let water = panel.target { confirm(stop, water: water) }
      }.disabled(panel.target == nil).buttonStyle(critical).accessibilityIdentifier("confirm-water")
      if panel.missing {
        Button("Expand area") {
          if let water = panel.target { model.pan(water) }
          model.area()
        }
        Text("Waypoint name").font(.subheadline)
        TextField("Waypoint name", text: $panel.title).frame(minHeight: 44)
        Button("Save as separate waypoint") { model.savePrivate(panel, waypoint: true) }
      }
    } else if let confirmation = panel.confirmation {
      if panel.page == .choice {
        let path = model.personal.current?.path(.out) ?? []
        if let trip = model.personal.current, let last = path.last {
          Text("Outward · " + trip.name).font(.headline)
          Text((path.count == 1 ? "Start · " : "Current endpoint · ") + last.minutes)
          Text("Review required before replacement.")
          if path.count >= 2 {
            Text("Append · " + last.minutes + " → " + confirmation.stop.water.minutes)
            Text(
              "Replace · " + path[path.count - 2].minutes + " → " + confirmation.stop.water.minutes)
          }
          if path.count == 1 {
            Button("Complete start-only draft") { model.commitStop(panel, edit: .append) }
              .buttonStyle(critical)
          } else {
            Text(
              "Append keeps the current endpoint as a turn. Replace moves only the endpoint. Both keep one destination stay."
            )
            Button("Append") { model.commitStop(panel, edit: .append) }.buttonStyle(critical)
            Button("Replace") { model.commitStop(panel, edit: .replace) }.buttonStyle(critical)
          }
        }
        Button("New passage · Choose start") {
          panel.title = stop.name
          panel.prepare(.start)
        }.buttonStyle(critical)
        if stop.gem?.water != confirmation.stop.water {
          if stop.gem == nil { TextField("New gem name", text: $panel.title).frame(minHeight: 44) }
          Button("Remember with gem") {
            var pin = stop.gem ?? Gem(name: panel.title, point: stop.point, listing: stop.feature)
            pin.water = confirmation.stop.water
            panel.gem = pin
            model.savePrivate(panel, remember: true)
          }
        }
      } else if panel.page == .shared, let edit = panel.pending {
        Text("Move the shared return start too? The reviewed pair stays selected.")
        Button("Move both drafts") { model.commitStop(panel, edit: edit, shared: .both) }
          .buttonStyle(critical)
        Button("Disconnect · Edit outward only") {
          model.commitStop(panel, edit: edit, shared: .disconnect)
        }.buttonStyle(critical)
        Button("Cancel change") { panel.page = .choice }
      } else {
        Text("Choose start").font(.headline)
        Text("Passage name").font(.subheadline)
        TextField("Passage name", text: $panel.title).frame(minHeight: 44)
        positions
        if let start = panel.target {
          Text("Start · " + start.minutes).monospacedDigit()
          Button("Frame start and boat point") {
            let box = Bounds(start, confirmation.stop.water)
            model.pan(box.center)
            model.zoom(min(47, max(0.004, projection.fit(box) * 1.5)))
          }
          Button("Create outward draft") {
            model.commitStop(panel, edit: .new(name: panel.title, start: start))
          }.buttonStyle(critical)
        }
      }
      Button("Cancel planning") {
        panel.prepare(.detail)
        panel.confirmation = nil
      }
    }
  }
}

struct StopReturn: View {
  let model: ChartModel
  let panel: StopPanel
  let colors: ChartColors
  @Environment(\.dynamicTypeSize) private var type
  private func back() {
    panel.message = nil
    switch panel.page {
    case .results:
      model.stopPanel = nil
      model.show(panel.origin)
    case .detail:
      if panel.fromResults {
        panel.selected = nil
        panel.page = .results
        model.stopHeight(panel.listLevel)
      } else {
        model.stopPanel = nil
        model.show(panel.origin)
      }
    case .gem, .aim:
      panel.confirmation = nil
      panel.target = nil
      if panel.selected != nil {
        panel.page = .detail
      } else if panel.fromResults {
        panel.page = .results
      } else {
        model.stopPanel = nil
      }
    case .choice:
      if let water = panel.boat { panel.aim(water) }
      panel.confirmation = nil
      panel.page = .aim
    case .start, .shared: panel.page = .choice
    }
  }

  var body: some View {
    let label =
      panel.page == .detail && panel.fromResults
      ? "Back to results" : panel.page == .results ? "Close Search" : "Back"
    Button(action: back) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.uturn.backward")
        if !type.isAccessibilitySize { Text(label) }
      }.frame(maxWidth: .infinity)
    }.buttonStyle(InstrumentButton(colors: colors, critical: true))
      .accessibilityLabel(label)
      .accessibilityIdentifier("stop-back")
      .disabled(panel.saving)
      .padding(.horizontal, 12).padding(.vertical, 4)
      .background(Color(colors.land))
  }
}
