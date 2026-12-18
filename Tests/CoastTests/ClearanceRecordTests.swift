import Foundation
import Testing

@testable import Coast

private let surveyRing = [
  Point(12.56, 44.07), Point(12.59, 44.07), Point(12.59, 44.10), Point(12.56, 44.07),
]

private func measured(
  _ kind: ClearanceKind, reference: String = "LAT", metres: Double = 2,
  uncertainty: Double = 0.3, adjustments: [ClearanceAdjustment] = []
) -> ClearanceRecord {
  ClearanceRecord(
    kind: kind, id: "reach", revision: "r1", reference: reference,
    metres: metres, uncertainty: uncertainty, adjustments: adjustments)
}

@Test func clearanceRecordEligibility() throws {
  func feature(
    _ record: ClearanceRecord, id: String = "reach", kind: String = "least_depth",
    parts: [Int] = [1]
  ) -> Feature {
    Feature(id: id, kind: kind, paths: [surveyRing], parts: parts, clearance: record)
  }
  #expect(feature(measured(.depth)).clearance == measured(.depth))
  #expect(feature(measured(.depth), id: "pm/1").clearance == nil)
  #expect(feature(measured(.depth), parts: [0]).clearance == nil)
  #expect(feature(measured(.depth, metres: -1)).clearance == nil)
  #expect(feature(measured(.depth, uncertainty: -.infinity)).clearance == nil)
  #expect(feature(measured(.depth), kind: "depth_contour").clearance == nil)
  for datum in ["unknown", "Harmonic zero", "survey geoid"] {
    #expect(feature(measured(.depth, reference: datum)).clearance == nil)
  }
  #expect(feature(measured(.overhead), kind: "light").clearance == nil)
  let missing = feature(measured(.overhead, reference: ""), kind: "opening")
  #expect(missing.clearance == nil && missing.clearanceGap != nil)
  let bridge = Feature(
    id: "osm/way/2", kind: "bridge", paths: [surveyRing],
    tags: ["height": "10", "height:datum": "HAT", "seamark:bridge:clearance_height": "4"])
  #expect(bridge.clearance == nil && bridge.clearanceGap != nil)
  let sounding = try SurveyCatalog.read([Bounds.basin])
  #expect(sounding.count == 921)
  #expect(sounding.allSatisfy { $0.clearance == nil && $0.clearanceRejection != nil })
}

@Test func clearanceRecordOriginalDownloadAndOverlap() async throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let shore = Feature(id: "shore", kind: "coastline", paths: [Array(surveyRing.prefix(2))])
  let depth = Feature(
    id: "reach", kind: "least_depth", paths: [surveyRing], parts: [1],
    clearance: measured(.depth))
  let overhead = Feature(
    id: "bridge", kind: "opening", paths: [Array(surveyRing.prefix(2))],
    parts: [0], clearance: measured(.overhead, reference: "HAT"))
  var request = Snapshot()
  request.first = Point(12.5, 44)
  request.second = Point(12.6, 44.1)
  let engine = ChartEngine(directory: dir)
  let original = try await engine.prepare(
    request,
    display: { cells, _, _ in Layer(revision: "display", features: [], covered: cells) },
    original: { cells, _, _ in
      Layer(revision: "r1", features: [shore, depth, overhead], covered: cells)
    })
  try LocalStore(directory: dir).promote(original, id: UUID(), name: "test", pinned: false)
  let reopened = try LocalStore(directory: dir).library(now: .now, permitted: true)
  var overlay = original
  overlay.features = [shore]
  overlay.downloaded = original.downloaded?.addingTimeInterval(10)
  let areas = reopened + [SavedArea(id: UUID(), name: "overlay", chart: overlay)]
  let evidence = ChartEvidence(areas: areas, now: .now)
  #expect(
    Set(evidence.patches.flatMap(\.features).compactMap(\.clearance))
      == Set([depth, overhead].compactMap(\.clearance)))
  #expect(evidence.patches.contains { $0.supplemental && $0.features.contains(overhead) })
}

@Test func clearanceRecordRequiresMatchingAdjustment() throws {
  let tie = ClearanceAdjustment(
    start: .distantPast, end: .distantFuture, rise: 0.3, uncertainty: 0.1,
    revision: "documented tie v1", reference: "LAT", constraint: "reach")
  var wrongWater = tie
  wrongWater.constraint = "other inlet"
  var wrongReference = tie
  wrongReference.reference = "MSL"
  var invalid = tie
  invalid.reference = "Harmonic zero"
  let feature = Feature(
    id: "reach", kind: "least_depth", paths: [surveyRing], parts: [1],
    clearance: measured(.depth, adjustments: [wrongWater, wrongReference, invalid, tie]))
  #expect(feature.clearance?.adjustments == [tie])
}

@Test func clearanceRecordRejectsDisplayInjection() async throws {
  let depth = Feature(
    id: "reach", kind: "least_depth", paths: [surveyRing], parts: [1],
    clearance: measured(.depth))
  var request = Snapshot()
  request.first = Point(12.5, 44)
  request.second = Point(12.6, 44.1)
  await #expect(throws: CoastError.invalid) {
    try await ChartEngine().prepare(
      request,
      display: { cells, _, _ in Layer(revision: "display", features: [depth], covered: cells) },
      original: { cells, _, _ in Layer(revision: "r1", features: [], covered: cells) })
  }
}
