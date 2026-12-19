#if DEBUG
  import Foundation

  /// A small training headland with equal moving times on both sides of the gate.
  public struct DepartureExercise: Sendable {
    public let book: Personal
    public let area: SavedArea
    public let board: WarningBoard

    public init(
      minute: Int, diverging: Bool = false, fuel: Bool = false, additional: [Feature] = []
    ) throws {
      let start = Date(timeIntervalSince1970: 1_783_674_000)
      let gate = Point(8.925, 44.4036)
      let from = Point(8.919, gate.lat)
      let to = Point(8.931, gate.lat)
      var chart = Snapshot()
      chart.center = gate
      chart.span = 0.016
      chart.area = Bounds(Point(8.914, 44.401), Point(8.934, 44.414))
      chart.downloaded = start - 7200
      chart.revisions = ["Training"]
      let cape = [
        Point(8.914, 44.408), Point(8.922, 44.408), Point(8.923, 44.405), Point(8.925, 44.404),
        Point(8.927, 44.405), Point(8.928, 44.408), Point(8.934, 44.408),
      ]
      chart.features = [
        Feature(id: "shore", kind: "coastline", paths: [cape]),
        Feature(
          id: "land", kind: "land",
          paths: [cape + [Point(8.934, 44.414), Point(8.914, 44.414), cape[0]]]),
        Feature(id: "light", kind: "light", name: "Fanale", paths: [[cape[3]]]),
      ]
      if fuel {
        for n in 0..<12 {
          chart.features.append(
            Feature(
              id: "light-\(n)", kind: "light", name: "Molo \(n + 1)",
              paths: [[Point(8.919 + Double(n) * 0.001, 44.405 + Double(n % 3) * 0.0005)]]))
        }
      }
      chart.features += additional
      var training = SavedArea(id: UUID(), name: "Training", chart: chart)
      training.forecasts = [
        (ForecastField.wave, 1.1), (.waveDirection, 90), (.gust, 22), (.current, 1),
        (.currentDirection, 90),
      ].map { field, value in
        ForecastSeries(
          field: field, cell: MeteoBatch.cell(gate), grid: gate, start: start,
          values: (0...12).map { field == .gust && $0 == 2 ? nil : value },
          retrieved: start - 3600, issue: nil, expiry: start + 86400, revision: "Training",
          coarse: false)
      }
      area = training
      var warnings = WarningBoard()
      warnings.now = start - 3600
      let closure = Notice(
        authority: "Training", series: "Exercise", identifier: "1", issued: warnings.now,
        start: start + 22500, end: start + 36000, kind: .closure, title: "Punta",
        wording: "Navigation prohibited.", scope: "Gate", credit: "Exercise", shapes: [.point(gate)]
      )
      warnings.incidents[closure.id] = closure
      board = warnings
      var local = Personal()
      try local.start("Punta · Exercise", points: [from, gate, to])
      try local.addReturn(reverse: true)
      if diverging { try local.change([to, Point(gate.lon, 44.402), from]) }
      // Use the same headland for every viewport and sheet height.
      local.plans[0].work?.landmark = Landmark(gate, home: false)
      local.plans[0].work?.draftTime = TripTiming(
        homeZone: "Europe/Rome", departure: start + Double(minute) * 60,
        knots: Geodesic(from, gate)?.nm, stay: 10800, deadline: start + 32400,
        stopZone: "Europe/Rome", origin: from, stop: to)
      if fuel {
        let boat = BoatProfile(
          label: "Libeccio", speed: local.current?.timing?.knots,
          rate: 24, capacity: 150, engineCount: 2)
        try local.saveBoat(boat)
        try local.saveBoat(BoatProfile(label: "Grecale", beam: 3, speed: 9, rate: 31))
        var copy = TripBoat()
        copy.profile = boat
        copy.fuel = FuelInputs(rate: "24", reserve: "40", price: "2", currency: "EUR")
        local.plans[0].work?.draftBoat = copy
      }
      book = local
    }
  }
#endif

#if DEBUG
  /// Deterministic portrait replay with a saved forecast and an off-screen return.
  public struct RefreshExercise: Sendable {
    public let book: Personal
    public let first, second: SavedArea
    public let board: WarningBoard

    public init() throws {
      let scene = try DepartureExercise(minute: 0)
      func reading(_ speed: Double) -> SavedArea {
        var area = scene.area
        area.forecasts = area.forecasts.map { source in
          guard source.field == .gust else { return source }
          return ForecastSeries(
            field: .gust, cell: source.cell, grid: source.grid, start: source.start,
            values: Array(repeating: speed, count: source.values.count),
            retrieved: source.retrieved + speed - 22, issue: nil,
            expiry: source.expiry, revision: "Exercise", coarse: false)
        }
        return area
      }
      let original = reading(15)
      first = reading(20)
      second = reading(22)
      board = scene.board
      var local = scene.book
      for side in [Course.home, .out] {
        local.openPassage(local.passageID, side)
        let check = try PassageResult(local, areas: [original], board: scene.board)
        try local.approve(check, current: check)
      }
      book = local
    }
  }
#endif
