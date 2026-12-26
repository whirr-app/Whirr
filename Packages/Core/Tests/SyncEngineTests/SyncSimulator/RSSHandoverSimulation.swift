import Foundation
import Persistence
import Synchronization
import WatchPlayback
import WatchProtocol

@testable import SyncEngine

/// One RSS episode on a phone and a Watch, with no server between them: the phone's stored row, the
/// Watch's journal, the copies the phone sends, and the messages that pass between the two.
///
/// The stores and their rules are the app's own. What the App target decides is repeated here and
/// has its own tests there: `WatchEpisodeSendPublisher`, `WatchNativeProgressInbox`,
/// `WatchNativeStartGate` and the takeover of a paused phone.
final class RSSHandoverSimulation {
  static let length = 3_600

  enum Rule: String, Sendable {
    /// Play carries on from the last place heard, on whichever device.
    case startsWhereHeard = "HND-RSS1"
    /// Play on the phone takes the place of a Watch that is playing.
    case takesTheLivePlace = "HND-RSS2"
    /// Once everything has arrived, the phone has the last place heard.
    case phoneEndsUpRight = "HND-RSS3"
  }

  struct Failure: Equatable, Sendable {
    let rule: Rule
    let detail: String
  }

  struct Result: Sendable {
    var failure: Failure?
    var starts = 0
    /// Two devices used within a minute of each other, where the further place wins by design.
    var ties = 0
    /// Starts on the Watch behind what a phone was playing when its app closed. Nothing sends that place.
    var unsent = 0
    var trace: [String] = []
  }

  /// What the person last heard, or chose, on one device.
  struct Heard {
    var place: Double
    var finished = false
    var at: Date
  }

  static let tolerance = 30.0
  let clock: RSSHandoverClock
  var phone: RSSHandoverPhone
  var watch: RSSHandoverWatch
  var isConnected = true
  private(set) var result = Result()
  private var heard: [RSSHandoverEvent.Device: Heard] = [:]
  /// When the phone's app closed in the middle of playing, the time of what it had played.
  private var unsentListen: Date?

  static func run(_ scenario: RSSHandoverScenario) async throws -> Result {
    let folder = FileManager.default.temporaryDirectory.appending(path: "rss-handover-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let simulation = try await RSSHandoverSimulation(folder: folder)
    for event in scenario.events where simulation.result.failure == nil {
      simulation.result.trace.append("\(event)")
      try await simulation.apply(event)
    }
    if simulation.result.failure == nil { try await simulation.settle() }
    return simulation.result
  }

  private init(folder: URL) async throws {
    clock = RSSHandoverClock()
    phone = try await RSSHandoverPhone(clock: clock)
    watch = try RSSHandoverWatch(folder: folder, clock: clock)
  }

  private func apply(_ event: RSSHandoverEvent) async throws {
    clock.advance(1)
    switch event {
    case .listen(let device, let seconds): try await listen(on: device, seconds: seconds)
    case .pause(let device): try await pause(device)
    case .close(let device): try await close(device)
    case .seek(let device, let place): try await seek(on: device, to: place)
    case .relaunch(.phone):
      if phone.isPlaying { unsentListen = heard[.phone]?.at }
      phone.relaunch()
    case .relaunch(.watch): try await watch.relaunch()
    case .reset, .finish: try await mark(finished: event == .finish)
    case .send: try await phone.sendCopy()
    case .disconnect: isConnected = false
    case .connect: isConnected = true
    case .wait(let seconds): clock.advance(seconds)
    }
    try await deliver()
  }

  // MARK: Actions

  private func listen(on device: RSSHandoverEvent.Device, seconds: Double) async throws {
    // A person hears one device at a time.
    if device == .watch { try await pause(.phone) }
    guard try await play(device) else { return }
    if device == .phone { try await pause(.watch) }
    var left = seconds
    while left > 0 {
      let step = min(left, 15)
      left -= step
      clock.advance(step)
      let ended =
        device == .phone ? try await phone.hear(step) : try await watch.hear(step)
      guard let place = place(on: device) else { break }
      note(device, place: place, finished: ended)
      try await deliver()
      if ended { return }
    }
  }

  private func play(_ device: RSSHandoverEvent.Device) async throws -> Bool {
    if device == .phone ? phone.isPlaying : watch.isPlaying { return true }
    let isSettled = isConnected
    let live = device == .phone && isConnected && watch.isPlaying ? watch.loaded : nil
    let place: Double
    if device == .phone {
      place = try await phone.play(asking: isConnected ? watch : nil)
    } else {
      guard let started = try await watch.play() else { return false }
      place = started
    }
    try await deliver()
    result.starts += 1
    result.trace.append("    \(device) starts at \(place)")
    if let live {
      if abs(live - place) > 2 {
        fail(.takesTheLivePlace, "the Watch played at \(live), the phone started at \(place)")
      }
    } else if isSettled {
      checkStart(on: device, at: place)
    }
    return true
  }

  private func pause(_ device: RSSHandoverEvent.Device) async throws {
    if device == .phone { notePhoneStop() }
    if device == .phone { try await phone.pause() } else { try await watch.pause() }
    try await deliver()
  }

  private func close(_ device: RSSHandoverEvent.Device) async throws {
    if device == .phone { notePhoneStop() }
    if device == .phone { try await phone.close() } else { try await watch.close() }
  }

  private func seek(on device: RSSHandoverEvent.Device, to place: Double) async throws {
    // Nobody skips on one device while listening to the other.
    guard device == .phone ? watch.isPlaying == false : phone.isPlaying == false else { return }
    // `recordTick` leaves out a jump to the first few seconds until more is heard.
    let target = min(max(place, 10), Double(Self.length) - 60)
    let moved = device == .phone ? try await phone.seek(to: target) : try await watch.seek(to: target)
    if moved { note(device, place: target, finished: false) }
  }

  private func mark(finished: Bool) async throws {
    try await phone.close()
    try await deliver()
    try await phone.mark(finished: finished)
    note(.phone, place: 0, finished: finished)
  }

  /// Hands over everything queued, and everything that causes, while the two are connected.
  private func deliver() async throws {
    while isConnected {
      if let message = phone.takeMessage() {
        try await watch.receive(message)
      } else if let message = watch.takeMessage() {
        try await phone.receive(message)
      } else {
        return
      }
    }
  }

  private func place(on device: RSSHandoverEvent.Device) -> Double? {
    device == .phone ? phone.lastPlace : watch.lastPlace
  }

  // MARK: Rules

  private func note(_ device: RSSHandoverEvent.Device, place: Double, finished: Bool) {
    heard[device] = Heard(place: finished ? 0 : place, finished: finished, at: clock.now)
  }

  /// A phone left playing through a wait saves its place, with the time, when it stops. A Watch keeps
  /// the time it last heard something.
  private func notePhoneStop() {
    if phone.isPlaying { heard[.phone]?.at = clock.now }
  }

  /// The last thing heard, and the other device's when a clock tie lets that one win.
  private var acceptable: [Heard] {
    let ordered = heard.values.sorted { $0.at > $1.at }
    guard let last = ordered.first else { return [] }
    return ordered.filter { last.at.timeIntervalSince($0.at) <= 62 }
  }

  /// The phone was last to play, from the beginning, and has not reached what `recordTick` saves over a
  /// further place.
  private var isTooEarlyToSave: Bool {
    guard let last = heard[.phone], last.at == acceptable.first?.at else { return false }
    return last.finished == false && last.place > 0 && last.place <= 5
  }

  private func checkStart(on device: RSSHandoverEvent.Device, at place: Double) {
    guard let last = acceptable.first, isTooEarlyToSave == false else { return }
    if abs(last.place - place) <= Self.tolerance { return }
    if acceptable.contains(where: { abs($0.place - place) <= Self.tolerance }) {
      result.ties += 1
      return
    }
    if device == .watch, last.at == unsentListen {
      result.unsent += 1
      return
    }
    fail(.startsWhereHeard, "\(device) started at \(place), last heard at \(last.place)")
  }

  private func settle() async throws {
    isConnected = true
    result.trace.append("settle")
    try await deliver()
    try await close(.phone)
    try await close(.watch)
    try await deliver()
    guard let last = acceptable.first, isTooEarlyToSave == false,
      last.finished || last.place >= 1 || heard[.phone]?.at == last.at
    else { return }
    let stored = try await phone.stored()
    let fits = acceptable.map {
      $0.finished == stored.finished && ($0.finished || abs($0.place - stored.place) <= Self.tolerance)
    }
    if fits.first == true { return }
    if fits.contains(true) {
      result.ties += 1
      return
    }
    fail(
      .phoneEndsUpRight,
      "the phone has \(stored.place) finished \(stored.finished), last heard \(last.place) finished \(last.finished)")
  }

  private func fail(_ rule: Rule, _ detail: String) {
    if result.failure == nil { result.failure = Failure(rule: rule, detail: detail) }
  }
}

final class RSSHandoverClock: Sendable {
  private let date = Mutex(Date(timeIntervalSince1970: 1_750_000_000))
  var now: Date { date.withLock { $0 } }
  func advance(_ seconds: Double) { date.withLock { $0 += seconds } }
}
