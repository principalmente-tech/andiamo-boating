import Foundation

public enum ClearanceKind: String, Codable, Hashable, Sendable {
  case depth, overhead
}

/// A qualified original extractor supplies the signed change for this specific
/// feature in its own datum, applicable throughout the published interval.
struct ClearanceAdjustment: Hashable, Codable, Sendable {
  let start, end: Date
  let rise, uncertainty: Double
  let revision: String
  var reference, constraint: String

  var valid: Bool {
    start < end && start >= .distantPast && end <= .distantFuture
      && rise.isFinite && uncertainty.isFinite && uncertainty >= 0
      && !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

/// Only original extractors that establish coverage, quality, permitted use
/// and validity for the chart edition may attach a measurement. Source tags
/// alone cannot grant this status.
struct ClearanceRecord: Hashable, Codable, Sendable {
  let kind: ClearanceKind
  let id, revision, reference: String
  let metres, uncertainty: Double
  var adjustments: [ClearanceAdjustment]
}

enum ClearanceRejection: String, Sendable {
  case display, isolatedSounding, contour, unavailableOpening, unverifiedDepth
  case geometry, semantics, reference, revision, quality
}

extension Feature {
  private var opening: Bool {
    ["opening", "bridge", "cable_overhead", "overhead_cable"].contains(kind)
      || tags["seamark:bridge:clearance_height"] != nil
      || tags["maxheight:marine"] != nil
  }

  var clearanceRejection: ClearanceRejection? {
    if id.hasPrefix("pm/") { return .display }
    if kind == "sounding" { return .isolatedSounding }
    if kind == "depth_contour" { return .contour }
    guard let measurement else {
      if opening { return .unavailableOpening }
      if ["least_depth", "depth_area", "dredged_area"].contains(kind) || tags["depth"] != nil {
        return .unverifiedDepth
      }
      return nil
    }
    guard measurement.kind == .depth ? kind == "least_depth" : kind == "opening" else {
      return .semantics
    }
    guard ["LAT", "MLLW", "MSL", "HAT", "MHWS", "MHW", "MLW"].contains(measurement.reference) else {
      return .reference
    }
    guard
      [measurement.id, measurement.revision].allSatisfy({
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      })
    else { return .revision }
    guard measurement.metres.isFinite, measurement.metres >= 0, measurement.uncertainty.isFinite,
      measurement.uncertainty >= 0
    else { return .quality }
    guard let parts, !parts.isEmpty, footprint != nil else { return .geometry }
    var offset = 0
    for count in parts {
      guard count >= 0, max(1, count) <= paths.count - offset else { return .geometry }
      if count == 0 {
        guard measurement.kind == .overhead, Set(paths[offset]).count >= 2 else { return .geometry }
      } else {
        for ring in paths[offset..<(offset + count)] {
          guard ring.count >= 4, ring.first == ring.last, Set(ring).count >= 3 else {
            return .geometry
          }
        }
      }
      offset += max(1, count)
    }
    return offset == paths.count ? nil : .geometry
  }

  var clearance: ClearanceRecord? {
    guard var record = measurement, clearanceRejection == nil else { return nil }
    let reference = record.reference
    let constraint = record.id
    record.adjustments.removeAll {
      !$0.valid || $0.reference != reference || $0.constraint != constraint
    }
    return record
  }

  var clearanceGap: String? {
    guard opening, clearance == nil else { return nil }
    return measurement == nil || clearanceRejection == .reference
      ? "Overhead unchecked · Available height or reference missing" : "Overhead unchecked"
  }
}
