import Coast
import SwiftUI

enum Appearance: String, CaseIterable {
  case system = "System"
  case day = "Day"
  case night = "Night"

  var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .day: .light
    case .night: .dark
    }
  }
}

extension Color {
  init(_ rgb: Int) {
    self.init(
      .sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255)
  }
}

struct InstrumentButton: ButtonStyle {
  let colors: ChartColors
  var critical = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    let solid = critical && enabled
    let surface = Color(colors.land)
    let ink = Color(enabled ? colors.track : colors.ink)
    let side: CGFloat = critical ? TripControl.criticalSize : TripControl.normalSize
    configuration.label
      .font(.body.weight(.semibold))
      .padding(.horizontal, 5)
      .frame(minWidth: side + 1, minHeight: side + 1)
      .foregroundStyle(solid ? surface : ink)
      .background(solid ? ink : surface)
      .clipShape(RoundedRectangle(cornerRadius: 9))
      .overlay {
        RoundedRectangle(cornerRadius: 9)
          .strokeBorder(
            ink,
            style: StrokeStyle(
              lineWidth: configuration.isPressed ? 4 : (contrast == .increased ? 2 : 1),
              dash: enabled ? [] : [3, 5]))
      }
      .contentShape(Rectangle())
  }
}

extension Feature {
  var title: String { name ?? kind.replacingOccurrences(of: "_", with: " ").capitalized }

  var facts: [String] {
    [
      ("seamark:light:colour", "Light colour"),
      ("seamark:light:character", "Light character"),
      ("seamark:light:group", "Light group"),
      ("seamark:type", "Mark"),
      ("ref", "Reference"),
      ("material", "Material"),
    ].compactMap { key, label in
      guard let value = tags[key], !value.isEmpty else { return nil }
      return "\(label) · \(value)"
    }
  }
}

extension Point {
  var coordinates: String {
    let y = abs(lat).formatted(.number.precision(.fractionLength(5)))
    let x = abs(lon).formatted(.number.precision(.fractionLength(5)))
    return "\(y)° \(lat >= 0 ? "N" : "S")  \(x)° \(lon >= 0 ? "E" : "W")"
  }
}

// Keep the alert edge in the same accessibility and hit-testing hierarchy as edits.
extension View {
  @ViewBuilder func helmSheet<Content: View>(
    _ recorder: Recording, isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    if recorder.view.canMOB {
      self
      if isPresented.wrappedValue {
        content().frame(height: 400)
      }
    } else {
      sheet(isPresented: isPresented, content: content)
    }
  }

  @ViewBuilder func helmDialog<Actions: View>(
    _ recorder: Recording, _ title: String, isPresented: Binding<Bool>,
    @ViewBuilder actions: @escaping () -> Actions
  ) -> some View {
    if recorder.view.canMOB {
      VStack(alignment: .leading, spacing: 8) {
        self
        if isPresented.wrappedValue {
          Text(title).bold()
          actions()
          Button("Cancel", role: .cancel) { isPresented.wrappedValue = false }
        }
      }.onChange(of: recorder.activation) { isPresented.wrappedValue = false }
    } else {
      confirmationDialog(
        title, isPresented: isPresented, titleVisibility: .visible, actions: actions)
    }
  }

  @ViewBuilder func helmDates(_ active: Bool) -> some View {
    if active { datePickerStyle(.wheel) } else { self }
  }
}
