import Coast
import SwiftUI

struct BoatLibrary: View {
  let model: ChartModel
  let colors: ChartColors
  @State private var expanded = false
  @State private var editor: BoatEditor?
  @State private var deleting = false
  @State private var failure: String?
  @AccessibilityFocusState private var focus: Bool
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let editor {
        if deleting, let original = editor.original {
          Text("Delete \(original.displayName)?")
            .font(.headline).accessibilityFocused($focus).onChange(of: model.recording.activation) {
              deleting = false
            }
          Text("Passages keep their copies of this boat.")
          Button("Confirm deletion") { commit(editor, to: nil) }
            .buttonStyle(InstrumentButton(colors: colors, critical: true))
          Button("Cancel deletion") {
            deleting = false
            failure = nil
          }
        } else {
          form(editor)
        }
        if let failure {
          Label(failure, systemImage: "exclamationmark.triangle")
            .foregroundStyle(Color(colors.danger))
        }
      } else {
        Button {
          expanded.toggle()
        } label: {
          Label(
            expanded ? "Close boats" : "Manage boats · \(model.personal.boats.count)",
            systemImage: expanded ? "chevron.up" : "sailboat")
        }
        if expanded {
          Button("Add boat") { editor = BoatEditor() }
          ForEach(model.personal.boats) { boat in
            let duplicate = model.personal.boats.contains {
              $0.id != boat.id && $0.displayName == boat.displayName
            }
            let title =
              duplicate
              ? boat.displayName + " · " + String(boat.id.uuidString.prefix(8)) : boat.displayName
            Button {
              editor = BoatEditor(boat)
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if boat.speed != nil || boat.rate != nil || boat.beam != nil {
                  Text(specs(boat, spoken: false)).font(.subheadline.monospacedDigit())
                }
              }
            }.accessibilityLabel("Edit \(title). " + specs(boat, spoken: true))
          }
        }
      }
    }
    .buttonStyle(InstrumentButton(colors: colors))
    .foregroundStyle(Color(colors.ink))
    .background(Color(colors.land))
    .onChange(of: editor != nil) { _, editing in focus = editing }
    .onChange(of: deleting) { _, _ in focus = true }
  }

  private func specs(_ boat: BoatProfile, spoken: Bool) -> String {
    [
      boat.speed.map { "\($0)" + (spoken ? " knots" : " kn") },
      boat.rate.map { "\($0)" + (spoken ? " litres per hour, all engines" : " L/h all engines") },
      boat.beam.map { "Beam \($0)" + (spoken ? " metres" : " m") },
    ].compactMap { $0 }.joined(separator: spoken ? ". " : " · ")
  }

  @ViewBuilder private func form(_ edit: BoatEditor) -> some View {
    Text(edit.original?.displayName ?? "New boat")
      .font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityFocused($focus)
    Text("Every field is optional. Saving here leaves all passages unchanged.")
    ForEach(BoatField.allCases, id: \.self) { field in
      if field == .speed {
        Text("For passage planning").font(.headline).accessibilityAddTraits(.isHeader)
      } else if field == .length {
        Text("Hull and tank").font(.headline).accessibilityAddTraits(.isHeader)
      } else if field == .airDraft {
        Label("Above water", systemImage: "arrow.up").font(.headline).accessibilityAddTraits(
          .isHeader)
      } else if field == .loadedDraft {
        Label("Below water", systemImage: "water.waves").font(.headline).accessibilityAddTraits(
          .isHeader)
      } else if field == .windLimit {
        Label("Personal weather limits", systemImage: "wind").font(.headline)
          .accessibilityAddTraits(.isHeader)
      } else if field == .propulsion {
        Text("Engines").font(.headline).accessibilityAddTraits(.isHeader)
        Text("For mixed engines, leave shared details blank.").font(.subheadline)
      }
      Text(field.rawValue).font(.subheadline).accessibilityHidden(true)
      TextField(
        "",
        text: Binding(
          get: { editor?.fields[field] ?? "" }, set: { editor?.fields[field] = $0 })
      )
      .accessibilityLabel(field.spoken)
      .keyboardType(field == .engineCount ? .numberPad : field.numeric ? .decimalPad : .default)
      .monospacedDigit()
      .padding(.horizontal, 8)
      .frame(minHeight: 44)
      .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(colors.ink)))
      if field == .power {
        let layout =
          size.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
          : AnyLayout(HStackLayout(spacing: 8))
        layout {
          ForEach(PowerUnit.allCases, id: \.self) { unit in
            Button {
              editor?.unit = unit
            } label: {
              HStack {
                if edit.unit == unit { Image(systemName: "checkmark") }
                Text(unit.rawValue)
              }
            }
            .accessibilityLabel(unit == .hp ? "Horsepower" : "Kilowatts")
            .accessibilityAddTraits(edit.unit == unit ? .isSelected : [])
          }
        }
      }
      if let error = edit.error(field) {
        Text(error).foregroundStyle(Color(colors.danger))
      }
    }
    Button("Save boat") {
      if let profile = edit.profile { commit(edit, to: profile) }
    }.buttonStyle(InstrumentButton(colors: colors, critical: true))
      .disabled(edit.profile == nil)
    Button("Cancel") {
      editor = nil
      failure = nil
    }
    if edit.original != nil {
      Button("Delete boat") {
        failure = nil
        deleting = true
      }
    }
  }

  private func commit(_ edit: BoatEditor, to update: BoatProfile?) {
    Task {
      do {
        try await model.commitBoat(from: edit.original, to: update)
        editor = nil
        deleting = false
        failure = nil
        UIAccessibility.post(
          notification: .announcement, argument: update == nil ? "Boat deleted" : "Boat saved")
      } catch {
        failure =
          error is PlotError
          ? "Library changed. Cancel and reopen the boat."
          : "Couldn’t save changes. Library kept. Check storage and try again."
        UIAccessibility.post(notification: .announcement, argument: failure)
      }
    }
  }
}
