import Foundation

extension FreeTripCoordinator {
  public func helmExercise(hold: Bool) throws -> TripView {
    let date = Date(timeIntervalSince1970: 1_797_552_000)
    let start = Point(8.922, 44.406)
    var chart = Snapshot()
    chart.area = Bounds(Point(8.91, 44.39), Point(8.94, 44.42))
    chart.downloaded = date
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(8.91, 44.408), Point(8.94, 44.408)]])
    ]
    let area = SavedArea(id: UUID(), name: "Training coast", chart: chart)
    _ = send(.navigation(Personal(), [area], WarningBoard()), at: date)
    let pending = send(.start(.precise), at: date)
    func feed(_ point: Point, _ seconds: Double) -> TripView {
      let fix = TripFix(
        point: point, time: date + seconds, error: 3, speedKnots: 8.4, speedAccuracy: 0.2,
        courseTrue: 90, courseAccuracy: 4)
      return send(.fix(pending.ticket, fix), at: date + seconds)
    }
    _ = feed(start, 0)
    guard
      let route = FollowRoute(
        path: [start, Point(8.924, 44.406), Point(8.926, 44.402)], name: "Dársena")?.speed(
          9, zone: "Europe/Rome"),
      let offer = send(.reviewBoat(route), at: date).offer
    else { throw PlotError.invalid }
    _ = send(.acceptFollow(offer.id, [], false), at: date)
    let live = feed(Point(8.9223, 44.406), 5)
    return hold ? send(.navigation(Personal(), [], WarningBoard()), at: live.now) : live
  }
}

extension FreeTripCoordinator {
  public static let detourArea: SavedArea = {
    var chart = Snapshot()
    chart.area = Bounds(Point(8.91, 44.39), Point(8.94, 44.42))
    chart.downloaded = Date(timeIntervalSince1970: 1_797_552_000)
    chart.features = [
      Feature(id: "shore", kind: "coastline", paths: [[Point(8.91, 44.408), Point(8.94, 44.408)]])
    ]
    return SavedArea(id: UUID(), name: "Training coast", chart: chart)
  }()

  public func detourExercise(home: Bool) throws -> TripView {
    let date = Date(timeIntervalSince1970: 1_797_552_000)
    let points = [
      Point(8.921, 44.406), Point(8.925, 44.406), Point(8.925, 44.4046),
      Point(8.921, 44.4046),
    ]
    var book = Personal()
    try book.start("Dársena", points: home ? Array(points.reversed()) : points)
    if home { try book.addReturn(reverse: true) }
    let board = WarningBoard().forDetour(at: date)
    let areas = [Self.detourArea]
    for direction in home ? [Course.out, .home] : [.out] {
      book.openPassage(book.passageID, direction)
      let check = try PassageResult(book, areas: areas, board: board)
      try book.approve(check, current: check)
    }
    guard
      let route = FollowRoute(book.plans[0], direction: home ? .home : .out)?.speed(
        9, zone: "Europe/Rome")
    else { throw PlotError.invalid }
    _ = send(.navigation(book, areas, board), at: date)
    let pending = send(.follow(route, .precise), at: date)
    func feed(_ point: Point, _ seconds: Double) -> TripView {
      let fix = TripFix(
        point: point, time: date + seconds, error: 3, speedKnots: 8.4,
        speedAccuracy: 0.2, courseTrue: 90, courseAccuracy: 4)
      return send(.fix(pending.ticket, fix), at: fix.time)
    }
    let start = feed(points[0], 0)
    if let offer = start.offer { _ = send(.acceptFollow(offer.id, [], false), at: date) }
    _ = feed(Point(8.922, 44.4049), 5)
    return feed(Point(8.9228, 44.4049), 15)
  }
}

extension FreeTripCoordinator {
  public static func alarmBoard(home: Bool) -> WarningBoard {
    let now = Date(timeIntervalSince1970: 1_797_552_000) + (home ? 15 : 5)
    let area = detourArea
    guard let bounds = area.chart.area else { return WarningBoard() }
    var log = WarningLog()
    func add(_ title: String, _ kind: NoticeKind, _ shapes: [NoticeShape]) {
      let notice = Notice(
        authority: "Exercise", series: "Porto Antico", identifier: title,
        issued: now - 60, start: now - 45, end: now + 3600, kind: kind, title: title,
        wording: kind == .closure ? "Do not enter the dredging zone." : title,
        scope: "Training water", credit: "Simulated · Training only", shapes: shapes)
      log.apply(
        Bulletin(notices: [notice], issued: notice.issued, until: now + 3600),
        family: notice.family, area: area.id, bounds: bounds, at: now)
    }
    add(
      "Drifting net", .navigation, [.point(home ? Point(8.9228, 44.4049) : Point(8.9223, 44.406))])
    add(
      "Dredging · Entry closed", .closure,
      [.line([Point(8.9234, 44.4058), Point(8.9234, 44.4063)])])
    add("Severe squall", .marine, [.line([Point(8.9237, 44.4053), Point(8.926, 44.4053)])])
    add("Coastal wind", .regional, [])
    return log.board([area.id: bounds], windows: [:], now: now)
  }

  public func alarmExercise(home: Bool) throws -> TripView {
    let initial = try home ? detourExercise(home: true) : helmExercise(hold: false)
    let board = Self.alarmBoard(home: home)
    return send(.navigation(Personal(), [Self.detourArea], board), at: initial.now)
  }
}
