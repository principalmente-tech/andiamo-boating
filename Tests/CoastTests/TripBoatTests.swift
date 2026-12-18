import Foundation
import Testing

@testable import Coast

@Test func boatReviewSwitchAndRemove() throws {
  let old = BoatProfile(beam: 4, speed: 9, rate: 24, engineCount: 2)
  let next = BoatProfile(beam: 6, speed: 12)
  var trip = TripBoat()
  trip.fuel = FuelInputs(rate: "17", reserve: "40", price: "2", currency: "EUR")
  let width = try PassageWidth(beam: nil, extra: 1.5)
  let first = BoatReview(boat: trip, speed: "8", width: width, proposed: old)
  #expect(first.boat.profile == old)
  #expect(first.boat.inheritedSpeed && first.boat.inheritedBeam && first.boat.inheritedRate)
  #expect(first.width?.beam == 4 && first.width?.extra == 1.5)
  #expect(FuelInputs.number(first.speed) == 9)
  #expect(FuelInputs.number(first.boat.fuel.rate) == 24)
  var change = BoatReview(
    boat: first.boat, speed: first.speed, width: try #require(first.width), proposed: next)
  #expect(change.width?.beam == 6 && change.width?.extra == 1.5)
  #expect(change.boat.fuel.rate.isEmpty)
  #expect(FuelInputs.number(change.speed) == 12)
  change.keep(.rate)
  #expect(!change.boat.inheritedRate)
  #expect(change.boat.fuel.rate == first.boat.fuel.rate)
  let remove = BoatReview(
    boat: change.boat, speed: change.speed, width: try #require(change.width), proposed: nil)
  #expect(remove.speed.isEmpty)
  #expect(remove.width == width)
  #expect(remove.boat.profile == nil)
  #expect(remove.boat.fuel == first.boat.fuel)
  #expect(trip.profile == nil && trip.fuel.rate == "17")
}

@Test func boatReviewUpdateManualAndRestore() throws {
  let old = BoatProfile(beam: 4, speed: 9, rate: 24)
  let update = BoatProfile(id: old.id, beam: 5, speed: 12, rate: 31)
  let start = BoatReview(boat: TripBoat(), speed: "", width: PassageWidth(), proposed: old)
  var copy = start.boat
  copy.overrideSpeed()
  copy.overrideBeam()
  var review = BoatReview(boat: copy, speed: "9,0", width: PassageWidth(), proposed: update)
  #expect(review.speed == "9,0" && !review.boat.inheritedSpeed)
  #expect(review.width?.beam == nil && !review.boat.inheritedBeam)
  #expect(FuelInputs.number(review.boat.fuel.rate) == 31)
  #expect(review.boat.speedNotice("9,0") != nil)
  review.restore(.speed)
  #expect(review.boat.speedNotice(review.speed) == nil)
  #expect(review.boat.inheritedSpeed)
  #expect(FuelInputs.number(review.speed) == 12)
  review.edit(.beam, "3,8")
  #expect(review.width?.beam == 3.8 && !review.boat.inheritedBeam)
  review.edit(.beam, "0")
  #expect(review.width == nil)
  review.edit(.rate, "31")
  #expect(!review.boat.inheritedRate && review.boat.speedNotice("9") == nil)
  let saved = try JSONEncoder().encode(review.boat)
  #expect(try JSONDecoder().decode(TripBoat.self, from: saved) == review.boat)
}

@Test func boatReviewPartialAndDeleted() throws {
  var trip = TripBoat()
  trip.fuel = FuelInputs(rate: "24,5")
  let partial = BoatProfile(speed: 9)
  let width = try PassageWidth(beam: 3, extra: nil)
  let first = BoatReview(boat: trip, speed: "", width: width, proposed: partial)
  #expect(first.boat.fuel == trip.fuel && !first.boat.inheritedRate)
  #expect(first.width == width && !first.boat.inheritedBeam)
  var book = Personal()
  try book.saveBoat(partial)
  let revised = BoatProfile(id: partial.id, beam: 6, speed: 12, rate: 40)
  try book.saveBoat(revised)
  let update = BoatReview(
    boat: first.boat, speed: first.speed, width: width, proposed: book.boats.first)
  #expect(update.boat.fuel.rate == "24,5")
  #expect(update.width == width)
  #expect(FuelInputs.number(update.speed) == 12 && update.boat.inheritedSpeed)
  book.deleteBoat(revised.id)
  #expect(first.boat.profile == partial && update.boat.profile == revised)
  let switched = BoatReview(
    boat: update.boat, speed: update.speed, width: width, proposed: BoatProfile(rate: 40))
  #expect(switched.speed.isEmpty && switched.width == width)
  #expect(switched.boat.inheritedRate && FuelInputs.number(switched.boat.fuel.rate) == 40)
}
