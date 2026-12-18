#if DEBUG
  import Foundation

  /// Synthetic positions only. Both directions must pass the installed chart's ordinary review.
  public struct PublicOuting: Sendable {
    enum Failure: Error {
      case noOutward, prematureStart, noArrival, noReturn, noResume, noReview, noDeparture,
        incompleteHistory
    }
    let center: Point
    let scale: Double
    let boat: Bool
    public init(center: Point, scale: Double, boat: Bool) {
      self.center = center
      self.scale = scale
      self.boat = boat
    }

    public func plan(_ area: SavedArea, board: WarningBoard) throws -> Personal {
      let start = Point(center.lon - scale, center.lat)
      let stop = Point(center.lon + scale, center.lat)
      var book = Personal()
      try book.start("Public exercise", points: [start, center, stop])
      try book.addReturn(reverse: false)
      try book.change([stop, Point(center.lon, center.lat - scale / 2), start])
      book.plans[0].work?.draftTime = TripTiming(
        homeZone: "UTC", departure: board.now, knots: 9, stay: 10800,
        deadline: board.now + 32400, stopZone: "UTC", origin: start, stop: stop)
      if boat {
        let profile = BoatProfile(label: "Exercise", speed: 9, rate: 24)
        try book.saveBoat(profile)
        var copy = TripBoat()
        copy.profile = profile
        book.plans[0].work?.draftBoat = copy
      }
      for direction in [Course.home, .out] {
        book.openPassage(book.passageID, direction)
        let result = try PassageResult(book, areas: [area], board: board)
        try book.approve(result, current: result)
      }
      return book
    }

    public func outbound(
      _ book: Personal, _ area: SavedArea, _ board: WarningBoard, _ journal: TripJournal, free: Bool
    ) throws -> UUID {
      guard let plan = book.current, let route = FollowRoute(plan, direction: .out),
        let start = plan.timing?.departure, let stop = route.path.last
      else { throw Failure.noOutward }
      let trip = FreeTripCoordinator(storage: journal)
      _ = trip.send(.navigation(book, [area], board), at: start)
      let first = trip.send(free ? .start(.precise) : .follow(route, .precise), at: start)
      guard first.active == nil else { throw Failure.prematureStart }
      func fix(_ point: Point, _ t: Date) -> TripView {
        trip.send(.fix(first.ticket, TripFix(point: point, time: t, error: 3)), at: t)
      }
      let located = fix(route.path[0], start)
      let proposal = free ? trip.send(.follow(route, .precise), at: start) : located
      if let offer = proposal.offer {
        _ = trip.send(.acceptFollow(offer.id, [], false), at: start)
      }
      _ = trip.send(.tick, at: start + 35)
      _ = trip.send(.navigation(book, [], board), at: start + 36)
      _ = fix(center, start + 40)
      _ = trip.send(.navigation(book, [area], board), at: start + 41)
      for i in 1...3 { _ = fix(center, start + 41 + Double(i)) }
      _ = fix(stop, start + 7200)
      let arrived = trip.send(.confirmArrival, at: start + 7200)
      guard let active = arrived.active, active.openStop != nil else { throw Failure.noArrival }
      return active.id
    }

    public func home(
      _ book: Personal, _ area: SavedArea, _ board: WarningBoard, _ journal: TripJournal
    ) throws -> FreeTrip {
      guard let plan = book.current, let route = FollowRoute(plan, direction: .out),
        let start = plan.timing?.departure, let stop = route.path.last
      else { throw Failure.noReturn }
      let now = start + 18000
      let trip = FreeTripCoordinator(storage: journal)
      let cold = trip.send(.foreground(.precise), at: now)
      _ = trip.send(.navigation(book, [area], board), at: now)
      let fix = TripFix(point: stop, time: now, error: 3)
      let ready = trip.send(.fix(cold.ticket, fix), at: now)
      guard ready.canResume else { throw Failure.noResume }
      let resumed = trip.send(.resume(.precise), at: now)
      guard let review = trip.send(.reviewHome, at: now).homeReview else { throw Failure.noReview }
      let returning = trip.send(.followHome(review.id, []), at: now)
      guard returning.active?.openStop == nil else { throw Failure.noDeparture }
      for (index, point) in route.back.dropFirst().enumerated() {
        let time = now + Double(index + 1) * 900
        _ = trip.send(.fix(resumed.ticket, TripFix(point: point, time: time, error: 3)), at: time)
      }
      _ = trip.send(.proposeFinish, at: now + 1801)
      _ = trip.send(.confirm, at: now + 1802)
      let reopened = FreeTripCoordinator(storage: journal).send(.tick, at: now + 1803)
      guard reopened.history.count == 1, let saved = reopened.history.first,
        saved.id == cold.active?.id, saved.sections.count >= 2, saved.last.point == route.path[0]
      else { throw Failure.incompleteHistory }
      return saved
    }
  }
#endif
