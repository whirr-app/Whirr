/// SplitMix64, as the sync simulator has it. The standard library's generator cannot be seeded.
struct PlayerSeededGenerator: RandomNumberGenerator {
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

/// Which stages of the plan's §3 a history draws from. Each includes the ones before it.
enum PlayerSimulationStage: Int, Sendable {
  case transport = 1
  case sleep, system, podcasts
}

extension PlayerScenario {
  /// The whole history, chosen before the run starts. Nothing is random while it runs.
  init(seed: UInt64, stage: PlayerSimulationStage = .podcasts) {
    var random = PlayerSeededGenerator(seed: seed)
    self.init(events: [])
    isStreamed = Bool.random(using: &random)
    advances = Bool.random(using: &random)
    smartRewind = Int.random(in: 0..<4, using: &random) > 0
    if stage.rawValue >= PlayerSimulationStage.sleep.rawValue {
      restartsSleepTimer = Int.random(in: 0..<3, using: &random) == 0
    }
    if stage == .podcasts {
      ads = Self.arrival(using: &random)
      trim = Self.arrival(using: &random)
      isTrimPrepared = Int.random(in: 0..<6, using: &random) > 0
      if Int.random(in: 0..<3, using: &random) == 0 { intro = [10, 25, 70].randomElement(using: &random)! }
      if Int.random(in: 0..<3, using: &random) == 0 { outro = [5, 20, 60].randomElement(using: &random)! }
    }
    let count = Int.random(in: 4...22, using: &random)
    events = [Self.start(using: &random)]
    if Int.random(in: 0..<12, using: &random) == 0 { events.insert(.background, at: 0) }
    while events.count < count {
      events += Self.burst(stage: stage, using: &random)
    }
    events.append(.settle)
  }

  private static func arrival(using random: inout PlayerSeededGenerator) -> Arrival {
    [.never, .withLoad, .withLoad, .after(seconds: 1), .after(seconds: 5), .after(seconds: 70)]
      .randomElement(using: &random)!
  }

  private static func start(using random: inout PlayerSeededGenerator) -> PlayerEvent {
    .start(Int.random(in: 0..<4, using: &random), at: Bool.random(using: &random) ? 0 : place(using: &random))
  }

  /// One event and what usually comes with it. Half of them are followed straight away by another.
  private static func burst(
    stage: PlayerSimulationStage, using random: inout PlayerSeededGenerator
  ) -> [PlayerEvent] {
    let event = event(stage: stage, using: &random)
    var burst = [event]
    if case .hitch = event { burst.append(transport(using: &random)) }
    if case .skip = event {
      // People tap skip several times.
      burst += Array(repeating: event, count: Int.random(in: 0...3, using: &random))
    }
    if case .interruptionBegins = event, Int.random(in: 0..<4, using: &random) > 0 {
      burst += [wait(using: &random), .interruptionEnds(resume: Int.random(in: 0..<4, using: &random) > 0)]
    }
    if Int.random(in: 0..<3, using: &random) > 0 { burst.append(wait(using: &random)) }
    return burst
  }

  private static func event(
    stage: PlayerSimulationStage, using random: inout PlayerSeededGenerator
  ) -> PlayerEvent {
    let kind = Int.random(in: 0..<100, using: &random)
    if stage.rawValue >= PlayerSimulationStage.sleep.rawValue, kind < 14 { return sleep(using: &random) }
    if stage.rawValue >= PlayerSimulationStage.system.rawValue, (14..<22).contains(kind) {
      return [.interruptionBegins, .interruptionBegins, .interruptionEnds(resume: true), .outputLost]
        .randomElement(using: &random)!
    }
    if stage == .podcasts, (22..<30).contains(kind) {
      return [
        .undoSkip, .undoSkip, .trimSilences(true), .trimSilences(false), .stopAtChapterEnd(true),
        .stopAtChapterEnd(true), .stopAtChapterEnd(false),
      ].randomElement(using: &random)!
    }
    if (30..<48).contains(kind) { return trouble(using: &random) }
    return transport(using: &random)
  }

  private static func transport(using random: inout PlayerSeededGenerator) -> PlayerEvent {
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<10: start(using: &random)
    case 10..<13: .openPaused(Int.random(in: 0..<4, using: &random), at: place(using: &random))
    case 13..<28: .play
    case 28..<42: .pause
    case 42..<48: .toggle
    case 48..<51: .stop
    case 51..<64: .seek(to: place(using: &random))
    case 64..<80: .skip(by: [-30, -15, 15, 30, 30].randomElement(using: &random)!)
    case 80..<86: .nextChapter
    case 86..<92: .previousChapter
    default: .speed(percent: [50, 100, 125, 150, 200, 300].randomElement(using: &random)!)
    }
  }

  private static func trouble(using random: inout PlayerSeededGenerator) -> PlayerEvent {
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<25: .networkLost
    case 25..<45: .networkBack
    case 45..<53: .refuseStream(renews: Bool.random(using: &random))
    case 53..<57: .engineFails
    case 57..<62: .retry
    case 62..<68: .mediaServicesReset
    case 68..<74: .downloadFinishes
    case 74..<80: .background
    case 80..<85: .foreground
    default: .hitch(milliseconds: [3, 20, 120, 400].randomElement(using: &random)!)
    }
  }

  private static func sleep(using random: inout PlayerSeededGenerator) -> PlayerEvent {
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<35: .sleepIn(seconds: [5, 20, 60, 300].randomElement(using: &random)!)
    case 35..<50: .sleepAtClock(seconds: [10, 60, 300].randomElement(using: &random)!)
    case 50..<68: .sleepAfterChapters(Int.random(in: 1...3, using: &random))
    case 68..<78: .sleepAtEnd
    case 78..<90: .extendSleep(seconds: 60)
    default: .cancelSleep
    }
  }

  private static func wait(using random: inout PlayerSeededGenerator) -> PlayerEvent {
    let ranges = [1...30, 30...600, 600...5000, 5000...30_000, 30_000...120_000]
    return .wait(milliseconds: Int.random(in: ranges.randomElement(using: &random)!, using: &random))
  }

  private static func place(using random: inout PlayerSeededGenerator) -> Int {
    let ranges = [0...5, 5...100, 100...240, 190...205, 230...300, 340...360, 580...600]
    return Int.random(in: ranges.randomElement(using: &random)!, using: &random)
  }
}
