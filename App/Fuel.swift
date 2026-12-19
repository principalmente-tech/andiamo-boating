import Coast
import SwiftUI

private struct FuelField: View {
  let label: String
  let spoken: String
  @Binding var text: String
  let error: String?
  let colors: ChartColors
  var currency = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.subheadline).accessibilityHidden(true)
      TextField("Optional", text: $text)
        .textInputAutocapitalization(currency ? .characters : .never)
        .autocorrectionDisabled()
        .keyboardType(currency ? .asciiCapable : .decimalPad)
        .textFieldStyle(.plain)
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .background(Color(colors.water))
        .overlay { Rectangle().strokeBorder(Color(colors.ink)) }
        .accessibilityLabel(spoken)
      if let error { Text(error).foregroundStyle(Color(colors.danger)) }
    }
    .foregroundStyle(Color(colors.ink))
    .monospacedDigit()
  }
}

struct FuelRate: View {
  @Binding var rate: String
  let colors: ChartColors

  var body: some View {
    FuelField(
      label: "Combined fuel rate · All engines (L/h)",
      spoken: "Combined fuel rate for all engines, litres per hour", text: $rate,
      error: rate.isEmpty || FuelInputs(rate: rate).litresPerHour != nil
        ? nil : "Enter a positive combined rate or clear the field.",
      colors: colors)
  }
}

struct FuelOptions: View {
  @Binding var inputs: FuelInputs
  let colors: ChartColors
  @State private var adding = false
  @FocusState private var reserveFocus: Bool
  @AccessibilityFocusState private var readingReserve: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if adding || !inputs.reserve.isEmpty {
        FuelField(
          label: "Personal reserve (L)", spoken: "Personal reserve in litres",
          text: $inputs.reserve,
          error: inputs.reserve.isEmpty || inputs.reserveLitres != nil
            ? nil : "Enter zero or more litres, or clear the reserve.", colors: colors
        )
        .focused($reserveFocus)
        .accessibilityFocused($readingReserve)
        .onAppear {
          if adding {
            reserveFocus = true
            readingReserve = true
          }
        }
        Button("Clear reserve") {
          inputs.reserve = ""
          adding = false
        }
      } else {
        Button("Add reserve") { adding = true }
      }
      FuelField(
        label: "Price per litre", spoken: "Price per litre", text: $inputs.price,
        error: inputs.price.isEmpty || inputs.pricePerLitre != nil
          ? nil : "Enter a price of zero or more, or clear the field.", colors: colors)
      FuelField(
        label: "Currency code (e.g. EUR)", spoken: "Currency code, for example E U R",
        text: $inputs.currency,
        error: inputs.currency.isEmpty || inputs.code != nil
          ? nil : "Enter a valid three-letter currency code.", colors: colors, currency: true)
      if inputs.pricePerLitre != nil && inputs.currency.isEmpty {
        Text("Enter a currency to show running costs.")
      }
    }
    .buttonStyle(InstrumentButton(colors: colors))
  }
}

struct FuelSummary: View {
  let row: DeparturePreview
  @Binding var inputs: FuelInputs
  let colors: ChartColors
  @Binding var expanded: Bool
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let estimate = FuelEstimate(row, inputs: inputs)
    VStack(alignment: .leading, spacing: 8) {
      Button {
        expanded.toggle()
      } label: {
        HStack(spacing: 8) {
          Text(estimate.headline).multilineTextAlignment(.leading)
          Spacer(minLength: 0)
          Image(systemName: expanded ? "chevron.up" : "chevron.down").accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(InstrumentButton(colors: colors))
      .accessibilityLabel(
        "Fuel estimate. " + estimate.headline.replacingOccurrences(of: " L", with: " litres")
      )
      .accessibilityValue(expanded ? "Expanded" : "Collapsed")
      .accessibilityHint(expanded ? "Hide details" : "Show both legs, reserve and price")
      if expanded {
        if let speed = row.timing.knots, inputs.litresPerHour != nil {
          let knots = speed.formatted(.number.precision(.significantDigits(1...6)))
          Text(verbatim: knots + " kn · " + inputs.rate + " L/h for all engines")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(
              knots + " knots, " + inputs.rate + " litres per hour for all engines")
        } else {
          Text("Set speed and combined fuel rate in the departure controls above.")
        }
        Text("Moving time only · Stay and idling excluded").font(.subheadline)
        ForEach(estimate.rows, id: \.title) { line in
          let layout =
            type >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
          layout {
            Text(verbatim: line.title).bold()
            if type < .xxLarge { Spacer(minLength: 0) }
            Text(verbatim: line.reading)
          }
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(line.spoken)
        }
        if let arithmetic = estimate.arithmetic {
          Text(verbatim: arithmetic).font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(arithmetic.replacingOccurrences(of: " L", with: " litres"))
        }
        Text("Cost covers fuel burned only.").font(.subheadline)
        FuelOptions(inputs: $inputs, colors: colors)
      }
    }
    .monospacedDigit()
    .foregroundStyle(Color(colors.ink))
    .background(Color(colors.land))
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
  }
}
