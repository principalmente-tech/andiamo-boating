import Foundation
import Testing

@testable import Coast

@Test func clearanceSceneTests() throws {
  for side in Course.allCases {
    let exercise = try ClearanceExercise(side)
    let review = try PassageResult(exercise.book, areas: [exercise.area], board: exercise.board)
    #expect(review.pendingEstimates.count == 2)
    #expect(review.active.canReview)
    for level in StripPosition.allCases {
      let view = ChartProjection(
        center: exercise.area.chart.center, span: 0.016, width: 390,
        height: 844 * level.chartFraction - 108)
      for index in review.pendingEstimates {
        let framed = try #require(review.frame(index, in: view))
        let issue = review.active.issues[index]
        let hit = try #require(review.active.estimate(at: issue.start, in: framed))
        #expect(review.active.issues[hit].shortfall)
        let encounter = try #require(review.active.conflicts.first { $0.limiting == index })
        for part in encounter.indices {
          #expect(framed.viewport.contains(review.active.issues[part].start))
          #expect(framed.viewport.contains(review.active.issues[part].end))
        }
      }
    }
  }
}
