#if DEBUG
  import Foundation

  public struct ClearanceExercise: Sendable {
    public let book: Personal
    public let area: SavedArea
    public let board: WarningBoard

    public init(_ direction: Course) throws {
      let outing = try DepartureExercise(minute: 0, fuel: true)
      var local = outing.book
      var chart = outing.area.chart
      let ring = [
        Point(8.922, 44.403), Point(8.926, 44.403), Point(8.926, 44.404),
        Point(8.922, 44.404), Point(8.922, 44.403),
      ]
      chart.features.append(
        Feature(
          id: "sill", kind: "least_depth", paths: [ring], parts: [1],
          clearance: ClearanceRecord(
            kind: .depth, id: "sill", revision: "1", reference: "LAT", metres: 1.5,
            uncertainty: 0.3, adjustments: [])))
      chart.features.append(
        Feature(
          id: "span", kind: "opening", paths: [[Point(8.927, 44.402), Point(8.927, 44.405)]],
          parts: [0],
          clearance: ClearanceRecord(
            kind: .overhead, id: "span", revision: "1", reference: "MHW", metres: 3.6,
            uncertainty: 0, adjustments: [])))
      var review = BoatReview(local.plans[0], proposed: local.boats.first)
      review.edit(.loadedDraft, "0.8")
      review.edit(.keelMargin, "0.4")
      review.edit(.airDraft, "3.2")
      review.edit(.overheadMargin, "0.5")
      review.edit(.gustLimit, "20")
      review.edit(.waveLimit, "1.1")
      local.plans[0].work?.draftBoat = review.boat
      local.openPassage(local.passageID, direction)
      var training = SavedArea(id: outing.area.id, name: outing.area.name, chart: chart)
      training.forecasts = outing.area.forecasts
      area = training
      board = outing.board
      book = local
    }
  }
#endif
