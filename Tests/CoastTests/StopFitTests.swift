import Foundation
import Testing

@testable import Coast

struct StopFitTests {
  private let point = Point(9, 40)
  private let entrance = Point(8.99, 40)

  private func listing(_ tags: [String: String]) -> Feature {
    Feature(id: "buoy", kind: "mooring_buoy", paths: [[point]], tags: tags)
  }

  @Test func compareDimensionsIndependently() throws {
    var profile = BoatProfile(beam: 3)
    profile.length = 10
    var edit = BoatReview(boat: TripBoat(), speed: "", width: PassageWidth(), proposed: profile)
    let item = listing([
      "maxlength": "10 m", "maxbeam": "3 m", "maxdraught": "2 m", "capacity": "5",
    ])
    func lines() throws -> String {
      StopFit.lines(
        stop: Stop(item, point: point, downloaded: nil), point: point, areas: [],
        boat: edit.boat, width: try #require(edit.width), approach: nil
      ).joined(separator: "\n")
    }
    #expect(try lines().contains("Length · 10.0 m · Listed maximum 10.0 m · At limit"))
    edit.edit(.length, "11")
    #expect(try lines().contains("Length · 11.0 m · Listed maximum 10.0 m · Exceeds"))
    #expect(try lines().contains("Beam · 3.0 m · Listed maximum 3.0 m · At limit"))
    #expect(try lines().contains("Loaded draft · Boat value missing · Listed maximum 2.0 m"))
    #expect(try lines().contains("Stop depth unknown"))
    #expect(try lines().contains("Vacancy and permission unknown"))
    let saved = try JSONDecoder().decode(TripBoat.self, from: JSONEncoder().encode(edit.boat))
    #expect(saved.value(.length) == 11)
    #expect(saved.profile?.length == 10)
    edit.restore(.length)
    #expect(edit.boat.value(.length) == 10)
  }

  @Test func prohibitionIsIndependentOfLimits() {
    let item = listing(["navigation": "no", "maxlength": "10 m"])
    let stop = Stop(item, point: point, downloaded: nil)
    #expect(stop.waterCandidate == nil)
    let lines = StopFit.lines(
      stop: stop, point: point, areas: [], boat: TripBoat(),
      width: PassageWidth(), approach: nil)
    #expect(lines.first == "Navigation prohibited")
    #expect(!lines.contains("Vacancy and permission unknown"))
  }

  @Test func missingUnitsAndConflictingRecords() {
    let stop = Stop(
      listing(["maxlength": "10", "maxbeam": "7 ft", "maxdraft": "2 m"]),
      point: point, downloaded: nil, others: [listing(["maxdraught": "3 m"])])
    func lines(_ p: Point?) -> String {
      StopFit.lines(
        stop: stop, point: p, areas: [], boat: TripBoat(), width: PassageWidth(),
        approach: nil
      ).joined(separator: "\n")
    }
    #expect(lines(point).contains("Units missing"))
    #expect(lines(point).contains("Unsupported units"))
    #expect(lines(point).contains("Conflicting limits"))
    #expect(!lines(entrance).contains("Conflicting limits"))
    #expect(lines(nil).contains("Confirm a water point"))
  }

  @Test func onlyPointDepthAndSeparateApproach() throws {
    var chart = Snapshot()
    chart.area = Bounds(Point(8.9, 39.9), Point(9.1, 40.1))
    let ring = [
      Point(8.98, 39.99), Point(8.995, 39.99), Point(8.995, 40.01), Point(8.98, 40.01),
      Point(8.98, 39.99),
    ]
    let stop = Stop(listing(["maxdraft": "1 m"]), point: point, downloaded: nil)
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(8.9, 39.9), Point(8.9, 40.1)]]),
      Feature(
        id: "sill", kind: "least_depth", paths: [ring], parts: [1],
        clearance:
          ClearanceRecord(
            kind: .depth, id: "sill", revision: "v1", reference: "LAT", metres: 1, uncertainty: 0.1,
            adjustments: [])),
      Feature(
        id: "sound", kind: "sounding", paths: [[entrance]],
        tags: ["depth": "5", "depth:datum": "LAT"]),
      Feature(
        id: "dry", kind: "sounding", paths: [[point]], tags: ["depth": "-2", "depth:datum": "LAT"]),
    ]
    var boat = TripBoat()
    boat.profile = BoatProfile()
    boat.profile?.loadedDraft = 1
    let now = Date()
    func lines() throws -> String {
      let area = SavedArea(id: UUID(), name: "Inlet", chart: chart)
      let leg = try LegCheck(
        path: [entrance, point], areas: [area], notices: [], now: now, boat: boat)
      return StopFit.lines(
        stop: stop, point: point, areas: [area], boat: boat,
        width: PassageWidth(), approach: leg, now: now
      ).joined(separator: "\n")
    }
    #expect(try lines().contains("Stop depth unknown"))
    #expect(try lines().contains("Approach · Review estimate"))
    #expect(try lines().contains("Depth unchecked"))
    chart.features.removeLast()
    chart.features.append(
      Feature(
        id: "here", kind: "sounding", paths: [[point]], tags: ["depth": "3", "depth:datum": "MLLW"])
    )
    #expect(try lines().contains("Stop depth · 3.0 m below MLLW · Reference only"))
    chart.features.removeLast()
    chart.features.append(
      Feature(
        id: "ambiguous", kind: "sounding", paths: [[point]],
        tags: ["depth": "3", "depth:datum": "MLLW", "seamark:vertical_datum": "LAT"])
    )
    #expect(try lines().contains("Stop depth unknown"))
    chart.features.removeLast()
    chart.features.append(
      Feature(
        id: "here", kind: "sounding", paths: [[point]], tags: ["depth": "3", "depth:datum": "MLLW"])
    )
    chart.holes = [Bounds(Point(8.999, 39.999), Point(9.001, 40.001))]
    #expect(try lines().contains("Stop depth unknown"))
  }
}
