import Coast
import SwiftUI

struct BoatChooser: View {
  @Bindable var model: ChartModel
  let colors: ChartColors
  let boat: TripBoat
  let speed: String
  let width: PassageWidth
  @Binding var rate: String
  let apply: (TripBoat, String, PassageWidth) -> Void
  var initiallyOpen = false
  var temporary = false
  @State private var opened = false
  @State private var choosing = false
  @State private var editingRate = false
  @State private var review: BoatReview?

  private var saved: BoatProfile? {
    model.personal.boats.first { $0.id == boat.profile?.id }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let profile = boat.profile {
        Label(profile.displayName, systemImage: "sailboat").font(.headline)
        if saved == nil {
          Text("Boat removed from library").bold()
        } else if profile != saved {
          Button("Review boat update") { propose(saved) }
        }
      }
      Button("Edit passage limits") { propose(boat.profile) }
      Button("Choose boat") {
        review = nil
        choosing = true
      }.accessibilityIdentifier("choose-boat")
      if let note = boat.speedNotice(speed) {
        Label(note, systemImage: "speedometer")
          .accessibilityLabel(
            note.replacingOccurrences(of: " kn", with: " knots")
              .replacingOccurrences(of: "L/h", with: "litres per hour"))
        if !editingRate { Button("Edit trip rate") { editingRate = true } }
      }
      if editingRate {
        FuelRate(rate: $rate, colors: colors)
        Button("Done editing rate") { editingRate = false }
      }
    }
    .monospacedDigit()
    .onAppear {
      if initiallyOpen && !opened { choosing = true }
      opened = true
    }
    .helmSheet(model.recording, isPresented: $choosing) {
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if let review {
            BoatChanges(
              review: Binding(get: { self.review ?? review }, set: { self.review = $0 }),
              colors: colors,
              apply: { updated in
                guard let width = updated.width else { return }
                choosing = false
                editingRate = false
                apply(updated.boat, updated.speed, width)
              })
            Button("Back to boats") { self.review = nil }
          } else {
            Text("Choose boat").font(.title2.bold())
            if let profile = boat.profile {
              Text("Passage copy · " + profile.displayName)
              Button("Remove boat from passage") { propose(nil) }
            }
            if model.personal.boats.isEmpty {
              Text("No saved boats. Add one below or keep using trip entries.")
            }
            ForEach(model.personal.boats) { item in
              Button {
                propose(item)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(item.displayName)
                  if model.personal.boats.contains(where: {
                    $0.id != item.id && $0.displayName == item.displayName
                  }) {
                    Text("Boat " + item.id.uuidString.prefix(8)).font(.subheadline)
                  }
                  if item.id == boat.profile?.id {
                    Text(item == boat.profile ? "Review current boat" : "Review boat update")
                  }
                }
              }
            }
            if !temporary { BoatLibrary(model: model, colors: colors) }
          }
          Button("Cancel") { choosing = false }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
      }
      .id(review != nil)
      .disabled(model.savingReview)
      .interactiveDismissDisabled(model.savingReview)
      .scrollDismissesKeyboard(.interactively)
      .foregroundStyle(Color(colors.ink))
      .presentationBackground(Color(colors.land))
      .presentationDetents([.fraction(0.65)])
      .buttonStyle(InstrumentButton(colors: colors))
      .monospacedDigit()
    }
  }

  private func propose(_ profile: BoatProfile?) {
    review = BoatReview(boat: boat, speed: speed, width: width, proposed: profile)
    choosing = true
  }
}

struct PassageBoatEditor: View {
  let model: ChartModel
  let trip: Voyage
  let colors: ChartColors
  @State private var proposal: BoatReview?

  var body: some View {
    let current = PassageVersion(trip).boat.profile
    if let current, !model.personal.boats.contains(where: { $0.id == current.id }) {
      Label(current.displayName + " · Boat removed from library", systemImage: "sailboat")
    }
    Button {
      proposal = BoatReview(trip, proposed: current)
    } label: {
      Label("Draft, margins and weather limits", systemImage: "water.waves")
    }
    .helmSheet(
      model.recording,
      isPresented: Binding(
        get: { proposal != nil }, set: { if !$0 { proposal = nil } })
    ) {
      if let proposal {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            Button("Cancel") { self.proposal = nil }
            if !model.personal.boats.isEmpty || current != nil {
              DisclosureGroup("Change boat") {
                ForEach(model.personal.boats) { saved in
                  Button(saved.displayName + " · " + String(saved.id.uuidString.prefix(8))) {
                    self.proposal = BoatReview(trip, proposed: saved)
                  }
                }
                if current != nil {
                  Button("Remove boat from passage") {
                    self.proposal = BoatReview(trip, proposed: nil)
                  }
                }
              }.frame(minHeight: 44)
            }
            BoatChanges(
              review: Binding(get: { self.proposal ?? proposal }, set: { self.proposal = $0 }),
              colors: colors, applyingToDraft: true
            ) { updated in
              model.updateBook { try $0.applyBoat(updated) }
              self.proposal = nil
              UIAccessibility.post(
                notification: .announcement,
                argument: model.plotMessage ?? "Boat settings applied to draft")
            }.id(proposal.boat.profile?.id)
            Button("Cancel changes") { self.proposal = nil }
          }
          .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .disabled(model.savingReview)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color(colors.ink))
        .presentationBackground(Color(colors.land))
        .presentationDetents([.fraction(0.65)])
        .buttonStyle(InstrumentButton(colors: colors))
        .monospacedDigit()
      }
    }
  }
}

private struct BoatChanges: View {
  @Binding var review: BoatReview
  let colors: ChartColors
  var applyingToDraft = false
  let apply: (BoatReview) -> Void
  @AccessibilityFocusState private var heading: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(
        review.boat.profile?.displayName
          ?? (review.original.profile == nil ? "Passage entries" : "Remove passage copy")
      )
      .font(.title2.bold()).accessibilityAddTraits(.isHeader)
      .accessibilityFocused($heading).onAppear { heading = true }
      if let old = review.original.profile {
        Text("Current boat · " + old.displayName)
      }
      Text("Outward and return · Your library stays unchanged.")
      ForEach(TripBoatField.allCases, id: \.self) { field in
        if field == .airDraft {
          Label("Above water", systemImage: "arrow.up").font(.title3.bold())
        } else if field == .loadedDraft {
          Label("Below water", systemImage: "water.waves").font(.title3.bold())
        } else if field == .windLimit {
          Label("Personal weather limits", systemImage: "wind").font(.title3.bold())
        } else if field == .speed {
          Label("Passage and fuel", systemImage: "speedometer").font(.title3.bold())
        } else {
          Divider()
        }
        choice(field)
      }
      if let extra = review.originalWidth.extra {
        Text("Extra room unchanged · " + String(extra) + " m per side")
          .accessibilityLabel("Extra room unchanged, " + String(extra) + " metres per side")
      }
      if let note = review.boat.speedNotice(review.speed) {
        Text(note).bold().accessibilityLabel(
          note.replacingOccurrences(of: " kn", with: " knots")
            .replacingOccurrences(of: "L/h", with: "litres per hour"))
      }
      Divider()
      Text("Trip entries").font(.headline)
      FuelOptions(inputs: $review.boat.fuel, colors: colors)
      Button(applyingToDraft ? "Apply to draft" : "Apply to comparison") { apply(review) }
        .buttonStyle(InstrumentButton(colors: colors, critical: true))
        .disabled(!review.valid)
        .accessibilityIdentifier("apply-boat")
    }
  }

  @ViewBuilder private func choice(_ field: TripBoatField) -> some View {
    let empty: String =
      switch field {
      case .windLimit, .gustLimit, .waveLimit: "No limit set"
      case .keelMargin, .overheadMargin: "No margin set"
      default: "Unknown"
      }
    let old = review.current(field)
    let proposed = review.supplied(field)
    let source = review.original.inherited(field) ? "Boat" : "Trip"
    let inherited = review.boat.inherited(field)
    Text(field.title).font(.headline).accessibilityAddTraits(.isHeader)
    Text(old.isEmpty ? "Current · " + empty : "Current · \(source) · \(old) \(field.unit)")
      .accessibilityLabel(
        old.isEmpty ? "Current, " + empty : "Current \(source) \(old) \(field.spokenUnit)")
    if !proposed.isEmpty {
      Button {
        review.restore(field)
      } label: {
        Label(
          "Use boat · \(proposed) \(field.unit)",
          systemImage: inherited ? "checkmark.circle.fill" : "circle")
      }
      .accessibilityLabel("Use boat \(field.title) \(proposed) \(field.spokenUnit)")
      .accessibilityAddTraits(inherited ? .isSelected : [])
    } else if review.boat.profile != nil {
      Text("No boat value")
    }
    if !old.isEmpty {
      let kept = !inherited && old == review.value(field)
      Button {
        review.keep(field)
      } label: {
        Label("Keep as trip entry", systemImage: kept ? "checkmark.circle.fill" : "circle")
      }
      .accessibilityLabel("Keep \(field.title) as trip entry, \(old) \(field.spokenUnit)")
      .accessibilityAddTraits(kept ? .isSelected : [])
    }
    let origin = inherited ? "Boat" : "Trip"
    Text("Proposed · \(origin) (\(field.unit))")
    TextField(
      empty,
      text: Binding(
        get: { review.value(field) }, set: { review.edit(field, $0) })
    )
    .accessibilityLabel("Proposed \(field.title), \(origin), \(field.spokenUnit)")
    .keyboardType(.decimalPad)
    .padding(.horizontal, 8)
    .frame(minHeight: 44)
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(colors.ink)))
    if !review.value(field).isEmpty {
      Button("Clear " + field.title.lowercased()) { review.edit(field, "") }
    }
    if !review.valid(field) || (field == .beam && review.width == nil) {
      Text(
        field.allowsZero
          ? "Enter zero or more in \(field.spokenUnit) or clear the field."
          : "Enter a positive value in \(field.spokenUnit) or clear the field."
      )
      .foregroundStyle(Color(colors.danger))
    }
  }
}
