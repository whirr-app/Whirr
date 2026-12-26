extension SimulatedScenario {
  /// A history of two episodes of one show, in a table of its own so that the other seeds keep their
  /// meaning. People move between episodes more than between books.
  init(episodeSeed seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    let devices = [1, 2, 2, 2, 3].randomElement(using: &random)!
    downloaded = (0..<devices).map { _ in Int.random(in: 0..<2, using: &random) == 0 }
    isPodcast = true
    let count = Int.random(in: 6...24, using: &random)
    events = []
    var device = 0
    while events.count < count {
      if Int.random(in: 0..<3, using: &random) == 0 { device = Int.random(in: 0..<devices, using: &random) }
      if Int.random(in: 0..<4, using: &random) == 0 {
        events += Self.episodeEvents(on: device, using: &random)
      } else {
        events += Self.burst(on: device, books: 2, using: &random)
      }
    }
    events.append(.settle)
  }

  private static func episodeEvents(on device: Int, using random: inout SeededGenerator) -> [SimulatedEvent] {
    let episode = Int.random(in: 1...2, using: &random)
    switch Int.random(in: 0..<10, using: &random) {
    case 0..<5: return [.switchTo(device, book: episode), .listen(device, seconds: seconds(using: &random))]
    case 5..<7: return [.openShow(device)]
    // Never `.markFinishedInPlace`: the server measures every episode's file, so the app knows its length.
    case 7..<9: return [.markFinished(device, book: episode)]
    default: return [.fail(device, .show, failure(using: &random)), .openShow(device)]
    }
  }
}
