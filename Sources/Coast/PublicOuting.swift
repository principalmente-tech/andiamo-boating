#if DEBUG
  import Foundation

  /// Synthetic positions only. Both directions must pass the installed chart's ordinary review.
  public struct PublicOuting: Sendable {
    public static let loadPoint = Point(8.922125, 44.406)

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

    /// A second trip must have independent chart pins as well as its own journal.
    public static func repeatJournal(in directory: URL, cold: Bool) throws -> TripJournal {
      let copy = directory.appendingPathComponent("repeat")
      let file = copy.appendingPathComponent("chart.sqlite")
      if !cold {
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let source = try Database(directory)
        try source.execute("VACUUM INTO " + quoted(file.path))
      }
      guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.noOutward }
      return TripJournal(directory: copy)
    }

    public func timedRoute(_ area: SavedArea, board: WarningBoard) throws -> Int {
      let half = 10 / (60 * cos(center.lat * .pi / 180))
      let start = Point(center.lon - half, center.lat)
      let end = Point(center.lon + half, center.lat)
      let clock = ContinuousClock()
      let elapsed = try clock.measure {
        let router = WaterRouter(
          areas: [area], notices: Array(board.incidents.values), now: board.now,
          width: PassageWidth())
        let path = try router.route(start, end)
        guard path.first == start, path.last == end else { throw Failure.noOutward }
      }
      return Int(elapsed.components.seconds) * 1000
        + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    public static func coast(dense: Bool) -> Self {
      dense
        ? Self(center: Point(9.196, 44.265), scale: 0.085, boat: true)
        : Self(center: Point(22.14, 32.972), scale: 0.08, boat: false)
    }

    private var bend: Double { (boat ? 0.66 : -0.66) * scale }

    public func plan(_ area: SavedArea, board: WarningBoard) throws -> Personal {
      let start = Point(center.lon - scale, center.lat + bend)
      let stop = Point(center.lon + scale, center.lat + bend)
      var book = Personal()
      try book.start("Public exercise", points: [start, center, stop])
      try book.addReturn(reverse: false)
      try book.change([stop, Point(center.lon, center.lat - bend / 2), start])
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

    private var approach: Point { Point(center.lon - scale / 2, center.lat + bend / 2) }

    public func outbound(
      _ book: Personal, _ area: SavedArea, _ board: WarningBoard, _ journal: TripJournal,
      free: Bool, pauseAtTurn: Bool = false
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
      var drill = board
      drill.mandatory.append(
        Notice(
          authority: "Exercise", series: "Outing", identifier: "Injected hazard",
          issued: start, start: start, end: start + 30, kind: .navigation, title: "Floating debris",
          wording: "Simulated hazard", scope: "Exercise only", credit: "Injected",
          shapes: [.point(route.path[0])]))
      let alert = trip.send(.navigation(book, [area], drill), at: start)
      guard alert.alarms.contains(where: { $0.id == "Injected hazard" && $0.contact }) else {
        throw Failure.noOutward
      }
      _ = trip.send(.tick, at: start + 35)
      _ = trip.send(.navigation(book, [], board), at: start + 36)
      guard fix(approach, start + 1000).active?.last.point == approach else {
        throw Failure.noOutward
      }
      _ = trip.send(.navigation(book, [area], board), at: start + 1001)
      for i in 1...3 { _ = fix(approach, start + 1001 + Double(i)) }
      if pauseAtTurn {
        guard let active = fix(approach, start + 1005).active, active.guidance != nil else {
          throw Failure.noOutward
        }
        return active.id
      }
      _ = fix(center, start + 1800)
      _ = fix(stop, start + 7200)
      let arrived = trip.send(.confirmArrival, at: start + 7200)
      guard let active = arrived.active, active.openStop != nil else { throw Failure.noArrival }
      return active.id
    }

    public func home(
      _ book: Personal, _ area: SavedArea, _ board: WarningBoard, _ journal: TripJournal,
      divert: Bool = false
    ) throws -> FreeTrip {
      guard let plan = book.current, let route = FollowRoute(plan, direction: .out),
        let start = plan.timing?.departure, let stop = route.path.last
      else { throw Failure.noReturn }
      var now = start + (divert ? 1050 : 18000)
      let trip = FreeTripCoordinator(storage: journal)
      let cold = trip.send(.foreground(.precise), at: now)
      _ = trip.send(.navigation(book, [area], board), at: now)
      let fix = TripFix(point: divert ? approach : stop, time: now, error: 3)
      let ready = trip.send(.fix(cold.ticket, fix), at: now)
      guard ready.canResume else { throw Failure.noResume }
      let resumed = trip.send(.resume(.precise), at: now)
      var back = route.back
      if divert {
        var recovered = resumed
        for _ in 1...3 {
          now += 1
          recovered = trip.send(
            .fix(resumed.ticket, TripFix(point: approach, time: now, error: 3)), at: now)
        }
        if recovered.turnQuestion { recovered = trip.send(.retainLeg, at: now) }
        guard let original = recovered.active, let anchor = DetourAnchor(original),
          let section = original.guidance
        else { throw Failure.noResume }
        let alternative = Point(center.lon, center.lat - bend * 1.5)
        let setup = DetourDestination(
          route: section.route, recordedHome: original.home.point, start: approach, now: now)
        let link = StopLink(
          id: "exercise", label: "Alternate", place: alternative, water: alternative)
        let candidate = try setup.route(link, areas: [area], board: board.forDetour(at: now))
        guard let change = setup.proposal(candidate), change.back.last == original.home.point,
          trip.send(.detour(anchor, change), at: now).offer != nil,
          trip.send(.cancelFollow, at: now).active?.guidance?.route.path == section.route.path,
          let offer = trip.send(.detour(anchor, change), at: now).offer,
          trip.send(.acceptFollow(offer.id, [], false), at: now).active?.guidance?.route.path
            == change.path
        else { throw Failure.noReview }
        back = change.back
        for point in change.path.dropFirst() {
          now += 900
          _ = trip.send(.fix(resumed.ticket, TripFix(point: point, time: now, error: 3)), at: now)
        }
        guard trip.send(.confirmArrival, at: now).active?.openStop != nil else {
          throw Failure.noArrival
        }
        now += 10800
        _ = trip.send(
          .fix(resumed.ticket, TripFix(point: alternative, time: now, error: 3)), at: now)
      }
      guard let review = trip.send(.reviewHome, at: now).homeReview else { throw Failure.noReview }
      let returning = trip.send(.followHome(review.id, []), at: now)
      guard returning.active?.openStop == nil else { throw Failure.noDeparture }
      for (index, point) in back.dropFirst().enumerated() {
        let time = now + Double(index + 1) * 900
        _ = trip.send(.fix(resumed.ticket, TripFix(point: point, time: time, error: 3)), at: time)
      }
      now += Double(max(0, back.count - 3)) * 900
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
