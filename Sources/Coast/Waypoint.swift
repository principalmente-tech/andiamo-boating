import Foundation

extension Point {
  public var minutes: String {
    func axis(_ value: Double, _ positive: String, _ negative: String, _ width: Int) -> String {
      let ticks = Int((abs(value) * 60000).rounded())
      return String(
        format: "%0*d° %02d.%03d′ ", width, ticks / 60000, ticks / 1000 % 60, ticks % 1000)
        + (value.sign == .minus ? negative : positive)
    }
    return axis(lat, "N", "S", 2) + " " + axis(lon, "E", "W", 3)
  }

  public init?(minutes text: String, original: Point? = nil) {
    let fields = text.uppercased().replacingOccurrences(of: "°", with: " ").replacingOccurrences(
      of: "′", with: " "
    ).replacingOccurrences(of: "'", with: " ").split(whereSeparator: { $0.isWhitespace })
    guard fields.count == 6 else { return nil }
    func axis(_ offset: Int, _ positive: String, _ negative: String, _ previous: Double?) -> Double?
    {
      let d = fields[offset]
      let m = fields[offset + 1]
      let sign = fields[offset + 2]
      guard d.utf8.allSatisfy({ (48...57).contains($0) }),
        m.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
        let degrees = Double(d), let fraction = Double(m), fraction < 60,
        sign == positive || sign == negative
      else { return nil }
      if let original, let previous,
        fields[offset...offset + 2].elementsEqual(
          original.minutes.replacingOccurrences(of: "°", with: "").replacingOccurrences(
            of: "′", with: ""
          ).split(separator: " ")[offset...offset + 2])
      {
        return previous
      }
      return (degrees + fraction / 60) * (sign == positive ? 1 : -1)
    }
    guard let lat = axis(0, "N", "S", original?.lat), let lon = axis(3, "E", "W", original?.lon)
    else { return nil }
    self.init(lon, lat)
    guard valid else { return nil }
  }
}

extension Personal {
  public mutating func mark(id: String? = nil, name: String, position: Point) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard position.valid, !name.isEmpty else { throw CoastError.invalid }
    let index = waypoints.firstIndex { $0.id == id }
    let old = index.map { waypoints[$0] }
    let mark = Feature(
      id: id ?? UUID().uuidString, kind: old?.kind ?? "waypoint", name: name, paths: [[position]],
      tags: old?.tags ?? [:])
    if let index { waypoints[index] = mark } else { waypoints.append(mark) }
  }
}
