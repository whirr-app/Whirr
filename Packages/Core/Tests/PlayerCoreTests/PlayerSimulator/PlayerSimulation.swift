@testable import PlayerCore

struct PlayerSimulationResult: Sendable, Equatable {
  var failure: PlayerFailure?
  var trace: [String]

  var report: String {
    "\(failure.map { "\($0.rule.rawValue): \($0.detail)" } ?? "clean")\n\(trace.suffix(60).joined(separator: "\n"))"
  }
}

/// A fault put into the engine's side of the simulation, to prove the rules catch it.
enum PlantedFault: Sendable {
  /// The engine never hears a pause.
  case pausesAreLost
}

/// Runs one history through a real `PlayerController` over the model engine.
@MainActor
final class PlayerSimulation {
  /// The setting for starting a timer again after a resume.
  static let restartWindow = 300.0

  let scenario: PlayerScenario
  let schedule = SimulatedSchedule()
  let engine: SimulatedAudioEngine
  let rules: PlayerRules
  let controller: PlayerController
  let renewer = SimulatedRenewer()
  private let stall: SimulatedDeadline
  private let heartbeat: SimulatedDeadline
  private var progress: AsyncStream<PlaybackProgressEvent>.Iterator
  private var lastSequence = 0
  /// Things on their way to the controller that are not engine events, oldest first.
  var inbox: [Inbound] = []
  var heldUntil = 0.0
  private let keepsTrace: Bool
  private(set) var trace: [String] = []

  // What the app remembers around the player.
  var interruptions = PlaybackInterruptionPolicy()
  var isStreaming = false
  var isTrimOn: Bool
  /// A stream paused before it recovered may be dead, so its next play opens it afresh.
  var pausedWhileWaiting = false
  private var isWaitingOnStream = false
  var lastSkip: PlayerSkipRange?
  var loads = 0
  private var isLoading = false

  enum Inbound {
    case stallDeadline(Int)
    case heartbeat(Int)
    case renewed(Bool)
    /// The engine's answer to positioning after an intro.
    case introAnswer(() -> Void)
    /// These belong to one load and are dropped after another.
    case ads(load: Int)
    case trim(load: Int)
    case advance(load: Int)
  }

  static func run(
    _ scenario: PlayerScenario, keepsTrace: Bool = true, fault: PlantedFault? = nil
  ) async -> PlayerSimulationResult {
    await PlayerSimulation(scenario, keepsTrace: keepsTrace, fault: fault).run()
  }

  private init(_ scenario: PlayerScenario, keepsTrace: Bool, fault: PlantedFault?) {
    self.scenario = scenario
    self.keepsTrace = keepsTrace
    isTrimOn = scenario.trim != .never
    rules = PlayerRules(scenario: scenario)
    engine = SimulatedAudioEngine(schedule: schedule)
    let relay = Relay()
    stall = SimulatedDeadline(schedule: schedule) { relay.receive?(.stallDeadline($0)) }
    heartbeat = SimulatedDeadline(schedule: schedule) { relay.receive?(.heartbeat($0)) }
    controller = PlayerController(
      engine: engine, clock: schedule.clock,
      preferences: SimulatedPreferences(
        smartRewind: scenario.smartRewind, restartWindow: scenario.restartsSleepTimer ? Self.restartWindow : 0),
      authorizationRenewer: renewer, stallScheduler: stall, heartbeatScheduler: heartbeat)
    progress = controller.progressEvents.makeAsyncIterator()
    relay.receive = { [weak self] in self?.inbox.append($0) }
    engine.onLoad = { [weak self] in self?.isLoading = true }
    engine.onIntroAnswer = { [weak self] in self?.inbox.append(.introAnswer($0)) }
    engine.losesPauses = fault == .pausesAreLost
    engine.player.onSound = { [weak self] sound in
      guard let self else { return }
      self.rules.hears(sound, state: self.controller.state, now: self.schedule.now)
    }
  }

  private final class Relay {
    var receive: ((Inbound) -> Void)?
  }

  private func run() async -> PlayerSimulationResult {
    for event in scenario.events where rules.failure == nil {
      note("— \(event)")
      await apply(event)
      await deliver()
    }
    engine.feed.finish()
    stall.feed.finish()
    heartbeat.feed.finish()
    renewer.finish()
    return PlayerSimulationResult(failure: rules.failure, trace: trace)
  }

  // MARK: - Time

  func advance(_ seconds: Double) async {
    let limit = schedule.now + seconds
    repeat { await deliver() } while rules.failure == nil && schedule.runNext(by: limit)
    engine.player.catchUp()
  }

  /// Hands the controller everything waiting for it, one at a time, unless its thread is busy.
  private func deliver() async {
    while rules.failure == nil, schedule.now >= heldUntil {
      if let event = engine.takeEvent() {
        await deliver(event)
      } else if inbox.isEmpty == false {
        await receive(inbox.removeFirst())
      } else {
        return
      }
    }
  }

  /// A report already on its way reaches the player before a move made after it. In the app only the
  /// one hop between two main-actor steps separates them (§7).
  func deliverReportsUnderWay() async {
    while engine.hasReportUnderWay, let event = engine.takeEvent() { await deliver(event) }
  }

  private func deliver(_ event: AudioEngineEvent) async {
    let isOld = event.generation != engine.generation
    var before = controller.state
    let isFileEnd = if case .trackFinished = event { true } else { false }
    await step("engine \(event)", isFileEnd: isFileEnd) { await self.engine.feed.deliver(event) }
    // An old event still steps a running timer, by design.
    guard isOld, before.sleepTimer.mode == .off else { return }
    before.sleepTimer = controller.state.sleepTimer
    if before != controller.state { rules.fail(.oldEventsAreInert, "\(event) changed the player") }
  }

  private func receive(_ inbound: Inbound) async {
    switch inbound {
    case .stallDeadline(let token): await step("stall deadline") { await self.stall.feed.deliver(token) }
    case .heartbeat(let token): await step("heartbeat") { await self.heartbeat.feed.deliver(token) }
    case .introAnswer(let answer):
      await step("intro answered") {
        answer()
        await Self.turn()
      }
    case .renewed(let works):
      if works { engine.renewCredentials() }
      await step("credential renewed: \(works)") {
        self.renewer.answer(works)
        await Self.turn()
      }
    case .ads(let load) where load == loads: await sendAds()
    case .trim(let load) where load == loads: await sendTrim()
    case .advance(let load) where load == loads:
      if let title = rules.title { await start((title + 1) % SimulatedTitle.all.count, at: 0) }
    case .ads, .trim, .advance: break
    }
  }

  /// Lets a task the controller has just started, or one just resumed, run on the main actor.
  private static func turn() async {
    for _ in 0..<4 { await Task { @MainActor in }.value }
  }

  // MARK: - Steps

  func send(_ intent: PlayerIntent, skip: Double? = nil, replacing: Int? = nil) async {
    await step("send \(intent)", skip: skip, replacing: replacing) { self.controller.send(intent) }
  }

  /// One thing reaching the controller, and the rules checked on what it did.
  private func step(
    _ name: @autoclosure () -> String, isFileEnd: Bool = false, skip: Double? = nil, replacing: Int? = nil,
    _ body: () async -> Void
  ) async {
    engine.player.catchUp()
    guard rules.failure == nil else { return }
    let before = controller.state
    isLoading = false
    await body()
    let events = await takeProgress()
    let after = controller.state
    if keepsTrace { note(Self.line(name(), after, events)) }
    follow(events)
    rules.check(
      .init(
        before: before, after: after, events: events, loads: isLoading, isFileEnd: isFileEnd,
        hasRunOut: engine.player.items.isEmpty, skip: skip, replacedTitle: replacing, now: schedule.now))
    if let works = renewer.takeRequest() {
      schedule.after(0.5) { [weak self] in self?.inbox.append(.renewed(works)) }
    }
  }

  /// Every report the step made. Reports are numbered, so none is waited for that is not coming.
  private func takeProgress() async -> [PlaybackProgressEvent] {
    var events: [PlaybackProgressEvent] = []
    while lastSequence < controller.reducer.sequence {
      var iterator = progress
      guard let event = await iterator.next(isolation: MainActor.shared) else { break }
      progress = iterator
      lastSequence = event.sequence
      events.append(event)
    }
    return events
  }

  /// What `PlaybackModel` takes from a report.
  private func follow(_ events: [PlaybackProgressEvent]) {
    for event in events {
      switch event.phase {
      case .paused, .ready: pausedWhileWaiting = pausedWhileWaiting || isWaitingOnStream
      case .playing, .idle, .ended: pausedWhileWaiting = false
      default: break
      }
      isWaitingOnStream = isStreaming && event.phase == .buffering
      if let skipped = event.skippedRange { lastSkip = skipped }
      if event.phase == .ended, event.endBehavior == .advanceQueue, scenario.advances {
        let load = loads
        schedule.after(0.05) { [weak self] in self?.inbox.append(.advance(load: load)) }
      }
    }
  }

  // MARK: - Trace

  func note(_ line: @autoclosure () -> String) {
    guard keepsTrace else { return }
    trace.append("\(Self.short(schedule.now - 1000)) \(line())")
  }

  private static func line(_ name: String, _ state: PlayerState, _ events: [PlaybackProgressEvent]) -> String {
    let reports = events.map { event in
      "\(event.phase)@\(short(event.currentTime))+\(short(event.listenedDelta))"
        + (event.sleepTimerExpiry == .expired ? " asleep" : "") + (event.skippedRange == nil ? "" : " skipped")
    }
    return "  \(name.prefix(110)) → \(state.phase)@\(short(state.globalPosition))"
      + "\(state.isPlaybackIntended ? "" : " unwanted") \(state.sleepTimer.mode) \(reports)"
  }

  private static func short(_ value: Double) -> String { "\((value * 1000).rounded() / 1000)" }
}

extension AudioEngineEvent {
  fileprivate var generation: Int {
    switch self {
    case .ready(let generation), .buffering(let generation), .trackFinished(let generation),
      .trimDeclined(let generation), .positionUpdated(let generation, _), .durationObserved(let generation, _),
      .failed(let generation, _):
      generation
    }
  }
}

struct SimulatedPreferences: PlaybackPreferences {
  let smartRewind: Bool
  let restartWindow: Double

  func loadRate() -> Double? { nil }
  func saveRate(_ rate: Double) {}
  func loadSmartRewindEnabled() -> Bool { smartRewind }
  func loadSleepTimerResumeGraceSeconds() -> Double { restartWindow }
}

/// Holds a request for a new credential until the simulation answers it.
@MainActor
final class SimulatedRenewer: StreamAuthorizationRenewing {
  /// Whether the next request will succeed.
  var works = true
  private var waiting: CheckedContinuation<Bool, Never>?
  private var isNew = false

  func renewStreamAuthorizationAndReconfigure() async -> Bool {
    waiting?.resume(returning: false)
    isNew = true
    return await withCheckedContinuation { waiting = $0 }
  }

  /// A request made since the last look, as whether it will succeed.
  func takeRequest() -> Bool? {
    defer { isNew = false }
    return isNew ? works : nil
  }

  func answer(_ works: Bool) {
    waiting?.resume(returning: works)
    waiting = nil
  }

  func finish() { answer(false) }
}
