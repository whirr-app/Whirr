import Foundation

/// One thing a person does with an RSS episode on a phone or a Watch. Every event is safe in any
/// state, so any subset of a history is a history.
enum RSSHandoverEvent: Equatable, Sendable {
  enum Device: Equatable, Sendable { case phone, watch }

  /// Play if it is not playing, then hear this much. It is left playing.
  case listen(Device, seconds: Double)
  case pause(Device)
  /// Close the player, as another title or the system does.
  case close(Device)
  case seek(Device, to: Double)
  case relaunch(Device)
  /// Mark as unplayed, or as played, from a list on the phone.
  case reset
  case finish
  /// Ask for the episode on the Watch again. It does nothing while the Watch has it.
  case send
  case disconnect
  case connect
  case wait(seconds: Double)
}

struct RSSHandoverScenario: Equatable, Sendable {
  var events: [RSSHandoverEvent]

  init(events: [RSSHandoverEvent]) { self.events = events }

  init(seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    // Devices alternate in stretches, as a person changes from one to the other now and then.
    var device = RSSHandoverEvent.Device.phone
    events = [.send]
    for _ in 0..<Int.random(in: 6...24, using: &random) {
      if Int.random(in: 0..<4, using: &random) == 0 { device = device == .phone ? .watch : .phone }
      events.append(Self.event(on: device, &random))
    }
  }

  private static func event(
    on device: RSSHandoverEvent.Device, _ random: inout SeededGenerator
  ) -> RSSHandoverEvent {
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<34: .listen(device, seconds: Double(Int.random(in: 0...700, using: &random)))
    case 34..<46: .pause(device)
    case 46..<54: .close(device)
    case 54..<62: .seek(device, to: Double(Int.random(in: 0...RSSHandoverSimulation.length, using: &random)))
    case 62..<67: .relaunch(device)
    case 67..<71: .reset
    case 71..<74: .finish
    case 74..<79: .send
    case 79..<84: .disconnect
    case 84..<91: .connect
    default: .wait(seconds: Double(Int.random(in: 0...600, using: &random)))
    }
  }

  /// Drops events, in halves and then singly, while the same rule still breaks.
  func shrunk(keeping rule: RSSHandoverSimulation.Rule) async throws -> RSSHandoverScenario {
    var best = self
    var size = max(1, events.count / 2)
    while true {
      var start = 0
      var removed = false
      while start < best.events.count {
        var candidate = best
        candidate.events.removeSubrange(start..<min(start + size, candidate.events.count))
        if try await RSSHandoverSimulation.run(candidate).failure?.rule == rule {
          best = candidate
          removed = true
        } else {
          start += size
        }
      }
      if size == 1, !removed { return best }
      size = max(1, size / 2)
    }
  }
}
