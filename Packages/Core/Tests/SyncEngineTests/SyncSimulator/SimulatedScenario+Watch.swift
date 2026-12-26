extension SimulatedScenario {
  /// A history of one or two phones and a Watch, in a table of its own so that the other seeds keep
  /// their meaning. A quarter of them play podcast episodes, which the Watch uploads the same way.
  init(watchSeed seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    let devices = [1, 1, 2].randomElement(using: &random)!
    downloaded = (0..<devices).map { _ in Int.random(in: 0..<3, using: &random) == 0 }
    isPodcast = Int.random(in: 0..<4, using: &random) == 0
    hasWatch = true
    let books = Int.random(in: 1...2, using: &random)
    let count = Int.random(in: 6...24, using: &random)
    events = []
    var isOnWatch = true
    while events.count < count {
      if Int.random(in: 0..<3, using: &random) == 0 { isOnWatch.toggle() }
      if isOnWatch {
        events += Self.watchEvents(books: books, using: &random)
      } else {
        events += Self.burst(on: Int.random(in: 0..<devices, using: &random), books: books, using: &random)
      }
    }
    events.append(.settle)
  }

  static func watchEvents(books: Int, using random: inout SeededGenerator) -> [SimulatedEvent] {
    let book = books == 1 || Int.random(in: 0..<3, using: &random) > 0 ? 1 : 2
    switch Int.random(in: 0..<20, using: &random) {
    case 0..<8: return [.watch(.listen(seconds: seconds(using: &random), book: book))]
    case 8..<10: return [.watch(.pause)]
    case 10..<12: return [.watch(.close)]
    case 12: return [.watch(.seek(to: place(using: &random)))]
    case 13: return [.watch(.open)]
    case 14: return [.watch(.relaunch)]
    case 15..<17: return [.watch(.goOffline)]
    case 17..<19: return [.watch(.comeOnline)]
    default:
      let route = [SimulatedRoute.me, .localAll, .localAll].randomElement(using: &random)!
      let failure = [
        SimulatedFailure.unreachable, .replyLost, .replyLost, .gatewayError(502), .refused(500), .refused(429),
      ].randomElement(using: &random)!
      return Array(repeating: .watch(.fail(route, failure)), count: Int.random(in: 1...3, using: &random))
    }
  }
}
