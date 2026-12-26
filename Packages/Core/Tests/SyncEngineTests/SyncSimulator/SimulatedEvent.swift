import Foundation

/// Something a listener, a network or another client does. Every event is safe to apply in any
/// state and does nothing where it makes no sense, so the shrinker can drop any other event.
///
/// A `book` is the number of one of the scenario's titles. The rest act on the book in the device's player.
///
/// Printing one gives the Swift that builds it: a regression test embeds the shrunk list.
enum SimulatedEvent: Sendable, Equatable {
  enum StockWrite: Sendable, Equatable {
    case position(Int)
    case readTo(percent: Int)
    case finishReading
    case deleteRow
  }

  enum Resolution: Sendable, Equatable, CaseIterable { case keepThisDevice, useServer, putBackSavedPlace }

  case listen(Int, seconds: Int)
  case seek(Int, to: Int)
  case pause(Int)
  case stop(Int)
  case background(Int)
  case foreground(Int)
  case openAndClose(Int, book: Int = 1)
  /// Play on a book that may not be the one playing.
  case switchTo(Int, book: Int)
  /// The player says where it is again without having moved.
  case changeSpeed(Int)
  /// The book's download completes. A loaded stream moves over to the file where it is.
  case finishDownload(Int, book: Int = 1)
  case markFinished(Int, book: Int = 1)
  /// The same from a list that has no length for the episode.
  case markFinishedInPlace(Int, book: Int = 1)
  /// Opens the show's page, which asks the server for its episodes.
  case openShow(Int)
  case reset(Int, book: Int = 1)
  /// The reader reports a page, which may be the one it opened on.
  case read(Int, percent: Int, book: Int = 1)
  case finishReading(Int, book: Int = 1)
  case resetReading(Int, book: Int = 1)
  case goOffline(Int)
  case comeOnline(Int)
  case wait(seconds: Int)
  case fail(Int, SimulatedRoute, SimulatedFailure)
  case pull(Int)
  case relaunch(Int)
  case resolve(Int, Resolution)
  case stockClient(StockWrite, book: Int = 1)
  /// Does nothing in a scenario without a Watch.
  case watch(SimulatedWatchEvent)
  /// Does nothing in a scenario without a link.
  case link(SimulatedLinkEvent)
  case restartServer
  /// Playback stops, everyone comes online and syncs until nothing changes. The rules are checked.
  case settle

  var device: Int? {
    switch self {
    case .listen(let device, _), .seek(let device, _), .pause(let device), .stop(let device),
      .background(let device), .foreground(let device), .openAndClose(let device, _), .switchTo(let device, _),
      .changeSpeed(let device), .finishDownload(let device, _), .markFinished(let device, _),
      .markFinishedInPlace(let device, _), .openShow(let device),
      .reset(let device, _), .read(let device, _, _), .finishReading(let device, _),
      .resetReading(let device, _), .goOffline(let device), .comeOnline(let device), .fail(let device, _, _),
      .pull(let device), .relaunch(let device), .resolve(let device, _):
      device
    case .wait, .stockClient, .watch, .link, .restartServer, .settle: nil
    }
  }

  /// The number a shrink may reduce.
  var amount: Int? {
    switch self {
    case .listen(_, let seconds), .wait(let seconds), .watch(.listen(let seconds, _)): seconds
    case .seek(_, let target), .watch(.seek(let target)): target
    case .stockClient(.position(let position), _): position
    case .read(_, let percent, _), .stockClient(.readTo(let percent), _): percent
    case .link(.next(.delayed(let seconds))): seconds
    default: nil
    }
  }

  func withAmount(_ amount: Int) -> SimulatedEvent {
    switch self {
    case .listen(let device, _): .listen(device, seconds: amount)
    case .wait: .wait(seconds: amount)
    case .seek(let device, _): .seek(device, to: amount)
    case .stockClient(.position, let book): .stockClient(.position(amount), book: book)
    case .read(let device, _, let book): .read(device, percent: amount, book: book)
    case .stockClient(.readTo, let book): .stockClient(.readTo(percent: amount), book: book)
    case .watch(.listen(_, let book)): .watch(.listen(seconds: amount, book: book))
    case .watch(.seek): .watch(.seek(to: amount))
    case .link(.next(.delayed)): .link(.next(.delayed(seconds: amount)))
    default: self
    }
  }

  /// The same event with the first book, or nil for a switch, which would have nothing to switch to.
  var onFirstBook: SimulatedEvent? {
    switch self {
    case .switchTo: nil
    case .openAndClose(let device, _): .openAndClose(device)
    case .finishDownload(let device, _): .finishDownload(device)
    case .markFinished(let device, _): .markFinished(device)
    case .markFinishedInPlace(let device, _): .markFinishedInPlace(device)
    case .reset(let device, _): .reset(device)
    case .read(let device, let percent, _): .read(device, percent: percent)
    case .finishReading(let device, _): .finishReading(device)
    case .resetReading(let device, _): .resetReading(device)
    case .stockClient(let write, _): .stockClient(write)
    case .watch(.listen(let seconds, _)): .watch(.listen(seconds: seconds))
    default: self
    }
  }
}

struct SimulatedScenario: Sendable, Equatable {
  /// One entry per device: whether it has the books downloaded.
  var downloaded: [Bool]
  var events: [SimulatedEvent]
  /// The titles are two episodes of one show, not two books.
  var isPodcast = false
  /// Beside the phones, numbered after them.
  var hasWatch = false
  /// The first phone and the Watch talk to each other.
  var hasLink = false

  var titles: [SimulatedBook] { isPodcast ? SimulatedBook.episodes : SimulatedBook.audiobooks }

  var source: String {
    let lines = events.map { "    .\($0)," }.joined(separator: "\n")
    return
      "SimulatedScenario(\n  downloaded: \(downloaded),\n  events: [\n\(lines)\n  ]\(isPodcast ? ",\n  isPodcast: true" : "")\(hasWatch ? ",\n  hasWatch: true" : "")\(hasLink ? ",\n  hasLink: true" : ""))"
      .replacingOccurrences(of: "SyncEngineTests.", with: "")
      .replacingOccurrences(of: "SimulatedRoute.", with: ".")
      .replacingOccurrences(of: "SimulatedFailure.", with: ".")
      .replacingOccurrences(of: "SimulatedEvent.StockWrite.", with: ".")
      .replacingOccurrences(of: "SimulatedEvent.Resolution.", with: ".")
      .replacingOccurrences(of: "SimulatedWatchEvent.", with: ".")
      .replacingOccurrences(of: "SimulatedLinkEvent.", with: ".")
      .replacingOccurrences(of: "SimulatedMessageFate.", with: ".")
  }
}

/// SplitMix64. The standard library's generator cannot be seeded.
struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}

extension SimulatedScenario {
  /// The whole history, chosen before the run starts. Nothing is random while it runs.
  init(seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    let devices = [1, 2, 2, 2, 3].randomElement(using: &random)!
    downloaded = (0..<devices).map { _ in Int.random(in: 0..<3, using: &random) == 0 }
    // Half stay on one book, so what one book can do is still searched as deeply.
    let books = Int.random(in: 1...2, using: &random)
    let count = Int.random(in: 6...24, using: &random)
    events = []
    var device = 0
    while events.count < count {
      // People stay on one device for a while, and a bad connection fails more than once.
      if Int.random(in: 0..<3, using: &random) == 0 { device = Int.random(in: 0..<devices, using: &random) }
      events += Self.burst(on: device, books: books, using: &random)
    }
    events.append(.settle)
  }

  /// One event and what usually comes with it.
  static func burst(
    on device: Int, books: Int, using random: inout SeededGenerator
  ) -> [SimulatedEvent] {
    let event = event(on: device, books: books, using: &random)
    switch event {
    case .switchTo where Int.random(in: 0..<4, using: &random) > 0:
      return [event, .listen(device, seconds: seconds(using: &random))]
    case .fail:
      return Array(repeating: event, count: Int.random(in: 1...3, using: &random))
    case .restartServer where Bool.random(using: &random):
      // A server coming back up answers some routes before others.
      let route = routes.randomElement(using: &random)!
      let failure = [SimulatedFailure.unreachable, .gatewayError(502)].randomElement(using: &random)!
      let failures = Array(
        repeating: SimulatedEvent.fail(device, route, failure), count: Int.random(in: 1...4, using: &random))
      return failures + [event, .listen(device, seconds: seconds(using: &random))]
    case .goOffline where Bool.random(using: &random):
      return [event, .wait(seconds: [130, 400, 7200].randomElement(using: &random)!)]
    case .changeSpeed where Bool.random(using: &random), .finishDownload where Bool.random(using: &random):
      // It matters most to a paused player whose saved place a pull has moved.
      let elsewhere = SimulatedEvent.stockClient(.position(place(using: &random)))
      return [.listen(device, seconds: seconds(using: &random)), .pause(device), elsewhere, .pull(device), event]
    default:
      return [event]
    }
  }

  private static func event(
    on device: Int, books: Int, using random: inout SeededGenerator
  ) -> SimulatedEvent {
    let book = books == 1 || Int.random(in: 0..<3, using: &random) > 0 ? 1 : 2
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<7 where books > 1: return .switchTo(device, book: Int.random(in: 1...books, using: &random))
    case 0..<22: return .listen(device, seconds: seconds(using: &random))
    case 22..<24: return .changeSpeed(device)
    case 24..<26: return .finishDownload(device, book: book)
    case 26..<30: return .seek(device, to: place(using: &random))
    case 30..<35: return .pause(device)
    case 35..<41: return .stop(device)
    case 41..<43: return .background(device)
    case 43..<45: return .foreground(device)
    case 45..<48: return .openAndClose(device, book: book)
    case 48..<51: return .markFinished(device, book: book)
    case 51..<58: return .reset(device, book: book)
    case 58..<64: return .goOffline(device)
    case 64..<70: return .comeOnline(device)
    case 70..<74: return .wait(seconds: [10, 130, 400, 7200, 200_000].randomElement(using: &random)!)
    case 74..<81: return .fail(device, routes.randomElement(using: &random)!, failure(using: &random))
    case 81..<84: return .pull(device)
    case 84..<87: return .relaunch(device)
    case 87..<89: return .resolve(device, SimulatedEvent.Resolution.allCases.randomElement(using: &random)!)
    case 89..<91: return .stockClient(.position(place(using: &random)), book: book)
    case 91..<93: return .stockClient(.position(0), book: book)
    case 93..<94: return .stockClient(.deleteRow, book: book)
    case 94..<99: return .restartServer
    default: return .settle
    }
  }

  private static let routes: [SimulatedRoute] = [
    .play, .sync, .sync, .sync, .close, .close, .localAll, .localAll, .session, .session, .progressRead,
    .progressWrite, .progressWrite, .progressWrite, .progressDelete, .progressDelete, .me,
  ]

  static func failure(using random: inout SeededGenerator) -> SimulatedFailure {
    let all: [SimulatedFailure] = [
      .unreachable, .replyLost, .replyLost, .gatewayError(502), .gatewayError(504), .refused(500), .refused(429),
      .killed(arrives: true), .killed(arrives: false),
    ]
    return all.randomElement(using: &random)!
  }

  static func seconds(using random: inout SeededGenerator) -> Int {
    let ranges = [1...20, 20...120, 120...600]
    return Int.random(in: ranges.randomElement(using: &random)!, using: &random)
  }

  static func place(using random: inout SeededGenerator) -> Int {
    let ranges = [0...0, 1...200, 200...7000, 200...7000, 7150...7199]
    return Int.random(in: ranges.randomElement(using: &random)!, using: &random)
  }
}
