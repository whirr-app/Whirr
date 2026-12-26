import Foundation

/// Two books of two files each, 100 s and 150 s long.
enum SimulatedBook: String, CaseIterable, Sendable {
  case a, b

  var itemID: String { "book-\(rawValue)" }
  static let fileDurations: [Double] = [100, 150]
  static let duration = 250.0
  /// Listening stops short of the end: what an ending does is another simulator's subject.
  static let lastPlace = 240.0
}

/// Where a switch to the finished download is held.
enum PromotionHoldPoint: String, CaseIterable, Sendable {
  /// Before the coordinator closes the streamed session.
  case beforeSessionChanges
  /// After it opened the local session and before the player hears.
  case afterSessionChanges
}

enum PromotionEvent: Equatable, Sendable {
  case play(SimulatedBook)
  case pause
  case resume
  case listen(Int)
  /// The seek stays outstanding until `audioReady`.
  case seek(Int)
  /// The engine has loaded, or has finished seeking.
  case audioReady
  /// The stream runs dry until the player gives up on it.
  case stall
  case finishDownload(SimulatedBook)
  /// The database observation reports what it last reported, once more.
  case repeatNotice(SimulatedBook)
  case removeDownload(SimulatedBook)
  case hold(PromotionHoldPoint)
  case release
}

struct PromotionScenario: Equatable, Sendable {
  var events: [PromotionEvent]

  var source: String { "[\n" + events.map { "  .\($0),\n" }.joined() + "]" }
}

extension PromotionScenario {
  init(seed: UInt64) {
    var random = PromotionRandom(state: seed)
    var events: [PromotionEvent] = [.play(.a), .audioReady]
    let count = Int.random(in: 8...26, using: &random)
    while events.count < count { events += Self.step(using: &random) }
    self.init(events: events)
  }

  /// Most steps are single actions. A third are a held switch with something under it, which chance
  /// alone would seldom arrange.
  private static func step(using random: inout PromotionRandom) -> [PromotionEvent] {
    guard Int.random(in: 0..<3, using: &random) == 0 else { return [action(using: &random)] }
    let point = PromotionHoldPoint.allCases.randomElement(using: &random)!
    let book: SimulatedBook = Int.random(in: 0..<5, using: &random) == 0 ? .b : .a
    let under = (0..<Int.random(in: 1...4, using: &random)).map { _ in action(using: &random) }
    return [.removeDownload(book), .play(book), .audioReady, .hold(point), .finishDownload(book)] + under + [.release]
  }

  private static func action(using random: inout PromotionRandom) -> PromotionEvent {
    let book: SimulatedBook = Int.random(in: 0..<4, using: &random) == 0 ? .b : .a
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<18: return .listen(Int.random(in: 1...12, using: &random) * 10)
    case 18..<36: return .audioReady
    case 36..<48: return .seek(Int.random(in: 0...23, using: &random) * 10)
    case 48..<57: return .pause
    case 57..<67: return .resume
    case 67..<75: return .stall
    case 75..<83: return .finishDownload(book)
    case 83..<87: return .repeatNotice(book)
    case 87..<93: return .removeDownload(book)
    default: return .play(book)
    }
  }
}

/// SplitMix64, so that a seed always means the same history.
struct PromotionRandom: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
