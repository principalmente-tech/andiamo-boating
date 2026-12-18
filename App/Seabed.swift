import Coast
import SwiftUI

extension DepthBand {
  fileprivate func shade(_ colors: ChartColors) -> Color {
    switch self {
    case .shelf: Color(colors.track).opacity(0.22)
    case .slope: Color(colors.track).opacity(0.48)
    case .deep: Color(colors.track).opacity(0.73)
    case .basin: Color(colors.track)
    }
  }
}

func drawSeabed(
  _ context: inout GraphicsContext, layers: [SeabedLayer], projection p: ChartProjection,
  colors: ChartColors
) {
  let screen = CGRect(x: 0, y: 0, width: p.width, height: p.height)
  func rect(_ box: Bounds) -> CGRect {
    let a = Point(box.west, box.north)
    let b = Point(box.east, box.south)
    return CGRect(x: p.x(a), y: p.y(a), width: p.x(b) - p.x(a), height: p.y(b) - p.y(a))
  }
  for layer in layers.reversed() {
    let box = rect(layer.bounds)
    guard screen.intersects(box) else { continue }
    var panel = context
    panel.clip(to: Path(box))
    for tile in layer.tiles where screen.intersects(rect(tile.bounds)) {
      panel.fill(Path(rect(tile.bounds)), with: .color(Color(colors.water)))
      var shades = [DepthBand: Path]()
      tile.bands { bandBox, band in shades[band, default: Path()].addRect(rect(bandBox)) }
      for (band, path) in shades {
        panel.fill(path, with: .color(band.shade(colors)), style: FillStyle(antialiased: false))
      }
    }
    context.stroke(Path(box), with: .color(Color(colors.ink)), lineWidth: 2)
  }
  let reticle = Path(
    ellipseIn: CGRect(x: screen.midX - 10, y: screen.midY - 10, width: 20, height: 20))
  context.stroke(reticle, with: .color(Color(colors.water)), lineWidth: 7)
  context.stroke(reticle, with: .color(Color(colors.ink)), lineWidth: 3)
}

struct SeabedSheet: View {
  let model: ChartModel
  let projection: ChartProjection
  let colors: ChartColors

  var body: some View {
    let center = projection.center
    let tile = model.areas.lazy.compactMap { model.gridLayers[$0.id]?.tile(at: center) }.first
    VStack(alignment: .leading, spacing: 8) {
      Text("Seabed overview").font(.system(.title3, design: .rounded).weight(.semibold))
      Text("For context only · 1/16 arc minute").bold()
      if let tile, let depth = tile.depth(at: center) {
        Text(
          "Cell mean · about \(depth.formatted(.number.precision(.fractionLength(0)))) m below LAT"
        ).font(.title2.monospacedDigit())
        Text("Downloaded " + tile.retrieved.chartTime).font(.subheadline)
      } else {
        Text(tile == nil ? "No grid saved here" : "No depth in this cell").bold()
      }
      Text(center.coordinates).monospacedDigit()
      Text(
        "Tap a cell or move the crosshair. LAT means lowest astronomical tide. Blank cells include land and gaps."
      )
      ForEach(DepthBand.allCases, id: \.self) { band in
        HStack {
          Rectangle().fill(band.shade(colors)).background(Color(colors.water)).frame(
            width: 48, height: 24
          ).overlay(Rectangle().stroke(Color(colors.ink)))
          Text(band.rawValue)
        }
      }
      ForEach(model.areas) { area in
        if let layer = model.gridLayers[area.id] {
          Button(area.name + " · " + layer.message) {
            model.pan(layer.bounds.center)
            model.zoom(projection.fit(layer.bounds))
          }
        }
      }
      Text("Add or retry the grid in Saved areas.")
      Text(SeabedLayer.credit).font(.footnote)
      Link(
        "EMODnet Bathymetry Consortium · DTM 2022 · cropped and shaded",
        destination: URL(string: "https://doi.org/10.12770/ff3aff8a-cff1-44a3-a2c8-1910bf109f85")!)
      Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
    }
  }
}
