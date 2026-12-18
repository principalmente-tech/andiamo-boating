import Testing

@testable import Coast

@Test func snapping() {
  let p = Point(179.94, 3)
  let q = Point(-179.96, 3.1)
  #expect(Bounds(p, q) == Bounds(q, p))
  #expect(Bounds(p, q).cells.count == 2)
  #expect(Bounds(p, p).cells.isEmpty)
  #expect(!Bounds.basin.contains(Point(-7.01, 35)))
  #expect(Overview.features.contains { $0.kind == "port" })
}
