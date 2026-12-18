import Coast
import SwiftUI

extension Notice {
  var symbol: String {
    switch kind {
    case .closure: "minus.circle.fill"
    case .marine: "wind"
    case .navigation: "exclamationmark.triangle"
    case .regional: "cloud.bolt.rain"
    }
  }
}

struct Inspection {
  let id: String
  let focus: WarningFocus
  let level: StripPosition
}

struct WarningTransfer: View {
  let bounds: Bounds

  var body: some View {
    let cost = WarningBudget(bounds)
    VStack(alignment: .leading, spacing: 8) {
      Label("Warning check", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
      if cost.requests > 0 {
        Text(
          "Up to " + bytes(cost.bytes) + " · Peak " + bytes(cost.peak)
            + " · Up to \(cost.requests) free requests")
        Text(cost.summary)
        Text("Online only notices disappear offline.")
        Text("Public bulletin requests reveal the general area and your network address.")
      } else {
        Text("Warnings unavailable here.")
      }
    }.font(.subheadline)
  }

  private func bytes(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .decimal)
  }
}

struct WarningRow: View {
  let model: ChartModel
  let notice: Notice
  let bulletin: ChartBulletin
  let projection: ChartProjection
  let colors: ChartColors

  private var offscreen: Bool {
    notice.kind != .regional && !notice.shapes.isEmpty && !notice.intersects(bulletin.viewport)
  }
  private var rowID: String {
    if model.sample, notice.kind == .closure { return "warning-closure" }
    if model.sample, offscreen { return "warning-offscreen" }
    return "warning-" + notice.id
  }
  var body: some View {
    let phase = notice.phase(at: model.board.now)
    let current = notice.start <= model.board.now
    VStack(alignment: .leading, spacing: 8) {
      Button {
        model.inspect(notice, in: bulletin, projection: projection)
      } label: {
        VStack(alignment: .leading, spacing: 6) {
          Label(notice.heading + " · " + phase, systemImage: current ? notice.symbol : "clock")
            .foregroundStyle(
              Color(current && notice.kind != .regional ? colors.danger : colors.ink))
          Text(notice.title).font(.system(.body, design: .rounded).weight(.semibold))
          Text(notice.scope).foregroundStyle(Color(colors.ink))
          Text(notice.start.chartTime).monospacedDigit()
          if notice.kind != .regional {
            if notice.shapes.isEmpty {
              Label("Location uncertain", systemImage: "questionmark.diamond")
                .foregroundStyle(Color(colors.unknown))
              Text(notice.wording).font(.body).foregroundStyle(Color(colors.ink))
            } else if offscreen {
              Label("Off screen · Show on chart", systemImage: "arrow.up.left.and.arrow.down.right")
            }
          }
          if notice.review { Text("Review official wording").bold() }
          if notice.retainUntil == nil { Text("Online only") }
        }.multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
          .padding(.vertical, 8)
      }
      .accessibilityIdentifier(rowID)
      NoticeCredit(notice: notice)
    }
  }
}

private struct NoticeCredit: View {
  let notice: Notice
  var body: some View {
    if !notice.credit.isEmpty {
      Text(LocalizedStringKey(notice.credit))
        .font(.subheadline).frame(minHeight: 44)
    }
  }
}

struct BulletinDates: View {
  let check: WarningCheck
  let now: Date
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Issued " + (check.issued?.chartTime ?? "unknown"))
      if let date = check.downloaded {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        let age =
          minutes < 0
          ? "Check device time" : minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
        Text("Downloaded " + date.chartTime + " · " + age)
      } else {
        Text("Downloaded date unknown")
      }
      let start = check.issued?.chartTime ?? "unknown start"
      let end = check.until?.chartTime ?? "unknown end"
      Text(verbatim: "Valid for \(start) – \(end)")
      Text("Last attempt " + (check.attempted?.chartTime ?? "unknown"))
      Text("Last successful check " + (check.successful?.chartTime ?? "unknown"))
    }.font(.subheadline.monospacedDigit())
  }
}

struct WarningList: View {
  let model: ChartModel
  let bulletin: ChartBulletin
  let projection: ChartProjection
  let colors: ChartColors

  var body: some View {
    let summary = bulletin.summary
    VStack(alignment: .leading, spacing: 8) {
      Text(bulletin.detail).font(.headline.monospacedDigit())
      if let gap = bulletin.gap {
        Label(gap, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(Color(colors.unknown)).bold()
      }
      if bulletin.areaIDs.isEmpty {
        Text("No saved area in view. Open Saved areas to check another coast.")
      } else {
        Text(
          "Counts include located marine notices across each saved area, including locations off screen."
        ).font(.subheadline)
      }
      ForEach(summary.ordered.filter { $0.kind != .regional }) { notice in
        row(notice)
      }
      if !summary.regional.isEmpty {
        Text("Regional weather").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        Text("District alerts only. Offshore conditions remain unchecked.")
        ForEach(summary.regional) { notice in row(notice) }
      }
      if !summary.checks.isEmpty {
        Text("Coverage").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        Text(
          "Dots mark navigation gaps. Short bars mark marine weather gaps. Each pattern covers a saved area where checks may be incomplete. Exact gaps are unknown. Diagonal stripes mean missing map detail."
        )
        Text("Solid octagon · Now\nDashed outline or diamond · Upcoming")
        ForEach(Array(summary.checks.enumerated()), id: \.offset) { _, item in
          check(item)
        }
        Text("Only published times are shown. Future bulletins may change.")
      }
    }
    .accessibilitySortPriority(ReadingPriority.alert)
  }
  private func row(_ notice: Notice) -> some View {
    WarningRow(
      model: model, notice: notice, bulletin: bulletin, projection: projection, colors: colors)
  }
  private func check(_ item: WarningCheck) -> some View {
    let name = model.areas.first(where: { $0.id == item.area })?.name ?? "Download"
    let bounds = item.bounds
    return VStack(alignment: .leading, spacing: 8) {
      Divider()
      Text(name + " · " + item.family.rawValue).font(.headline)
      if item.family == .weather && item.gap != nil {
        Text("Regional sources only · Offshore weather unchecked")
      }
      Text(item.status).bold().foregroundStyle(Color(item.gap == nil ? colors.ink : colors.unknown))
      Text(
        Point(bounds.west, bounds.south).coordinates + " to "
          + Point(bounds.east, bounds.north).coordinates)
      Text("Requested now and " + item.window.start.chartTime + " – " + item.window.end.chartTime)
      BulletinDates(check: item, now: model.board.now)
    }.monospacedDigit()
  }
}

struct WarningDetails: View {
  let model: ChartModel
  let bulletin: ChartBulletin
  let projection: ChartProjection
  let colors: ChartColors

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let notice = model.selectedNotice {
        let now = model.board.now
        let active = (notice.endedAt ?? .distantFuture) > now
        Label(notice.heading + " · " + notice.phase(at: now), systemImage: notice.symbol)
          .font(.title3.bold()).accessibilityAddTraits(.isHeader)
          .foregroundStyle(
            Color(
              active && notice.start <= now && notice.kind != .regional ? colors.danger : colors.ink
            ))
        Text(notice.title).font(.system(.title3, design: .rounded).weight(.semibold))
        Text(notice.scope)
        if notice.kind == .regional {
          Text("Regional context only. Offshore applicability unknown.")
        } else if notice.shapes.isEmpty {
          Text("Location uncertain").bold()
        } else if active {
          Button("Frame warning") {
            model.frameNotice(projection, from: model.strip.position)
          }
          .buttonStyle(InstrumentButton(colors: colors, critical: true))
        }
        if notice.review { Text("Review required · Check official wording").bold() }
        if notice.retainUntil == nil { Text("Online only").bold() }
        if let box = notice.bounds, notice.kind != .regional {
          if box.west == box.east && box.north == box.south {
            Text(box.center.coordinates).monospacedDigit()
          } else {
            Text(
              "Extent · " + Point(box.west, box.south).coordinates + " to "
                + Point(box.east, box.north).coordinates
            ).monospacedDigit()
          }
        }
        dates(notice)
        Text(notice.authority + " · " + notice.series + " · " + notice.identifier)
        NoticeCredit(notice: notice)
        Divider()
        Text("Official wording").font(.headline).accessibilityAddTraits(.isHeader)
        Text(notice.wording)
      } else {
        Text("Warning details unavailable").font(.headline)
        Text("Coverage incomplete. Check the latest official reports.")
      }
    }.accessibilitySortPriority(ReadingPriority.alert)
  }

  private func dates(_ notice: Notice) -> some View {
    let minutes = Int(model.board.now.timeIntervalSince(notice.downloaded) / 60)
    let age =
      minutes < 0
      ? "Check device time" : minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    return VStack(alignment: .leading, spacing: 8) {
      if notice.action != .cancel {
        Text(
          "Valid for " + notice.start.chartTime + " – " + (notice.end?.chartTime ?? "unknown end"))
      }
      Text("Issued " + notice.issued.chartTime)
      Text("Downloaded " + notice.downloaded.chartTime + " · " + age)
      ForEach(
        Array(bulletin.summary.checks.filter { $0.family == notice.family }.enumerated()),
        id: \.offset
      ) { _, item in
        let name = model.areas.first { $0.id == item.area }?.name ?? "Download"
        Text(name + " · " + item.status)
        BulletinDates(check: item, now: model.board.now)
      }
    }.monospacedDigit()
  }
}
