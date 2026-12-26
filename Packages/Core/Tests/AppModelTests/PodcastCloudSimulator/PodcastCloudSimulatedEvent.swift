import Foundation

/// One thing a listener, a device or iCloud does. Safe in any state: an event that makes no sense
/// where it falls, such as pausing silence, does nothing, so any subset of a history is a history.
enum PodcastCloudSimulatedEvent: Sendable, Equatable {
  /// Plays an episode: resumes it when it is the one paused, else starts it from its saved place.
  case play(Int, episode: Int)
  case listen(Int, seconds: Int)
  case seek(Int, to: Int)
  case pause(Int)
  case close(Int)
  case finish(Int, episode: Int)
  case reset(Int, episode: Int)
  /// Remove from Continue Listening.
  case dismiss(Int, episode: Int)
  case send(Int)
  case fetch(Int)
  /// iCloud takes the send, and the app dies before hearing so.
  case sendThenDie(Int)
  /// The app applies a fetch, and dies before saving how far it had read.
  case fetchThenDie(Int)
  /// The app dies, before it has stamped whatever the event before this one changed.
  case kill(Int)
  /// The show's feed is read again, which is how a new device learns its episodes.
  case refresh(Int)
  case wait(minutes: Int)

  var device: Int? {
    switch self {
    case .play(let device, _), .listen(let device, _), .seek(let device, _), .pause(let device),
      .close(let device), .finish(let device, _), .reset(let device, _), .dismiss(let device, _),
      .send(let device), .fetch(let device), .sendThenDie(let device),
      .fetchThenDie(let device), .kill(let device), .refresh(let device):
      device
    case .wait: nil
    }
  }
}

struct PodcastCloudSimulatedHistory: Sendable, Equatable {
  var devices: Int
  /// The last device follows the show through iCloud but has not read its feed yet.
  var lastDeviceIsNew = false
  var events: [PodcastCloudSimulatedEvent]

  /// Swift that rebuilds the history, for a hand-made test.
  var source: String {
    let lines = events.map { "  .\($0)," }.joined(separator: "\n")
    return "devices: \(devices), lastDeviceIsNew: \(lastDeviceIsNew), events: [\n\(lines)\n]"
  }
}

/// SplitMix64. The standard library's generator cannot be seeded.
private struct PodcastCloudHistoryGenerator: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}

extension PodcastCloudSimulatedHistory {
  /// The whole history, chosen before the run starts. Nothing is random while it runs.
  init(seed: UInt64) {
    var random = PodcastCloudHistoryGenerator(state: seed)
    devices = Int.random(in: 0..<4, using: &random) == 0 ? 3 : 2
    lastDeviceIsNew = Int.random(in: 0..<5, using: &random) == 0
    let episodes = Int.random(in: 1...2, using: &random)
    let count = Int.random(in: 6...26, using: &random)
    events = []
    var device = 0
    while events.count < count {
      // People stay on one device for a while.
      if Int.random(in: 0..<4, using: &random) == 0 { device = Int.random(in: 0..<devices, using: &random) }
      events += Self.step(device, episodes: episodes, using: &random)
    }
  }

  private static func step(
    _ device: Int, episodes: Int, using random: inout PodcastCloudHistoryGenerator
  ) -> [PodcastCloudSimulatedEvent] {
    let episode = Int.random(in: 0..<episodes, using: &random)
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<22: return [.play(device, episode: episode), .listen(device, seconds: listened(&random))]
    case 22..<28: return [.listen(device, seconds: listened(&random))]
    case 28..<33: return [.seek(device, to: Int.random(in: 0...3_500, using: &random))]
    case 33..<43: return [.pause(device)]
    case 43..<46: return [.close(device)]
    case 46..<51: return [.finish(device, episode: episode)]
    case 51..<57: return [.reset(device, episode: episode)]
    case 57..<59: return [.dismiss(device, episode: episode)]
    case 59..<74: return [.send(device)]
    case 74..<87: return [.fetch(device)]
    case 87..<89: return [.sendThenDie(device)]
    case 89..<91: return [.fetchThenDie(device)]
    case 91..<94: return [.kill(device)]
    case 94..<96: return [.refresh(device)]
    default: return [.wait(minutes: Int.random(in: 1...600, using: &random))]
    }
  }

  private static func listened(_ random: inout PodcastCloudHistoryGenerator) -> Int {
    [10, 40, 120, 600, 1_500].randomElement(using: &random)! + Int.random(in: 0..<10, using: &random)
  }
}
