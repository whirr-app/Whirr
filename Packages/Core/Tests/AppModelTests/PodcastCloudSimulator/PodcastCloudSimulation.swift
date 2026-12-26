import Foundation
import SyncEngine
import TestSupport

@testable import AppModel

/// Runs one history over real devices sharing a fake iCloud, checking the rules as it goes.
final class PodcastCloudSimulation {
  private typealias Failure = PodcastCloudSimulationFailure
  private static let episodes = PodcastCloudSimulatedDevice.episodeKeys.indices
  /// How far the saved place may be from the player's when it stops: one save interval.
  private static let placeTolerance = 16.0

  private let server = FakePodcastCloudServer()
  private var devices: [PodcastCloudSimulatedDevice] = []
  private var ledgers: [PodcastCloudWriteLedger]
  private let history: PodcastCloudSimulatedHistory
  /// Whose event came last. Only this device can have an edit it has not stamped.
  private var lastDevice: Int?
  /// Devices whose loaded episode was given another device's place, and which have not saved since.
  private var displaced: Set<Int> = []
  /// What happened, in words. The same history must give the same one.
  private(set) var trace: [String] = []
  /// Situations worth counting that break no agreed rule.
  private(set) var counts: [String: Int] = [:]

  init(_ history: PodcastCloudSimulatedHistory) {
    self.history = history
    ledgers = Self.episodes.map { _ in PodcastCloudWriteLedger(devices: history.devices) }
  }

  func run() async throws {
    try await setUp()
    for (index, event) in history.events.enumerated() {
      guard event.device ?? 0 < devices.count else { continue }
      try await perform(event)
      trace.append("\(index) \(event) \(try await picture())")
    }
    try await settle()
  }

  private func setUp() async throws {
    let key = try PodcastCloudRecordNameKey(bytes: Data(repeating: 7, count: 32))
    for index in 0..<history.devices {
      devices.append(try await PodcastCloudSimulatedDevice(number: index, server: server, key: key))
      if index == 0 { try await devices[0].follow() }
      for _ in 0..<2 {
        await devices[index].publish()
        server.advance(by: 1)
        try await devices[index].send()
        try await devices[index].fetch()
      }
      if index < history.devices - 1 || history.lastDeviceIsNew == false {
        try await devices[index].refresh()
      }
    }
  }

  private func picture() async throws -> String {
    var parts: [String] = []
    for device in devices {
      var shown: [String] = []
      for episode in Self.episodes { shown.append(try await device.shown(episode)?.description ?? "-") }
      parts.append(shown.joined(separator: ","))
    }
    parts.append("iCloud " + Self.episodes.map { serverState($0)?.description ?? "-" }.joined(separator: ","))
    return "[" + parts.joined(separator: " | ") + "]"
  }

  // MARK: - Events

  private func perform(_ event: PodcastCloudSimulatedEvent) async throws {
    server.advance(by: 1)
    // The app stamps an edit about two seconds after it, unless it dies first.
    if let device = lastDevice, event != .kill(device) { try await publish(device) }
    lastDevice = event.device
    server.advance(by: 1)
    switch event {
    case .play(let device, let episode): try await devices[device].play(episode)
    case .listen(let device, let seconds):
      try await devices[device].listen(seconds: seconds)
      guard let loaded = devices[device].loaded else { return }
      let place = try await shown(device, loaded.episode).position
      if abs(place - loaded.place) <= Self.placeTolerance { displaced.remove(device) }
    case .seek(let device, let place): await devices[device].seek(to: place)
    case .pause(let device): try await stop(device) { await $0.pause() }
    case .close(let device): try await stop(device) { try await $0.close() }
    case .finish(let device, let episode): try await devices[device].finish(episode)
    case .reset(let device, let episode): try await devices[device].reset(episode)
    case .dismiss(let device, let episode): try await devices[device].dismiss(episode)
    case .send(let device): try await send(device, dying: false)
    case .sendThenDie(let device): try await send(device, dying: true)
    case .fetch(let device): try await fetch(device, dying: false)
    case .fetchThenDie(let device): try await fetch(device, dying: true)
    case .kill(let device): try await devices[device].kill()
    case .refresh(let device):
      try await devices[device].refresh()
      try await noteFollowed(device)
    case .wait(let minutes): server.advance(by: Double(minutes) * 60)
    }
  }

  private func stop(
    _ device: Int, by stopping: (PodcastCloudSimulatedDevice) async throws -> Void
  ) async throws {
    let before = devices[device].loaded
    try await stopping(devices[device])
    guard let before, before.isPlaying else { return }
    let isDisplaced = displaced.remove(device) != nil
    let state = try await shown(device, before.episode)
    let place = state.position
    guard abs(place - before.place) > Self.placeTolerance else { return }
    // The first save after another device's place arrives is refused, because it was made without
    // knowing of it; the next stands.
    if isDisplaced { return count("stopped before saving again after another device's place arrived") }
    // A finished episode is reopened by the first save while it plays, not by a pause.
    if state.finished, before.place <= Self.placeTolerance {
      return count("a replay shorter than one save was not kept")
    }
    // Starting a long way in and going back to the first seconds is taken for a player's false
    // start, not for listening.
    if before.place <= 5 { return count("a place in the first seconds was not saved") }
    throw Failure(
      rule: .placeKept, detail: "device \(device) stopped at \(Int(before.place)) and saved \(Int(place))")
  }

  private func publish(_ device: Int) async throws {
    await devices[device].publish()
    for episode in Self.episodes {
      let state = try await shown(device, episode)
      ledgers[episode].published(state, on: device, at: server.now)
    }
  }

  // MARK: - Sync

  private func fetch(_ device: Int, dying: Bool) async throws {
    let before = ledgers
    try await devices[device].fetch(dying: dying)
    for episode in Self.episodes {
      guard before[episode].news(for: device).isEmpty == false else {
        ledgers[episode].heardBack(device)
        continue
      }
      try await meet(device, episode, sending: false)
    }
    if dying { try await devices[device].kill() }
  }

  private func send(_ device: Int, dying: Bool) async throws {
    let tags = Self.episodes.map { record($0)?.changeTag ?? 0 }
    try await devices[device].send(dying: dying)
    for episode in Self.episodes where ledgers[episode].copies[device].unsent.isEmpty == false {
      let isAccepted = record(episode)?.changeTag ?? 0 != tags[episode]
      if dying {
        // The server took it or refused it, and the device heard neither: it still has it to send.
        if isAccepted { ledgers[episode].accepted(from: device) }
      } else if ledgers[episode].news(for: device).isEmpty {
        try expectServer(episode, holds: ledgers[episode].copies[device].state, after: "device \(device) sent")
        ledgers[episode].accepted(from: device)
        ledgers[episode].copies[device].unsent = []
      } else {
        try await meet(device, episode, sending: true)
      }
    }
    if dying { try await devices[device].kill() }
  }

  /// The device and iCloud each had something the other did not, or only iCloud did.
  private func meet(_ device: Int, _ episode: Int, sending: Bool) async throws {
    let copy = ledgers[episode].copies[device]
    let news = ledgers[episode].news(for: device)
    guard let head = ledgers[episode].serverHead, try await devices[device].has(episode) else { return }
    let loaded = devices[device].loaded.flatMap { $0.episode == episode ? $0 : nil }
    let now = try await shown(device, episode)
    let expected = PodcastCloudMeeting(copy: copy, news: news, head: head, loaded: loaded)
    // The two sides can hold the same thing, and then there is no saying whose stood.
    let stood: PodcastCloudMeeting.Outcome = now == head.state && now != copy.state ? .server : .own
    if stood == .server, loaded?.isPlaying == true { displaced.insert(device) }
    guard now == copy.state || now == head.state else {
      throw Failure(
        rule: .followsServer,
        detail: "device \(device) episode \(episode) had \(copy.state), iCloud \(head.state), and it now shows \(now)")
    }
    if let expected, copy.state != head.state, expected.outcome != stood {
      throw Failure(
        rule: expected.rule,
        detail: "device \(device) episode \(episode) had \(copy.state), iCloud \(head.state), and it now shows \(now)")
    }
    if stood == .own, now != head.state, let own = copy.unsent.last, head.knew.contains(own.id) {
      count("listening iCloud had taken stood over what replaced it, because the answer was lost")
    }
    if stood == .own, let acted = copy.unsent.last?.action,
      news.contains(where: { $0.made > acted && $0.action ?? .distantPast < acted })
    {
      count("an action made before later listening elsewhere, and sent after it, replaced it")
    }
    try await settled(device, episode, stood: stood, copy: copy, news: news, now: now, sending: sending)
  }

  private func settled(
    _ device: Int, _ episode: Int, stood: PodcastCloudMeeting.Outcome, copy: PodcastCloudWriteLedger.Copy,
    news: [PodcastCloudWriteLedger.Write], now: PodcastCloudShownState, sending: Bool
  ) async throws {
    let head = ledgers[episode].serverHead?.state
    settleMeeting(device, episode, stood: stood, copy: copy, news: news, now: now, moment: server.now)
    guard sending else { return }
    try expectServer(episode, holds: now, after: "device \(device) sent over news")
    if stood == .own, now != head || ledgers[episode].copies[device].unsent.isEmpty == false {
      ledgers[episode].accepted(from: device)
    }
    ledgers[episode].copies[device].unsent = []
  }

  private func settleMeeting(
    _ device: Int, _ episode: Int, stood: PodcastCloudMeeting.Outcome, copy: PodcastCloudWriteLedger.Copy,
    news: [PodcastCloudWriteLedger.Write], now: PodcastCloudShownState,
    moment: Date
  ) {
    let head = ledgers[episode].serverHead
    ledgers[episode].learned(device)
    ledgers[episode].copies[device].unsent = []
    ledgers[episode].copies[device].state = now
    guard stood == .own else { return }
    if now == head?.state {
      // Both hold the same place. The device's own, if later, is still to send.
      if let own = copy.unsent.last, let head, own.made > head.made {
        ledgers[episode].copies[device].unsent = [own]
      }
      return
    }
    // Standing over what it has just heard is saying it again, in the knowledge of it.
    let own = copy.unsent.last
    let isRestated = own?.isAction != true && news.contains { $0.isAction }
    ledgers[episode].add(
      now, on: device,
      action: isRestated ? moment : copy.unsent.last { $0.isAction }?.action,
      made: isRestated ? moment : own?.made ?? moment)
  }

  /// Reading the feed gives a device the episodes iCloud had already told it about.
  private func noteFollowed(_ device: Int) async throws {
    for episode in Self.episodes where ledgers[episode].copies[device].unsent.isEmpty {
      let state = try await shown(device, episode)
      guard state != ledgers[episode].copies[device].state else { continue }
      ledgers[episode].copies[device].state = state
      ledgers[episode].copies[device].knows.formUnion(
        ledgers[episode].writes.last { $0.state == state }.map { $0.knew.union([$0.id]) } ?? [])
    }
  }

  // MARK: - The end

  private func settle() async throws {
    if let lastDevice { try await publish(lastDevice) }
    for device in devices.indices {
      server.advance(by: 1)
      try await stop(device) { try await $0.close() }
      try await publish(device)
      try await devices[device].refresh()
      try await noteFollowed(device)
    }
    var saves = -1
    for _ in 0..<8 where saves != server.saveCount {
      saves = server.saveCount
      for device in devices.indices {
        server.advance(by: 1)
        try await publish(device)
        try await send(device, dying: false)
        try await fetch(device, dying: false)
      }
      trace.append("settling \(try await picture())")
    }
    guard saves == server.saveCount else {
      throw Failure(rule: .quiet, detail: "records were still being written after eight rounds")
    }
    for (index, device) in devices.enumerated() {
      guard try await device.hasPendingWork() else { continue }
      throw Failure(rule: .quiet, detail: "device \(index) still has something to send")
    }
    for episode in Self.episodes { try await checkOutcome(episode) }
  }

  private func checkOutcome(_ episode: Int) async throws {
    let held = serverState(episode) ?? .untouched
    for device in devices.indices {
      let state = try await shown(device, episode)
      guard state == held else {
        throw Failure(
          rule: .devicesAgree, detail: "episode \(episode): device \(device) shows \(state), iCloud \(held)")
      }
    }
    let latest = ledgers[episode].latest
    guard latest.isEmpty ? held == .untouched : latest.contains(where: { $0.state == held }) else {
      throw Failure(
        rule: .nothingLost,
        detail: "episode \(episode) ended at \(held); the latest were \(latest.map(\.state))")
    }
  }

  // MARK: - Reading

  private func shown(_ device: Int, _ episode: Int) async throws -> PodcastCloudShownState {
    try await devices[device].shown(episode) ?? .untouched
  }

  private func record(_ episode: Int) -> FakePodcastCloudServer.StoredRecord? {
    server.records.values.first {
      $0.fields.recordType == PodcastCloudRecordLayout.episodeState.name
        && (try? PodcastCloudRecordCodec.decodeEpisodeState($0.fields))?.identity.identityKey
          == PodcastCloudSimulatedDevice.episodeKeys[episode]
    }
  }

  private func serverState(_ episode: Int) -> PodcastCloudShownState? {
    guard let fields = record(episode)?.fields,
      let state = (try? PodcastCloudRecordCodec.decodeEpisodeState(fields))?.state
    else { return nil }
    return PodcastCloudShownState(
      position: state.position, finished: state.isFinished, dismissed: state.isDismissed)
  }

  private func expectServer(_ episode: Int, holds state: PodcastCloudShownState, after: String) throws {
    let held = serverState(episode) ?? .untouched
    guard held == state else {
      throw Failure(rule: .actionStands, detail: "episode \(episode): \(after) \(state) and iCloud holds \(held)")
    }
  }

  private func count(_ what: String) { counts[what, default: 0] += 1 }
}
