@testable import PlayerCore

/// Mirrors `AVQueuePlayerAudioEngine` and `EnginePositionObserver` over `SimulatedQueuePlayer`,
/// line for line where it matters. A change there needs the same change here.
@MainActor
final class SimulatedAudioEngine: AudioEngine {
  let feed = SimulatedFeed<AudioEngineEvent>()
  let player: SimulatedQueuePlayer
  /// Events the adapter has yielded and the controller has not yet been given, oldest first.
  private(set) var outbox: [AudioEngineEvent] = []
  /// Called at each load.
  var onLoad: (() -> Void)?
  /// Carries the answer to `positionAfterIntro` to the controller.
  var onIntroAnswer: ((@escaping () -> Void) -> Void)?
  /// A planted fault.
  var losesPauses = false

  private let schedule: SimulatedSchedule
  private var resources: [SimulatedPlayerItem.Resource] = []
  private var isTrimPrepared = false
  private var version = 0
  private var tickInterval = 0.5

  private(set) var generation = 0
  private(set) var currentItem: SimulatedPlayerItem?
  private var lookahead: SimulatedPlayerItem?
  private(set) var isPlaybackRequested = false
  private var lastBuffering: Bool?
  private var positioning: (generation: Int, target: Double, origin: Double?)?
  private var positioningRequest = 0
  private var lastKnownClock: Double?
  private(set) var rate = 1.0
  private var transportRequest = 0
  /// Asking the system for the audio session, off the main thread.
  private static let handshake = 0.02

  init(schedule: SimulatedSchedule) {
    self.schedule = schedule
    player = SimulatedQueuePlayer(schedule: schedule)
    player.onStatusChange = { [weak self] in self?.bufferingChanged($0) }
    player.onTick = { [weak self] in self?.periodicTime($0) }
  }

  var events: AsyncStream<AudioEngineEvent> { feed.stream }

  var hasReportUnderWay: Bool {
    outbox.contains { if case .positionUpdated = $0 { true } else { false } }
  }

  func takeEvent() -> AudioEngineEvent? { outbox.isEmpty ? nil : outbox.removeFirst() }

  // MARK: - What the app does around the engine

  /// Fresh credentials and addresses for every file of a title, as a new session supplies.
  func configure(title: Int, isStreamed: Bool, isTrimPrepared: Bool) {
    version += 1
    self.isTrimPrepared = isTrimPrepared
    resources = SimulatedTitle.all[title].files.indices.map {
      .init(title: title, file: $0, isStreamed: isStreamed, version: isStreamed ? version : 0)
    }
    if let lookahead, resources.contains(lookahead.resource) == false || lookahead.isUnusable { discardLookahead() }
  }

  /// The same files with a renewed credential.
  func renewCredentials() {
    guard let first = resources.first else { return }
    configure(title: first.title, isStreamed: first.isStreamed, isTrimPrepared: isTrimPrepared)
  }

  func setForeground(_ isForeground: Bool) {
    tickInterval = isForeground ? 0.5 : 2
    if player.tickInterval != nil { player.tickInterval = tickInterval }
  }

  func resetMediaServices() {
    let hadItem = currentItem != nil
    isPlaybackRequested = false
    transportRequest += 1
    lastBuffering = nil
    positioning = nil
    player.tickInterval = nil
    tearDown()
    player.replaceAfterReset()
    if hadItem { emit(.failed(generation: generation, .mediaServicesReset)) }
  }

  // MARK: - AudioEngine

  func load(track: PlaybackTrack, localOffset: Double, rate: Double, generation: Int, trim: PlayerTrimMap?) {
    player.setBoundary(nil)
    self.rate = rate
    lastBuffering = nil
    guard let resource = resources.first(where: { $0.file == track.index }) else {
      self.generation = generation
      emit(.failed(generation: generation, AudioEngineFailure(isRecoverable: false, message: "no resource")))
      return
    }
    let prepared = isTrimPrepared ? trim : nil
    if let front = player.items.first, front.resource == resource, front.trim == prepared, front.isUnusable == false {
      reuse(front, localOffset: localOffset, generation: generation)
    } else {
      replaceQueue(resource, trim: prepared, localOffset: localOffset, generation: generation)
    }
    if trim != nil, prepared == nil { emit(.trimDeclined(generation: generation)) }
    onLoad?()
  }

  func play() {
    isPlaybackRequested = true
    transportRequest += 1
    let request = transportRequest
    schedule.after(Self.handshake) { [weak self] in
      guard let self, request == self.transportRequest else { return }
      self.player.setRate(self.rate)
    }
  }

  func resumeIfRunning() {
    guard player.rate != 0 else { return }
    play()
  }

  func pause() {
    if losesPauses { return }
    isPlaybackRequested = false
    transportRequest += 1
    player.setRate(0)
  }

  func seek(toLocalOffset offset: Double) {
    guard let item = currentItem else { return }
    let generation = generation
    seek(item, to: Self.seekTime(played(offset, in: item)), generation: generation, origin: lastKnownClock)
  }

  func positionAfterIntro(at offset: Double, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
    guard let item = currentItem else { return completion(false) }
    let target = Self.seekTime(played(offset, in: item))
    player.seek(item, to: target) { [weak self] landed in
      if landed, let self, self.currentItem === item { self.lastKnownClock = target }
      self?.onIntroAnswer? { completion(landed) }
    }
  }

  func setRate(_ rate: Double) {
    self.rate = rate
    if player.rate != 0 { player.setRate(rate) }
  }

  func setVolume(_ volume: Double) { player.volume = volume }

  func setBoundary(atLocalOffset offset: Double?) {
    guard let offset, currentItem != nil else { return player.setBoundary(nil) }
    let armed = generation
    let target = currentItem?.trim?.playedTime(forSource: offset) ?? offset
    player.setBoundary(Self.seekTime(target)) { [weak self] clock in
      guard let self, armed == self.generation else { return }
      self.periodicTime(clock)
    }
  }

  func stop() {
    isPlaybackRequested = false
    transportRequest += 1
    lastBuffering = nil
    positioning = nil
    tearDown()
    player.setRate(0)
    player.removeAll()
    player.tickInterval = nil
    player.setBoundary(nil)
  }

  // MARK: - Loading

  private func reuse(_ item: SimulatedPlayerItem, localOffset: Double, generation: Int) {
    let isReplay = currentItem === item
    if let currentItem, isReplay == false { unwire(currentItem) }
    if isReplay == false { lastKnownClock = nil }
    if lookahead === item { lookahead = nil }
    currentItem = item
    self.generation = generation
    wire(item, generation: generation)
    if player.rate != 0 { player.setRate(rate) }
    ensureLookahead(after: item.resource.file)
    if localOffset > 0 || isReplay {
      seekToLoadedOffset(item, localOffset: localOffset, generation: generation)
    } else {
      positioning = nil
      emitReady(of: item, generation: generation)
    }
  }

  private func replaceQueue(
    _ resource: SimulatedPlayerItem.Resource, trim: PlayerTrimMap?, localOffset: Double, generation: Int
  ) {
    tearDown()
    player.removeAll()
    self.generation = generation
    let item = makeItem(resource, trim: trim)
    lastKnownClock = nil
    currentItem = item
    wire(item, generation: generation)
    player.insert(item)
    if player.rate != 0 { player.setRate(rate) }
    if localOffset > 0 {
      seekToLoadedOffset(item, localOffset: localOffset, generation: generation)
    } else {
      positioning = nil
    }
    ensureLookahead(after: resource.file)
    if player.tickInterval == nil { player.tickInterval = tickInterval }
  }

  private func seekToLoadedOffset(_ item: SimulatedPlayerItem, localOffset: Double, generation: Int) {
    seek(item, to: Self.seekTime(played(localOffset, in: item)), generation: generation, origin: lastKnownClock)
  }

  private func seek(_ item: SimulatedPlayerItem, to target: Double, generation: Int, origin: Double?) {
    positioning = (generation, target, origin)
    positioningRequest += 1
    let request = positioningRequest
    player.seek(item, to: target) { [weak self] _ in
      guard let self, request == self.positioningRequest else { return }
      if self.positioning?.generation == generation {
        self.positioning = nil
        self.lastKnownClock = target
      }
      self.emitReady(of: item, generation: generation)
    }
  }

  private func makeItem(_ resource: SimulatedPlayerItem.Resource, trim: PlayerTrimMap?) -> SimulatedPlayerItem {
    let real = SimulatedTitle.all[resource.title].files[resource.file].real
    return SimulatedPlayerItem(resource: resource, trim: trim, realLength: real)
  }

  private func ensureLookahead(after file: Int) {
    guard let next = resources.first(where: { $0.file == file + 1 }) else { return }
    if let lookahead {
      guard lookahead.resource != next || lookahead.isUnusable else { return }
      discardLookahead()
    }
    let item = makeItem(next, trim: nil)
    player.insert(item)
    lookahead = item
  }

  private func discardLookahead() {
    guard let lookahead else { return }
    unwire(lookahead)
    player.remove(lookahead)
    self.lookahead = nil
  }

  private func tearDown() {
    if let currentItem { unwire(currentItem) }
    if let lookahead { unwire(lookahead) }
    currentItem = nil
    lookahead = nil
  }

  private func wire(_ item: SimulatedPlayerItem, generation: Int) {
    item.onReady = { [weak self] in self?.emitReady(of: item, generation: generation) }
    item.onEnd = { [weak self] in
      guard let self, generation == self.generation else { return }
      self.emit(.trackFinished(generation: generation))
    }
    item.onFailed = { [weak self] failure in
      guard let self, generation == self.generation else { return }
      self.emit(.failed(generation: generation, failure))
    }
  }

  private func unwire(_ item: SimulatedPlayerItem) {
    item.onReady = nil
    item.onEnd = nil
    item.onFailed = nil
  }

  // MARK: - Reporting

  private func emitReady(of item: SimulatedPlayerItem, generation: Int) {
    guard generation == self.generation, item.isReady else { return }
    let length = item.trim?.sourceTime(forPlayed: item.length) ?? item.length
    emit(.durationObserved(generation: generation, localDuration: length))
    emit(.ready(generation: generation))
    if isPlaybackRequested, lastBuffering == true, item.resource.isStreamed { emit(.buffering(generation: generation)) }
  }

  private func bufferingChanged(_ isBuffering: Bool) {
    guard let currentItem, lastBuffering != isBuffering else { return }
    lastBuffering = isBuffering
    if isBuffering {
      emit(.buffering(generation: generation))
    } else {
      emitReady(of: currentItem, generation: generation)
    }
  }

  private func periodicTime(_ clock: Double) {
    guard isPlaybackRequested, let currentItem else { return }
    if let positioning, positioning.generation == generation {
      guard (-0.5...15).contains(clock - positioning.target) else { return }
      if let origin = positioning.origin, origin > positioning.target,
        (origin - min(0.5, (origin - positioning.target) / 2)..<origin + 5).contains(clock)
      {
        return
      }
      self.positioning = nil
      emitReady(of: currentItem, generation: generation)
    }
    lastKnownClock = clock
    emit(
      .positionUpdated(
        generation: generation, localOffset: currentItem.trim?.sourceTime(forPlayed: clock) ?? clock))
  }

  private func emit(_ event: AudioEngineEvent) { outbox.append(event) }

  private func played(_ offset: Double, in item: SimulatedPlayerItem) -> Double {
    item.trim?.playedTime(forSource: offset) ?? offset
  }

  /// Seek targets round up to the adapter's timescale.
  private static func seekTime(_ offset: Double) -> Double { (offset * 600).rounded(.up) / 600 }
}
