import Foundation

private func geometryKey(_ shape: some Encodable) -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  return (try? encoder.encode(shape)).map(digest) ?? ""
}

extension NoticeShape {
  fileprivate var barrier: Feature {
    var geometry = paths
    var components = [0]
    if case .polygon = self {
      components = [geometry.count]
      for i in geometry.indices {
        if let first = geometry[i].first, geometry[i].last != first { geometry[i].append(first) }
      }
    }
    return Feature(id: "", kind: "notice", paths: geometry, parts: components)
  }
}

extension Notice {
  fileprivate func alarm(staged: Set<String>, heads: [String: Notice]) -> TripAlarm {
    // Passage projections clip the old report at a scheduled revision.
    // Fingerprint the actual issue so cancellation alone cannot sound.
    let original =
      heads[id].flatMap { $0.issued == issued && $0.identifier == identifier ? $0 : nil } ?? self
    let instructions = [original.title, original.wording, original.scope].map {
      $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let extent = shapes.map(geometryKey).sorted()
    let supplement = staged.contains(id)
    let material =
      [
        kind.rawValue, String(start.timeIntervalSince1970),
        original.end.map { String($0.timeIntervalSince1970) } ?? "",
      ] + instructions + extent
    return TripAlarm(
      id: supplement ? identifier : id,
      category: supplement ? .hazard : kind == .marine ? .weather : .navigation,
      title: title, material: material.joined(separator: "\n"), blocking: kind == .closure,
      start: start, end: end, notice: self, checked: downloaded)
  }
}

extension Feature {
  fileprivate func alarm(accuracy: Double?, checked: Date?) -> TripAlarm {
    if kind == "coastline" {
      return TripAlarm(
        id: "shore", category: .hazard, title: "Land or coastline",
        material: "shore", blocking: true, checked: checked)
    }
    let schedule = CrossingWindow(self)
    var text = kind.replacingOccurrences(of: "_", with: " ").capitalized
    if let name { text += " · " + name }
    if prohibited && schedule == nil { text += " · Hours unresolved" }
    let extent = geometryKey(paths)
    let material = [kind, extent, String(max(accuracy ?? 0, uncertaintyMetres))] + chartFacts
    return TripAlarm(
      id: id, category: .hazard, title: text, material: material.joined(separator: "\n"),
      blocking: solid || prohibited, start: schedule?.start, end: schedule?.end, checked: checked)
  }

  // True requires the entire uncertainty disk to lie in the interior.
  // Nil means no overlap, including a disk entirely within a hole.
  fileprivate func contact(at point: Point, radius: Double) -> Bool? {
    guard let bounds = footprint else { return nil }
    let delta = (radius + 0.00002) / 60000
    guard bounds.west <= point.lon + delta, bounds.east >= point.lon - delta,
      bounds.south <= point.lat + delta, bounds.north >= point.lat - delta
    else { return nil }
    if (try? touchesBoundary(point, paths, radius)) == true { return false }
    return !polygons.isEmpty && distance(to: point) == 0 ? true : nil
  }
}

private struct HazardEvidence {
  let context: LegContext
  let dates: [UUID: Date]
  let notices: [Notice]
  let staged: Set<String>
  let heads: [String: Notice]
  let now: Date

  init(
    _ trip: FreeTrip, _ areas: [SavedArea], _ evidence: [Snapshot], _ board: WarningBoard,
    _ now: Date
  ) {
    var maps = areas
    for (offset, snapshot) in evidence.enumerated()
    where snapshot.area != nil && !areas.contains(where: { $0.chart == snapshot }) {
      // The index is only a deterministic tie breaker for anonymous replay charts.
      let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llx", offset))!
      maps.append(SavedArea(id: id, name: "", chart: snapshot))
    }
    dates = maps.reduce(into: [:]) { $0[$1.id] = $1.chart.downloaded }
    let route = trip.guidance?.route
    context = LegContext(
      areas: maps, notices: [], now: now, width: route?.width ?? PassageWidth(),
      boat: route?.boat ?? TripBoat())
    self.now = now
    heads = board.incidents
    staged = Set(board.mandatory.map(\.id))
    notices = board.advanced(to: now).passageNotices.filter {
      $0.kind != .regional && !$0.shapes.isEmpty && $0.issued <= now
        && ($0.end ?? .distantFuture) > now && ($0.retainUntil ?? .distantFuture) > now
    }
  }

  func contacts(_ fix: TripFix) -> [TripAlarm] {
    guard fix.reliable(at: now, precise: true) else { return [] }
    var result = [TripAlarm]()
    func add(_ alarm: TripAlarm, certain: Bool) {
      guard (alarm.start ?? .distantPast) <= now, (alarm.end ?? .distantFuture) > now else {
        return
      }
      var item = alarm
      item.contact = true
      item.certain = certain
      item.from = fix.point
      result.append(item)
    }
    let base = fix.error + context.width.radius
    for notice in notices where notice.start <= now {
      let hits = notice.shapes.compactMap { $0.barrier.contact(at: fix.point, radius: base) }
      if !hits.isEmpty {
        add(notice.alarm(staged: staged, heads: heads), certain: hits.contains(true))
      }
    }

    for (i, layer) in context.layers.enumerated() {
      let checked = dates[context.patches[i].id]
      func relevant(_ radius: Double) -> Bool {
        layer.footprint.contains(fix.point)
          || (try? touchesBoundary(fix.point, layer.edges, radius)) == true
      }
      for (radius, group) in layer.groups where relevant(fix.error + radius) {
        for item in group {
          let feature = item.feature
          guard let certain = feature.contact(at: fix.point, radius: fix.error + radius) else {
            continue
          }
          add(feature.alarm(accuracy: layer.accuracy, checked: checked), certain: certain)
        }
      }
      if !layer.coasts.isEmpty, relevant(fix.error + layer.shoreRadius) {
        let contacts = layer.coasts.compactMap { feature in
          feature.contact(
            at: fix.point, radius: base + max(layer.accuracy ?? 0, feature.uncertaintyMetres))
        }
        if let coast = layer.coasts.first,
          !contacts.isEmpty
            || (try? leftOfShore(fix.point, paths: layer.coasts.flatMap(\.lines))) == true
        {
          add(
            coast.alarm(accuracy: layer.accuracy, checked: checked),
            certain: contacts.isEmpty || contacts.contains(true))
        }
      }
      for feature in layer.vertical {
        let radius = base + max(layer.accuracy ?? 0, feature.uncertaintyMetres)
        guard let record = feature.clearance, relevant(radius),
          let certain = feature.contact(at: fix.point, radius: radius)
        else { continue }
        var scan = ClearanceScan(boat: context.boat)
        scan.apply(
          feature, record: record, spans: [0...0], radius: radius, leg: 0,
          point: { _ in fix.point }, instant: { _ in now })
        for estimate in scan.estimates where estimate.shortfall {
          add(estimate.alarm(checked: checked), certain: certain)
        }
      }
    }
    return result
  }
}

extension LegIssue {
  fileprivate func alarm(checked: Date?) -> TripAlarm {
    TripAlarm(
      id: source, category: .hazard, title: "Clearance estimate · " + reason,
      material: fact, checked: checked)
  }
}

enum HazardSweep {
  static func contacts(
    trip: FreeTrip, fix: TripFix, areas: [SavedArea], evidence: [Snapshot],
    board: WarningBoard, now: Date
  ) -> [TripAlarm] {
    HazardEvidence(trip, areas, evidence, board, now).contacts(fix)
  }

  static func confirmedMetres(trip: FreeTrip, fix: TripFix?, trusted: Bool) -> Double {
    guard let section = trip.guidance else { return 0 }
    let path = section.route.path
    guard let line = Geodesic(path[section.leg], path[section.leg + 1]) else { return 0 }
    func confirmed(_ sample: TripFix) -> Double? {
      let projection = line.project(sample.point)
      guard projection.finiteDistance <= sample.error + 0.00002 else { return nil }
      return max(0, projection.along - sample.error)
    }
    if trusted, let fix, let offset = confirmed(fix) { return offset }
    let start = section.transitions.last?.fix.time ?? section.start.time
    for segment in trip.segments.reversed() {
      for sample in segment.samples.reversed() {
        guard sample.time >= start else { return 0 }
        if sample.time == fix?.time && !trusted { continue }
        if let offset = confirmed(sample) { return offset }
      }
    }
    return 0
  }

  static func evaluate(
    trip: FreeTrip, fix: TripFix?, areas: [SavedArea], evidence: [Snapshot],
    board: WarningBoard, now: Date, trusted: Bool
  ) -> [TripAlarm] {
    guard trip.end == nil else { return [] }
    let source = HazardEvidence(trip, areas, evidence, board, now)
    var result = fix.map(source.contacts) ?? []
    guard let section = trip.guidance, !section.passed else { return result }
    let route = section.route
    let path = route.path
    let selected = section.leg
    let offset = confirmedMetres(trip: trip, fix: fix, trusted: trusted)
    var speed: Double?
    var along = offset
    if trusted, let fix, fix.reliable(at: now, precise: true),
      let line = Geodesic(path[selected], path[selected + 1])
    {
      let position = line.project(fix.point)
      if position.finiteDistance <= fix.error + 0.00002 {
        along = position.along
        speed = route.knots
      }
    }
    let onward = source.stretches(
      path, start: selected, confirmed: offset,
      initial: -along, knots: speed, section: section, returning: false)
    result += onward.alarms
    if !route.back.isEmpty {
      let connected = path.last == route.back.first && route.stay != nil
      let delay = (route.stay ?? 0) * (speed ?? 0) * 1852 / 3600
      result +=
        source.stretches(
          route.back, start: 0, confirmed: 0, initial: onward.distance + delay,
          knots: connected ? speed : nil, section: section, returning: true
        ).alarms
    }
    return result
  }
}

extension HazardEvidence {
  fileprivate func stretches(
    _ path: [Point], start: Int, confirmed: Double, initial: Double,
    knots: Double?, section: GuidedSection, returning: Bool
  ) -> (alarms: [TripAlarm], distance: Double) {
    var distance = initial
    var alarms = [TripAlarm]()
    for index in path.indices.dropLast().dropFirst(start) {
      guard let line = Geodesic(path[index], path[index + 1]) else { break }
      let lower = index == start ? confirmed : 0
      func instant(_ metres: Double) -> Date? {
        guard let knots, knots.isFinite && knots > 0 else { return nil }
        let date = now + max(0, distance + metres) / 1852 / knots * 3600
        return date <= .distantFuture ? date : nil
      }
      func add(_ alarm: TripAlarm, _ span: Span) {
        guard span.upperBound >= lower else { return }
        let lo = max(lower, span.lowerBound)
        var fact = alarm
        fact.leg = index + 1
        fact.distance = max(0, distance + lo)
        fact.returning = returning
        fact.from = line.point(at: lo)
        fact.to = line.point(at: span.upperBound)
        fact.entry = instant(lo)
        fact.exit = instant(span.upperBound)
        if let start = fact.start {
          if CrossingWindow(start: start, end: fact.end).separation(
            entry: fact.entry, exit: fact.exit) != nil
          {
            return
          }
          if fact.entry == nil && start > now && !fact.blocking { fact.quiet = true }
        }
        if let end = fact.end, end <= now { return }
        alarms.append(fact)
      }
      let geometry = LegGeometry(line)
      for notice in notices {
        var hits = [Span]()
        for shape in notice.shapes {
          if let spans = try? geometry.intersections(shape.barrier, radius: context.width.radius) {
            hits += spans
          }
        }
        for span in union(hits) { add(notice.alarm(staged: staged, heads: heads), span) }
      }
      // Use the planner's full geometry and datum-aware vertical checks.
      // Keep the original leg so the estimate signature survives motion.
      if let check = try? LegCheck(
        path: [line.start, line.end], context: context,
        departure: now, knots: knots, offsetMetres: distance)
      {
        for item in check.issues where item.upper >= lower {
          if item.shortfall {
            var alarm = item.alarm(checked: dates.values.min())
            alarm.quiet =
              !returning
              && section.estimates.contains {
                $0.leg == index + 1 && $0.source == item.source && $0.shortfall
                  && $0.lower == item.lower && $0.upper == item.upper
                  && ($0.clearance?.remaining ?? 0) <= (item.clearance?.remaining ?? 0)
              }
            add(alarm, item.lower...item.upper)
          } else if item.source == "shore" {
            add(
              TripAlarm(
                id: "shore", category: .hazard, title: "Land or coastline", material: "shore",
                blocking: true, checked: dates.values.min()), item.lower...item.upper)
          } else if !item.isEstimate && !item.clearanceGap && item.kind != .gap
            && item.source != "limits"
          {
            for (i, patch) in context.patches.enumerated() {
              guard
                let feature = patch.features.first(where: { $0.id == item.source && $0.restrictive }
                )
              else { continue }
              let alarm = feature.alarm(
                accuracy: context.layers[i].accuracy, checked: dates[patch.id])
              add(alarm, item.lower...item.upper)
            }
          }
        }
      }
      distance += line.meters
    }
    return (alarms, distance)
  }
}
