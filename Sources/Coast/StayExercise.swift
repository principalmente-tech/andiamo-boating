#if DEBUG
  import Foundation

  public struct StayExercise: Sendable {
    public let name: String
    public let book: Personal
    public let area: SavedArea
    public let board: WarningBoard
    public init(_ name: String) throws {
      self.name = name
      let scene = try DepartureExercise(minute: 0, fuel: true)
      var local = scene.book
      let initial = WarningBoard().advanced(to: scene.board.now)
      for side in [Course.home, .out] {
        local.openPassage(local.passageID, side)
        let result = try PassageResult(local, areas: [scene.area], board: initial)
        try local.approve(result, current: result)
      }
      book = local
      area = scene.area
      var board = name == "stay-block" ? scene.board : initial
      if name == "stay-review", let point = local.current?.outbound.last {
        let notice = Notice(
          authority: "Training", series: "Exercise", identifier: "net", issued: board.now,
          start: board.now, end: board.now + 86400, kind: .navigation, title: "Drifting net",
          wording: "Exercise", scope: "Bay", credit: "Training", shapes: [.point(point)])
        board.incidents[notice.id] = notice
      }
      self.board = board
    }
    public func play(_ coordinator: FreeTripCoordinator) throws -> TripView {
      guard let plan = book.current, let start = plan.timing?.departure,
        let route = FollowRoute(plan, direction: .out), let bay = route.path.last
      else { throw PlotError.invalid }
      _ = coordinator.send(.navigation(book, [area], WarningBoard()), at: start)
      let pending = coordinator.send(.follow(route, .precise), at: start)
      func fix(_ point: Point, _ t: Date) -> TripView {
        coordinator.send(.fix(pending.ticket, TripFix(point: point, time: t, error: 3)), at: t)
      }
      let first = fix(route.path[0], start)
      if let offer = first.offer {
        _ = coordinator.send(.acceptFollow(offer.id, [], false), at: start)
      }
      _ = fix(bay, start + 7200)
      _ = coordinator.send(.confirmArrival, at: start + 7200)
      let now = start + 18000
      _ = fix(bay, now)
      let stayed = coordinator.send(.navigation(book, [area], board), at: now)
      guard name == "stay-review" || name == "stay-final" else { return stayed }
      let review = coordinator.send(.reviewHome, at: now)
      guard name == "stay-final", let offer = review.homeReview else { return review }
      _ = coordinator.send(.followHome(offer.id, []), at: now)
      let gate = route.back[1]
      _ = fix(Point(gate.lon + 0.002, gate.lat), now + 8)
      for (i, offset) in [0.0005, 0.0001, -0.0002, -0.0005, -0.0008].enumerated() {
        _ = fix(Point(gate.lon + offset, gate.lat), now + Double(i) + 12)
      }
      return fix(Point(gate.lon - 0.0055, gate.lat), now + 24)
    }
  }
#endif
