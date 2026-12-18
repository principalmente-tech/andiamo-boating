import Foundation

extension ReadingPriority {
  public static let mob = 6.0
}

struct MOBBook: Codable, Sendable {
  var marks = [MOBMark]()
  var selected: UUID?
  var next = 1
}

struct MOBState: Sendable {
  var book = MOBBook()
  var pending = [MOBMark]()
  var expanded = false
  var confirmation: UUID?
  var announcement: String?
  var error: String?
  var retryAt = Date.distantPast
  private var original: Data?

  mutating func load(_ storage: any TripStorage) throws {
    guard let data = try storage.readMOB() else { return }
    let saved = try JSONDecoder().decode(MOBBook.self, from: data)
    let open = saved.marks.filter { $0.cleared == nil }
    guard saved.marks.allSatisfy(\.valid),
      Set(saved.marks.map(\.number)).count == saved.marks.count, saved.next < Int.max
    else { throw CoastError.storage }
    guard Set(saved.marks.map(\.id)).count == saved.marks.count,
      saved.marks.map(\.number) == saved.marks.map(\.number).sorted(),
      saved.next > (saved.marks.last?.number ?? 0),
      open.isEmpty ? saved.selected == nil : open.contains(where: { $0.id == saved.selected })
    else { throw CoastError.storage }
    original = data
    book = saved
    expanded = !open.isEmpty
  }

  private mutating func write(
    _ next: MOBBook, to storage: any TripStorage, deleting trip: FreeTrip? = nil
  ) throws {
    let data = try JSONEncoder().encode(next)
    if let trip {
      try storage.deleteTrip(trip.id, expectedCount: trip.count, mob: data, replacing: original)
    } else {
      do {
        try storage.saveMOB(data, replacing: original)
      } catch {
        // A lost acknowledgement can follow a successful COMMIT.
        guard try storage.readMOB() == data else { throw CoastError.storage }
      }
    }
    original = data
    book = next
    error = nil
  }

  mutating func remove(_ trip: FreeTrip, storage: any TripStorage) throws {
    var next = book
    next.marks.removeAll { $0.owner == trip.id }
    if next.marks.count == book.marks.count {
      try storage.deleteTrip(trip.id, expectedCount: trip.count)
    } else {
      try write(next, to: storage, deleting: trip)
    }
  }

  mutating func flush(at now: Date, storage: any TripStorage) {
    guard let last = pending.last else { return }
    var next = book
    next.marks.append(contentsOf: pending)
    next.next = last.number + 1
    next.selected = next.selected ?? pending.first?.id
    do {
      // Reconcile even if both the previous write and its readback threw.
      if let data = try storage.readMOB(), data != original {
        let disk = try JSONDecoder().decode(MOBBook.self, from: data)
        guard disk.marks.starts(with: book.marks), next.marks.starts(with: disk.marks),
          disk.selected == next.selected
        else { throw CoastError.storage }
        original = data
        book = disk
        pending.removeAll { mark in disk.marks.contains { $0.id == mark.id } }
      }
      if !pending.isEmpty { try write(next, to: storage) }
      error = nil
      pending = []
      expanded = true
      confirmation = nil
      announcement = "Saved MOB \(last.number), \(last.stamp), \(last.quality)"
    } catch {
      retryAt = now + 5
      if self.error != "Not saved" {
        announcement = "MOB not saved. Closing the app can lose unsaved marks."
      }
      self.error = "Not saved"
    }
  }

  mutating func select(_ id: UUID, storage: any TripStorage) {
    confirmation = nil
    guard let mark = book.marks.first(where: { $0.id == id && $0.cleared == nil }),
      book.selected != id
    else { return }
    var next = book
    next.selected = id
    do {
      try write(next, to: storage)
      announcement = "Selected MOB \(mark.number), \(mark.quality)"
    } catch { self.error = "Couldn’t save selection. Try again." }
  }

  mutating func confirm(_ id: UUID, at now: Date, storage: any TripStorage) {
    defer { confirmation = nil }
    guard confirmation == id, let index = book.marks.firstIndex(where: { $0.id == id }) else {
      return
    }
    var next = book
    let mark = next.marks[index]
    let deleting = mark.cleared != nil
    if deleting {
      next.marks.remove(at: index)
    } else {
      guard expanded, book.selected == id else { return }
      next.marks[index].cleared = now
      next.selected = next.marks.first { $0.cleared == nil }?.id
    }
    do {
      try write(next, to: storage)
      expanded = expanded && next.selected != nil
      announcement = (deleting ? "Deleted" : "Cleared") + " MOB \(mark.number)"
    } catch {
      self.error = deleting ? "Couldn’t delete mark." : "Couldn’t save clear. Mark still active."
      announcement = self.error
    }
  }
}

extension TripView {
  public var currentBoat: TripFix? {
    guard let live, live.reliable(at: now, precise: true) else { return nil }
    return live
  }

  public var marks: [MOBMark] { incident.book.marks }
  public var openMarks: [MOBMark] { marks.filter { $0.cleared == nil } }
  public var unsavedMOB: [MOBMark] { incident.pending }
  public var selectedMOB: MOBMark? { marks.first { $0.id == incident.book.selected } }
  public var mobExpanded: Bool { incident.expanded }
  public var mobAnnouncement: String? { incident.announcement }
  public var mobConfirmation: UUID? { incident.confirmation }
  public var mobError: String? { incident.error }
  public var canMOB: Bool {
    active != nil || status == .waiting || incident.book.selected != nil || !unsavedMOB.isEmpty
  }
  public var blockingMarks: [MOBMark] {
    (openMarks + unsavedMOB).filter { $0.owner == active?.id }
  }
  public var standaloneHistory: [MOBMark] {
    guard status != .unavailable else { return [] }
    return marks.filter { mark in
      mark.cleared != nil && mark.owner != active?.id && mark.owner != attempt
        && !history.contains { $0.id == mark.owner }
    }
  }
  public func ownership(_ mark: MOBMark) -> String {
    if status == .unavailable { return "Trip history unavailable" }
    if mark.owner == active?.id { return "Current trip" }
    if mark.owner == attempt { return "Waiting for GPS" }
    let first = (marks + unsavedMOB).first { $0.owner == mark.owner }
    return "Separate start · \(first?.stamp ?? mark.stamp) · #\(first?.number ?? mark.number)"
  }
}
