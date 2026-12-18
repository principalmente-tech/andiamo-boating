import Foundation

/// Berth listings describe limits, never the water column or an approval.
public enum StopFit {
  public static func lines(
    stop: Stop, point: Point?, areas: [SavedArea], boat: TripBoat, width: PassageWidth,
    approach: LegCheck?, now: Date = Date()
  ) -> [String] {
    guard let point else {
      return [
        "Confirm a water point · Stop depth unknown · Approach unchecked · Berth limits unknown"
      ]
    }
    var lines = [depth(point, areas: areas, now: now)]
    if let approach, approach.path.last == point, approach.width == width {
      let limiting = approach.issues.filter { $0.clearance?.kind == .depth }.min {
        $0.clearance!.remaining < $1.clearance!.remaining
      }
      if let limiting, let reading = limiting.clearance {
        let status = limiting.shortfall ? "Review estimate" : "Limiting estimate"
        lines.append("Approach · \(status) · Leg \(limiting.leg) · " + reading.label)
      }
      if approach.issues.contains(where: { $0.source == "unchecked/depth" }) || limiting == nil {
        lines.append("Approach · Depth unchecked")
      }
    } else {
      lines.append("Approach unchecked")
    }

    let listings = stop.listings.filter {
      $0.stopRoles.contains { ["Marina", "Mooring buoy", "Anchorage"].contains($0) }
        && $0.distance(to: point) == 0
    }
    if listings.isEmpty {
      lines.append("Berth or anchorage limits unknown at this point")
    } else {
      let prohibited = listings.contains(where: \.prohibited)
      if prohibited { lines.insert("Navigation prohibited", at: 0) }
      lines.append(
        comparison("Length", boat.value(.length), ["maxlength", "maxlength:boat"], listings))
      lines.append(
        comparison("Beam", width.beam, ["maxwidth", "maxwidth:boat", "maxbeam"], listings))
      lines.append(
        comparison("Loaded draft", boat.value(.loadedDraft), ["maxdraft", "maxdraught"], listings))
      lines.append(prohibited ? "Vacancy unknown" : "Vacancy and permission unknown")
    }
    return lines
  }

  private static func comparison(
    _ title: String, _ input: Double?, _ keys: [String], _ listings: [Feature]
  ) -> String {
    let label = title + " · " + (input.map { "\($0) m" } ?? "Boat value missing") + " · "
    let entries = Set(
      listings.flatMap { item in
        keys.compactMap { item.tags[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
      })
    guard !entries.isEmpty else { return label + "Listed maximum unknown" }
    var limits = Set<Double>()
    var issues = Set<String>()
    for raw in entries {
      if FuelInputs.number(raw) != nil {
        issues.insert("Units missing")
      } else if raw.hasSuffix("m"), let metres = FuelInputs.number(String(raw.dropLast())),
        metres > 0
      {
        limits.insert(metres)
      } else {
        issues.insert("Unsupported units or value")
      }
    }
    if limits.count > 1 { issues.insert("Conflicting limits") }
    if !issues.isEmpty {
      return label + issues.sorted().joined(separator: " · ") + " · "
        + entries.sorted().joined(separator: " / ")
    }
    guard let limit = limits.first else { return label + "Listed maximum unknown" }
    let fact = label + "Listed maximum \(limit) m"
    guard let input else { return fact }
    if input == limit { return fact + " · At limit" }
    return fact + (input > limit ? " · Exceeds" : " · Below limit")
  }

  // A single charted sounding is a reference at its exact coordinate.
  // Neither an adjacent sounding nor a conflicting datum supports a value.
  private static func sounding(_ item: Feature) -> String? {
    let tags = item.tags
    let datums = Set(["depth:datum", "seamark:vertical_datum"].compactMap { tags[$0] })
    let raw = ["seamark:sounding:depth", "depth"].compactMap { tags[$0] }
    let depths = raw.compactMap { Double($0) }
    guard datums.count == 1, let datum = datums.first,
      ["LAT", "MLLW", "MSL", "HAT", "MHWS", "MHW", "MLW"].contains(datum),
      depths.count == raw.count, Set(depths).count == 1, let metres = depths.first,
      metres.isFinite, metres >= 0
    else { return nil }
    return "\(metres) m below \(datum) · Reference only · Sounding · Uncertainty unknown"
  }

  private static func depth(_ point: Point, areas: [SavedArea], now: Date) -> String {
    var facts = Set<String>()
    for patch in ChartEvidence(areas: areas, now: now).patches
    where !patch.supplemental
      && LegFootprint(regions: patch.regions, holes: patch.holes).contains(point)
    {
      for item in patch.features {
        if Task.isCancelled { return "Stop depth unknown" }
        if let record = item.clearance, record.kind == .depth, item.distance(to: point) == 0 {
          facts.insert(
            "\(record.metres) m below \(record.reference) · Reference only · Least depth · Uncertainty \(record.uncertainty) m"
          )
        } else if item.kind == "sounding", item.paths == [[point]],
          let fact = sounding(item)
        {
          facts.insert(fact)
        }
      }
    }
    guard !facts.isEmpty else { return "Stop depth unknown" }
    let prefix = facts.count == 1 ? "Stop depth · " : "Stop depth uncertain · Multiple records · "
    return prefix + facts.sorted().joined(separator: " / ")
  }
}
