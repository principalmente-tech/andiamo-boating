import Foundation

public enum ChartLayer: String, CaseIterable, Sendable {
  case names = "Names"
  case personal = "Personal marks"
  case aids = "Aids"
  case soundings = "Soundings"
  case contours = "Contours"
}

extension Feature {
  public func visible(hiding hidden: Set<ChartLayer>) -> Bool {
    if restrictive
      || tags.keys.contains(where: {
        $0.contains("restriction") || $0.contains("prohibited") || $0.contains("hazard")
      })
    {
      return true
    }
    switch kind {
    case "sounding", "depth": return !hidden.contains(.soundings)
    case "depth_contour", "contour": return !hidden.contains(.contours)
    case "place": return !hidden.contains(.names)
    default:
      if ["light", "beacon", "buoy", "lighthouse"].contains(where: { kind.hasPrefix($0) }) {
        return !hidden.contains(.aids)
      }
      return true
    }
  }
}

extension Snapshot {
  public func detailLabel(width: Double) -> String {
    if span >= 5 { return "Overview" }
    guard hasDetail(at: center) else { return "Missing detail" }
    let patch = detail?.first(where: { $0.contains(center) })
    if let metres = patch?.resolutionMetres ?? (detail == nil ? profile.resolutionMetres : nil),
      metres.isFinite, metres > 0
    {
      let step = span / max(1, width) * scale(at: center.lat).x
      return step < metres ? "Overzoom" : metres.formatted() + " m detail"
    }
    let local = patch?.revisions ?? (detail == nil ? revisions : [])
    guard local.contains(where: { $0.hasPrefix("pm/") && $0.contains("/z12/") }) else {
      return "Resolution unknown"
    }
    // Native vector tile quantization, independent of OSM survey accuracy.
    return span / width < 360.0 / (4096 * 4096) ? "Overzoom" : "Accuracy unknown"
  }
}
