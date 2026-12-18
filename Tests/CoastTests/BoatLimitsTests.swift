import Foundation
import Testing

@testable import Coast

struct BoatLimitsTests {
  @Test func independentLimitsAndDrafts() throws {
    var edit = BoatEditor()
    edit.fields = [
      .loadedDraft: "0,8", .airDraft: "3.2", .keelMargin: "0", .overheadMargin: "0,5",
      .windLimit: "0", .gustLimit: "22", .waveLimit: "1,5",
    ]
    var profile = try #require(edit.profile)
    #expect(BoatEditor(profile).profile == profile)
    var trip = BoatReview(boat: TripBoat(), speed: "", width: PassageWidth(), proposed: profile)
    #expect(trip.boat.value(.loadedDraft) == 0.8)
    #expect(trip.boat.value(.keelMargin) == 0)
    #expect(trip.boat.value(.windLimit) == 0)
    for field in TripBoatField.allCases {
      for invalid in ["inf", "NaN", "1e400", "1,2.3", "-1"] {
        trip.edit(field, invalid)
        #expect(!trip.valid(field))
      }
      trip.edit(field, "0")
      #expect(
        trip.valid(field)
          == [.keelMargin, .overheadMargin, .windLimit, .gustLimit, .waveLimit].contains(field))
      trip.restore(field)
    }
    trip.edit(.airDraft, "")
    trip.edit(.overheadMargin, "0,3")
    trip.edit(.waveLimit, "")
    profile.airDraft = 4
    profile.overheadMargin = 0.8
    profile.waveLimit = 2
    var same = BoatReview(boat: trip.boat, speed: "", width: PassageWidth(), proposed: profile)
    #expect(same.boat.value(.airDraft) == nil)
    #expect(same.boat.value(.waveLimit) == nil)
    #expect(same.boat.value(.overheadMargin) == 0.3)
    same.restore(.airDraft)
    #expect(same.boat.value(.airDraft) == 4)
    var other = BoatProfile()
    other.waveLimit = 2.5
    let switched = BoatReview(boat: same.boat, speed: "", width: PassageWidth(), proposed: other)
    #expect(switched.boat.value(.airDraft) == nil)
    #expect(switched.boat.value(.waveLimit) == 2.5)
    #expect(switched.boat.value(.overheadMargin) == 0.3)
  }

  @Test func weatherOnlyKeepsExistingOrigins() throws {
    var boat = TripBoat()
    boat.fuel.rate = "28"
    let width = try PassageWidth(beam: 3, extra: 1)
    var review = BoatReview(boat: boat, speed: "8", width: width, proposed: nil)
    #expect(review.boat == boat)
    review.edit(.windLimit, "15")
    boat.copyWeather(from: review.boat)
    #expect(review.boat == boat)
  }

  @Test func sketchBoatUndoAndOffline() throws {
    var book = Personal()
    try book.start("Sketch", points: [Point(10, 40), Point(10.1, 40)])
    try book.addReturn(reverse: true)
    try book.setWidth(PassageWidth(beam: nil, extra: 2))
    var profile = BoatProfile(beam: 3, speed: 8)
    profile.loadedDraft = 1
    try book.saveBoat(profile)
    let trip = try #require(book.current)
    var review = BoatReview(trip, proposed: profile)
    review.edit(.keelMargin, "-1")
    #expect(throws: PlotError.self) { try book.applyBoat(review) }
    review.edit(.keelMargin, "0")
    try book.applyBoat(review)
    #expect(throws: PlotError.self) { try book.applyBoat(review) }
    book.deleteBoat(profile.id)
    var restored = try JSONDecoder().decode(Personal.self, from: JSONEncoder().encode(book))
    let copy = PassageVersion(try #require(restored.current))
    #expect(copy.boat.value(.loadedDraft) == 1)
    #expect(copy.boat.value(.keelMargin) == 0)
    #expect(copy.timing == nil && copy.width.beam == 3 && copy.width.extra == 2)
    restored.undo()
    let undone = PassageVersion(try #require(restored.current))
    #expect(undone.boat == TripBoat() && undone.width == trip.width)
    #expect(undone.back == copy.back && undone.out == copy.out)
  }
}
