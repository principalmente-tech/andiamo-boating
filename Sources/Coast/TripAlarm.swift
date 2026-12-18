import Foundation

public enum AlarmClass: String, Codable, CaseIterable, Sendable {
  case hazard = "Mapped hazards"
  case navigation = "Navigation notices"
  case weather = "Severe weather"
  case deviation = "Deviation"
  case loss = "Guidance loss"
}

public struct TripAlarm: Identifiable, Sendable {
  public let id: String
  public let category: AlarmClass
  public let title: String
  let material: String
  public var contact = false
  public var certain = false
  public var leg: Int?
  public var returning = false
  public var blocking = false
  public var quiet = false
  public var start, end, entry, exit: Date?
  public var from, to: Point?
  public var notice: Notice?
  public var checked: Date?
  public var distance: Double?

  var fingerprint: String {
    let text = material.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let facts = [
      category.rawValue, String(blocking), String(describing: start?.timeIntervalSince1970),
      notice == nil ? String(describing: end?.timeIntervalSince1970) : "", text,
    ]
    return digest(Data(facts.joined(separator: "|").utf8))
  }

  public func location(_ current: Int) -> String {
    if contact { return "At boat" }
    if returning { return blocking ? "Return blocked" : "Return" }
    guard let leg else { return category.rawValue }
    if leg == current { return "Current leg" }
    return leg == current + 1 ? "Next leg" : "Leg \(leg)"
  }

  func priority(_ current: Int) -> (Int, Int, Double, Date, Int, String) {
    let rank =
      contact
      ? 0 : category == .loss || (leg == current && blocking) ? 1 : category == .deviation ? 3 : 2
    return (
      rank, rank == 2 ? leg ?? 0 : 0, rank == 2 ? distance ?? .infinity : 0,
      rank == 2 ? entry ?? .distantFuture : .distantPast, blocking ? 0 : 1, id
    )
  }
}

public struct AlarmEvent: Codable, Sendable {
  public let time: Date
  public let category: AlarmClass
  public let change: String
  public let muted: Bool
  public let leg: Int?
  let key: String
}

struct AlarmEpisode: Codable, Sendable {
  var fingerprint: String
  var contact: Bool
  var route: Bool
  var expires: Date?
  var category: AlarmClass
  var leg: Int?
  var clearSince: Date?
  var lastClear: Date?
}

struct AlarmUpdate {
  var live = [TripAlarm]()
  var later = [TripAlarm]()
  var events = [AlarmEvent]()
  var cue: String?
}

struct AlarmWatch {
  var episodes = [String: AlarmEpisode]()
  private var pending = Set<String>()

  mutating func interrupt() {
    pending.removeAll()
    for key in episodes.keys {
      episodes[key]?.clearSince = nil
      episodes[key]?.lastClear = nil
    }
  }

  mutating func update(
    _ facts: [TripAlarm], leg: Int, now: Date, observation: Date?, muted: Set<AlarmClass>,
    mob: Bool, complete: Bool, stopped: Bool = false, known: Set<String>? = nil,
    following: Bool = true, ended: Set<String> = []
  ) -> AlarmUpdate {
    var result = AlarmUpdate()
    let sorted = facts.sorted {
      let first = $0.priority(leg)
      let second = $1.priority(leg)
      if first != second { return first < second }
      if $0.quiet != $1.quiet { return !$0.quiet }
      return ($0.start ?? .distantPast, $0.material) < ($1.start ?? .distantPast, $1.material)
    }
    let routeIDs = Set(
      facts.filter { !$0.contact && !$0.returning && ($0.leg ?? leg) <= leg + 1 }.map(\.id))
    var seen = Set<String>()
    var relevant = Set<String>()
    var uncertain = Set<String>()
    for fact in sorted {
      if fact.returning || (fact.leg ?? leg) > leg + 1
        || (stopped && !fact.contact && fact.category != .loss)
      {
        result.later.append(fact)
        continue
      }
      guard seen.insert(fact.id).inserted else { continue }
      result.live.append(fact)
      let key = digest(Data(fact.id.utf8))
      let old = episodes[key]
      if fact.quiet && fact.entry == nil { uncertain.insert(key) }
      guard !fact.quiet else { continue }
      relevant.insert(key)
      let fingerprint = fact.fingerprint
      let change: String?
      if old == nil {
        change = fact.contact ? "At boat" : "Alert"
      } else if fact.contact && old?.contact == false {
        change = "At boat"
      } else if old?.fingerprint != fingerprint {
        change = "Changed"
      } else {
        change = nil
      }
      if let change {
        result.events.append(
          AlarmEvent(
            time: now, category: fact.category, change: change,
            muted: muted.contains(fact.category), leg: fact.leg, key: key))
        pending.insert(key)
      }
      let route = routeIDs.contains(fact.id)
      episodes[key] = AlarmEpisode(
        fingerprint: fingerprint, contact: fact.contact || old?.contact == true, route: route,
        expires: fact.end, category: fact.category, leg: fact.leg,
        clearSince: fact.contact ? nil : old?.clearSince,
        lastClear: fact.contact ? nil : old?.lastClear)
    }
    let contacts = Set(result.live.filter(\.contact).map { digest(Data($0.id.utf8)) })
    for (key, var episode) in episodes where !contacts.contains(key) {
      let expired = ended.contains(key) || (episode.expires ?? .distantFuture) <= now
      let evidence = episode.category == .hazard ? complete : known?.contains(key) ?? complete
      if episode.contact && !expired {
        guard evidence, !stopped, let observation else {
          episodes[key]?.clearSince = nil
          episodes[key]?.lastClear = nil
          continue
        }
        if episode.lastClear.map({ observation.timeIntervalSince($0) > 10 }) ?? true {
          episode.clearSince = observation
        }
        episode.lastClear = observation
        episodes[key] = episode
        guard observation.timeIntervalSince(episode.clearSince ?? observation) >= 10 else {
          continue
        }
        episodes[key]?.contact = false
      } else if relevant.contains(key)
        || (!expired
          && (uncertain.contains(key) || stopped && episode.category != .loss
            || episode.route && following && episode.category == .hazard && !complete))
      {
        continue
      }
      result.events.append(
        AlarmEvent(
          time: now, category: episode.category, change: "Cleared",
          muted: muted.contains(episode.category), leg: episode.leg, key: key))
      if !relevant.contains(key) { episodes[key] = nil }
    }
    let enabled = result.live.filter {
      let key = digest(Data($0.id.utf8))
      return relevant.contains(key) && pending.contains(key) && !muted.contains($0.category)
    }
    pending = mob ? Set(enabled.map { digest(Data($0.id.utf8)) }) : []
    if !mob, let first = enabled.first {
      result.cue =
        first.location(leg) + " · " + first.title
        + (enabled.count > 1 ? " · \(enabled.count-1) more" : "")
    }
    return result
  }
}
