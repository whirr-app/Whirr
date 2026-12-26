extension SimulatedScenario {
  /// A history of one phone and a Watch that talk to each other, in a table of its own so that the other
  /// seeds keep their meaning. The listener changes sides often, and usually without pausing first.
  init(handoverSeed seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    downloaded = [Int.random(in: 0..<3, using: &random) == 0]
    isPodcast = Int.random(in: 0..<4, using: &random) == 0
    hasWatch = true
    hasLink = true
    let books = Int.random(in: 1...2, using: &random)
    let count = Int.random(in: 6...24, using: &random)
    events = []
    var isOnWatch = Bool.random(using: &random)
    while events.count < count {
      if Int.random(in: 0..<2, using: &random) == 0 {
        isOnWatch.toggle()
        events += Self.linkEvents(using: &random)
        let seconds = Self.seconds(using: &random)
        events.append(isOnWatch ? .watch(.listen(seconds: seconds)) : .listen(0, seconds: seconds))
      } else if isOnWatch {
        events += Self.watchEvents(books: books, using: &random)
      } else {
        events += Self.burst(on: 0, books: books, using: &random)
      }
    }
    events.append(.settle)
  }

  /// What the link does to the messages of the next change of side. Most of them are answered at once.
  private static func linkEvents(using random: inout SeededGenerator) -> [SimulatedEvent] {
    switch Int.random(in: 0..<12, using: &random) {
    case 0: return [.link(.next(.lost))]
    case 1: return [.link(.next(.answeredLate))]
    case 2: return [.link(.next(.delayed(seconds: Int.random(in: 4...150, using: &random))))]
    case 3: return [.link(.apart)]
    case 4, 5: return [.link(.together)]
    default: return []
    }
  }
}
