import Foundation

struct PodcastCloudSimulationFailure: Error, CustomStringConvertible {
  enum Rule: String, Sendable {
    /// Listening iCloud has not had beats a reset or finish made elsewhere (ADR 0011).
    case unsentListeningStands = "unsent listening stands"
    /// A finish, reset or dismissal beats listening made without knowing of it (ADR 0011).
    case actionStands = "a finish, reset or dismissal stands"
    /// Of two such actions, or of two stretches of listening, the later stands.
    case latestStands = "the latest stands"
    /// A device with nothing of its own to send shows what iCloud holds.
    case followsServer = "a device with nothing to send follows iCloud"
    /// Stopping leaves the place where the player was.
    case placeKept = "stopping keeps the place"
    /// Once everything has been sent and fetched, every device shows what iCloud holds.
    case devicesAgree = "devices agree in the end"
    /// Then nothing is waiting, and nothing more is written.
    case quiet = "sync falls quiet"
    /// What is left was made by someone, and nothing made in the knowledge of it replaced it.
    case nothingLost = "the outcome is the latest of something"
    case soundness = "the simulator itself"
  }

  let rule: Rule
  let detail: String

  var description: String { "\(rule.rawValue): \(detail)" }
}

/// Who knew what when each place was written, kept apart from the code under test. It works from
/// what devices show, when they sync and which records iCloud accepted.
struct PodcastCloudWriteLedger {
  struct Write: Equatable {
    let id: Int
    let device: Int
    let state: PodcastCloudShownState
    /// When its last finish, reset, dismissal, or undoing of one was made. Nil for listening alone.
    let action: Date?
    /// Later than `action` when there was listening after it.
    let made: Date
    /// Every write its device knew of when it made this one.
    let knew: Set<Int>

    var isAction: Bool { action != nil }
  }

  /// One episode on one device.
  struct Copy {
    var knows: Set<Int> = []
    var unsent: [Write] = []
    var state = PodcastCloudShownState.untouched
  }

  private(set) var writes: [Write] = []
  private(set) var server: Set<Int> = []
  private(set) var serverHead: Write?
  var copies: [Copy]

  init(devices: Int) { copies = Array(repeating: Copy(), count: devices) }

  /// What the server holds that this device has not heard of.
  func news(for device: Int) -> [Write] {
    writes.filter { server.contains($0.id) && copies[device].knows.contains($0.id) == false }
  }

  mutating func add(
    _ state: PodcastCloudShownState, on device: Int, action: Date?, made: Date
  ) {
    let write = Write(
      id: writes.count, device: device, state: state, action: action, made: made,
      knew: copies[device].knows)
    writes.append(write)
    copies[device].knows.insert(write.id)
    copies[device].unsent.append(write)
    copies[device].state = state
  }

  /// The device stamped its row. Mirrors how the app tells an action from listening.
  mutating func published(_ state: PodcastCloudShownState, on device: Int, at moment: Date) {
    let prior = copies[device].state
    guard prior != state else { return }
    let isAction =
      prior.finished != state.finished || prior.dismissed != state.dismissed
      || (state.position == 0 && prior.position > 0 && state.finished == false)
    add(state, on: device, action: isAction ? moment : nil, made: moment)
  }

  /// The device heard all the server had.
  mutating func learned(_ device: Int) {
    copies[device].knows.formUnion(server)
  }

  /// The device fetched its own record back: what the server had taken is no longer to send.
  mutating func heardBack(_ device: Int) {
    copies[device].unsent.removeAll { server.contains($0.id) }
  }

  /// The server took the device's record.
  mutating func accepted(from device: Int) {
    server.formUnion(copies[device].knows)
    serverHead = copies[device].unsent.last ?? serverHead
  }

  /// Nothing written in the knowledge of one of these replaced it.
  var latest: [Write] {
    let replaced = writes.reduce(into: Set<Int>()) { $0.formUnion($1.knew) }
    return writes.filter { replaced.contains($0.id) == false }
  }
}

/// What a sync of one episode should do when iCloud holds something the device has not heard of.
struct PodcastCloudMeeting {
  enum Outcome: Equatable { case own, server }

  let rule: PodcastCloudSimulationFailure.Rule
  let outcome: Outcome

  /// `nil` where the agreed rules leave it open.
  init?(
    copy: PodcastCloudWriteLedger.Copy, news: [PodcastCloudWriteLedger.Write],
    head: PodcastCloudWriteLedger.Write, loaded: PodcastCloudSimulatedDevice.Loaded?
  ) {
    let newsAction = news.last { $0.isAction }
    guard let own = copy.unsent.last else {
      guard let loaded, loaded.isPlaying, let newsAction else {
        self.init(rule: .followsServer, outcome: .server)
        return
      }
      // Listening going on now counts as unsent. Just after an action of its own, two positive
      // places settle by time instead.
      guard copy.state.position > 0, copy.state.finished == false else { return nil }
      guard newsAction.state.position == 0 || newsAction.state.finished,
        head.state.position == 0 || head.state.finished
      else { return nil }
      self.init(rule: .unsentListeningStands, outcome: .own)
      return
    }
    guard own.state != head.state, own.state.position != head.state.position || own.isAction else {
      return nil
    }
    let ownAction = copy.unsent.last { $0.isAction }
    switch (ownAction, newsAction) {
    case (nil, nil):
      self.init(own: own.made, other: head.made)
    case (_?, nil):
      self.init(rule: .actionStands, outcome: .own)
    case (_, let newsAction?) where own.isAction:
      guard let ownMoment = own.action, let newsMoment = newsAction.action else { return nil }
      self.init(own: ownMoment, other: newsMoment)
    case (_, _?):
      // A paused player's last tick must not reopen what was finished elsewhere.
      if head.state.finished, let loaded, loaded.isPlaying == false { return nil }
      self.init(rule: .unsentListeningStands, outcome: .own)
    }
  }

  /// The later of the two should stand. Made at the same moment, either may.
  private init?(own: Date, other: Date) {
    guard own != other else { return nil }
    self.init(rule: .latestStands, outcome: own > other ? .own : .server)
  }

  private init(rule: PodcastCloudSimulationFailure.Rule, outcome: Outcome) {
    self.rule = rule
    self.outcome = outcome
  }
}
