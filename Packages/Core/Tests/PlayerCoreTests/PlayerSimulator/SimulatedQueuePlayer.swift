@testable import PlayerCore

/// One file in the queue. Its clock runs in played time, like a trimmed composition's.
@MainActor
final class SimulatedPlayerItem {
  /// What the app would compare to decide whether a queued file is the one it wants.
  struct Resource: Equatable {
    let title: Int
    let file: Int
    let isStreamed: Bool
    /// Renewed credentials and fresh sessions make a different resource of the same file.
    let version: Int
  }

  let resource: Resource
  let trim: PlayerTrimMap?
  /// The file's length on this item's clock.
  let length: Double
  var clock: Double = 0
  var isReady = false
  var isUnusable = false
  var seek: Seek?
  /// How far a stream has loaded, once the network has gone.
  var loadedUntil = Double.infinity

  var onReady: (() -> Void)?
  var onEnd: (() -> Void)?
  var onFailed: ((AudioEngineFailure) -> Void)?

  struct Seek {
    let target: Double
    let completion: (Bool) -> Void
    var landing: Int?
  }

  init(resource: Resource, trim: PlayerTrimMap?, realLength: Double) {
    self.resource = resource
    self.trim = trim
    length = trim?.playedTime(forSource: realLength) ?? realLength
  }
}

/// A stretch of audio that came out of the speaker, in the title's own time.
struct SimulatedSound {
  let resource: SimulatedPlayerItem.Resource
  let from: Double
  let to: Double
  let seconds: Double
  let rate: Double
  let volume: Double
  let trim: PlayerTrimMap?
  /// A seek has been asked for and has not landed: this is the old place running on.
  let isBeforeSeekLanded: Bool
}

/// The model of `AVQueuePlayer`: a queue, a rate, and audio that takes time to load, seek and run
/// out.
@MainActor
final class SimulatedQueuePlayer {
  private let schedule: SimulatedSchedule
  private(set) var items: [SimulatedPlayerItem] = []
  private(set) var rate: Double = 0
  var volume: Double = 1
  private(set) var isNetworkUp = true

  /// `timeControlStatus`, reported on every change as whether it is waiting.
  var onStatusChange: ((Bool) -> Void)?
  /// The periodic observer's callback, on the front item's clock.
  var onTick: ((Double) -> Void)?
  var onSound: ((SimulatedSound) -> Void)?
  var tickInterval: Double? { didSet { replan() } }
  private var boundary: (offset: Double, report: (Double) -> Void)?

  private enum Status { case paused, waiting, playing }
  private var status = Status.paused
  private var movedAt: Double
  private var nextMove: Int?

  private static let localLoad = 0.02
  private static let streamLoad = 0.4
  private static let localSeek = 0.03
  private static let streamSeek = 0.3
  /// How much of a stream is in hand when the network goes, on the item's clock.
  private static let bufferedAhead = 10.0

  init(schedule: SimulatedSchedule) {
    self.schedule = schedule
    movedAt = schedule.now
  }

  // MARK: - What the adapter asks

  func insert(_ item: SimulatedPlayerItem) {
    move()
    items.append(item)
    schedule.after(item.resource.isStreamed ? Self.streamLoad : Self.localLoad) { [weak self, weak item] in
      guard let self, let item else { return }
      self.finishLoading(item)
    }
    replan()
  }

  func removeAll() {
    move()
    for item in items { cancelSeek(of: item) }
    items = []
    replan()
  }

  func remove(_ item: SimulatedPlayerItem) {
    move()
    items.removeAll { $0 === item }
    replan()
  }

  func setRate(_ newRate: Double) {
    move()
    rate = newRate
    replan()
  }

  func setBoundary(_ offset: Double?, report: @escaping (Double) -> Void = { _ in }) {
    move()
    boundary = offset.map { ($0, report) }
    replan()
  }

  func seek(_ item: SimulatedPlayerItem, to target: Double, completion: @escaping (Bool) -> Void) {
    move()
    cancelSeek(of: item)
    item.seek = .init(target: target, completion: completion)
    planLanding(of: item)
    replan()
  }

  // MARK: - What happens to it

  func setNetwork(up: Bool) {
    guard up != isNetworkUp else { return }
    move()
    isNetworkUp = up
    for item in items where item.resource.isStreamed {
      item.loadedUntil = up ? .infinity : item.clock + (item.isReady ? Self.bufferedAhead : 0)
      if up, item.isReady == false {
        schedule.after(Self.streamLoad) { [weak self, weak item] in
          guard let self, let item else { return }
          self.finishLoading(item)
        }
      } else if up {
        planLanding(of: item)
      }
    }
    replan()
  }

  func failFront(_ failure: AudioEngineFailure) {
    guard let front = items.first, front.isUnusable == false else { return }
    move()
    front.isUnusable = true
    front.isReady = false
    replan()
    front.onFailed?(failure)
  }

  /// The player is gone, and everything it held.
  func replaceAfterReset() {
    removeAll()
    boundary = nil
    rate = 0
    volume = 1
    replan()
  }

  private func finishLoading(_ item: SimulatedPlayerItem) {
    guard item.isReady == false, item.isUnusable == false, item.resource.isStreamed == false || isNetworkUp else {
      return
    }
    move()
    item.isReady = true
    item.onReady?()
    planLanding(of: item)
    replan()
  }

  private func cancelSeek(of item: SimulatedPlayerItem) {
    guard let seek = item.seek else { return }
    schedule.cancel(seek.landing)
    item.seek = nil
    seek.completion(false)
  }

  private func planLanding(of item: SimulatedPlayerItem) {
    guard let seek = item.seek, seek.landing == nil, item.isReady else { return }
    if item.resource.isStreamed, isNetworkUp == false,
      seek.target < item.clock || seek.target > item.loadedUntil
    {
      return
    }
    item.seek?.landing = schedule.after(item.resource.isStreamed ? Self.streamSeek : Self.localSeek) {
      [weak self, weak item] in
      guard let self, let item else { return }
      self.land(item)
    }
  }

  private func land(_ item: SimulatedPlayerItem) {
    guard let seek = item.seek else { return }
    move()
    item.seek = nil
    item.clock = min(seek.target, item.length)
    let isFront = items.first === item
    // Local files confirm the seek before the jump is reported, streams after, so both orders run.
    if item.resource.isStreamed, isFront { onTick?(item.clock) }
    seek.completion(true)
    if item.resource.isStreamed == false, isFront, items.first === item { onTick?(item.clock) }
    replan()
  }

  // MARK: - Moving

  private var isWaiting: Bool {
    guard rate > 0, let front = items.first else { return false }
    if front.isReady == false { return true }
    return front.resource.isStreamed && (front.seek != nil || front.clock >= front.loadedUntil)
  }

  /// A failed file neither plays nor waits.
  private var canPlay: Bool { rate > 0 && items.first?.isUnusable == false }

  var isSounding: Bool { canPlay && isWaiting == false }

  func catchUp() { move() }

  /// Brings the front item's clock up to now and says what was heard.
  private func move() {
    let seconds = schedule.now - movedAt
    movedAt = schedule.now
    guard status == .playing, seconds > 0, let front = items.first else { return }
    advance(front, to: min(front.clock + seconds * rate, front.length), seconds: seconds)
  }

  private func advance(_ item: SimulatedPlayerItem, to clock: Double, seconds: Double) {
    func source(_ played: Double) -> Double { item.trim?.sourceTime(forPlayed: played) ?? played }
    let start = item.clock
    item.clock = clock
    onSound?(
      SimulatedSound(
        resource: item.resource, from: source(start), to: source(clock), seconds: seconds, rate: rate,
        volume: volume, trim: item.trim, isBeforeSeekLanded: item.seek != nil))
  }

  /// Decides the next thing the running audio will reach, and reports a change of status.
  private func replan() {
    schedule.cancel(nextMove)
    nextMove = nil
    let was = status
    status = canPlay == false ? .paused : isWaiting ? .waiting : .playing
    if status == .playing, let front = items.first { planMove(of: front) }
    guard status != was else { return }
    if status == .playing, let front = items.first { onTick?(front.clock) }
    onStatusChange?(status == .waiting)
  }

  private enum Reached { case tick, boundary, end, starved }

  private func planMove(of front: SimulatedPlayerItem) {
    var next: (Double, Reached) = (front.length, .end)
    if front.resource.isStreamed, front.loadedUntil < next.0 { next = (front.loadedUntil, .starved) }
    if let offset = boundary?.offset, offset > front.clock + 1e-9, offset < next.0 { next = (offset, .boundary) }
    if let interval = tickInterval {
      let tick = ((front.clock + 1e-6) / interval).rounded(.down) * interval + interval
      if tick < next.0 { next = (tick, .tick) }
    }
    nextMove = schedule.after((next.0 - front.clock) / rate) { [weak self, weak front] in
      guard let self, let front else { return }
      self.reach(next.0, next.1, on: front)
    }
  }

  private func reach(_ clock: Double, _ reached: Reached, on front: SimulatedPlayerItem) {
    let seconds = schedule.now - movedAt
    movedAt = schedule.now
    nextMove = nil
    // Exactly the edge, not a rounding of it.
    advance(front, to: max(front.clock, clock), seconds: seconds)
    switch reached {
    case .tick: onTick?(front.clock)
    case .boundary:
      let report = boundary?.report
      boundary = nil
      report?(front.clock)
    case .starved: break
    case .end:
      items.removeFirst()
      // The next file is already running when the end of this one is reported.
      if let next = items.first { onTick?(next.clock) } else { rate = 0 }
      schedule.after(0.002) { front.onEnd?() }
      cancelSeek(of: front)
    }
    replan()
  }
}
