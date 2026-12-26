extension SimulatedScenario {
  /// A history of books that are read as well as heard, or of books that are only read. The audiobook
  /// histories have a table of their own, so a seed means the same there whatever changes here.
  init(readingSeed seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    let devices = [1, 2, 2, 2, 3].randomElement(using: &random)!
    downloaded = (0..<devices).map { _ in Int.random(in: 0..<2, using: &random) == 0 }
    let isHeardToo = Int.random(in: 0..<4, using: &random) > 0
    let count = Int.random(in: 6...24, using: &random)
    events = []
    var device = 0
    while events.count < count {
      if Int.random(in: 0..<3, using: &random) == 0 { device = Int.random(in: 0..<devices, using: &random) }
      if Int.random(in: 0..<5, using: &random) < 2 {
        let event = Self.readingEvent(on: device, using: &random)
        // The reader offers to finish a book only when it has no audio. The item menu does for any.
        if isHeardToo, case .finishReading = event {
          events.append(.markFinished(device))
        } else {
          events.append(event)
        }
      } else {
        events += Self.burst(on: device, books: 1, using: &random).filter { isHeardToo || $0.isListening == false }
      }
    }
    events.append(.settle)
  }

  private static func readingEvent(on device: Int, using random: inout SeededGenerator) -> SimulatedEvent {
    let percent = Int.random(
      in: [0...0, 1...20, 1...99, 1...99, 100...100].randomElement(using: &random)!, using: &random)
    switch Int.random(in: 0..<20, using: &random) {
    case 0..<12: return .read(device, percent: percent)
    case 12..<14: return .finishReading(device)
    case 14..<17: return .resetReading(device)
    case 17..<19: return .stockClient(.readTo(percent: percent))
    default: return .stockClient(.finishReading)
    }
  }
}

extension SimulatedEvent {
  /// Something only a book with audio can have happen to it.
  var isListening: Bool {
    switch self {
    case .listen, .seek, .pause, .stop, .openAndClose, .switchTo, .changeSpeed, .finishDownload, .markFinished,
      .reset, .stockClient(.position, _):
      true
    default: false
    }
  }
}
