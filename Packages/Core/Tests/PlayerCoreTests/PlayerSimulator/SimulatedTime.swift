@testable import PlayerCore

/// The simulation's only clock. The device never sleeps, so both readings are one.
final class SimulatedClock: PlaybackClock, @unchecked Sendable {
  fileprivate(set) var time: Double = 1000

  func now() -> Double { time }
}

/// Everything that will happen later, in order. Ties run in the order they were scheduled, so one
/// history always runs one way.
@MainActor
final class SimulatedSchedule {
  let clock = SimulatedClock()
  private var entries: [(time: Double, id: Int, action: () -> Void)] = []
  private var nextID = 0

  var now: Double { clock.time }

  @discardableResult
  func after(_ seconds: Double, _ action: @escaping () -> Void) -> Int {
    nextID += 1
    entries.append((now + max(0, seconds), nextID, action))
    return nextID
  }

  func cancel(_ id: Int?) {
    guard let id else { return }
    entries.removeAll { $0.id == id }
  }

  /// Moves to the next thing due by `limit` and runs it, or moves to `limit` and answers false.
  func runNext(by limit: Double) -> Bool {
    guard
      let index = entries.indices.min(by: { (entries[$0].time, entries[$0].id) < (entries[$1].time, entries[$1].id) }),
      entries[index].time <= limit
    else {
      clock.time = max(clock.time, limit)
      return false
    }
    let entry = entries.remove(at: index)
    clock.time = max(clock.time, entry.time)
    entry.action()
    return true
  }
}

/// A stream whose consumer proves it has finished with one element by asking for the next, so a
/// delivery returns once the controller has fully handled it. No polling, no yields.
@MainActor
final class SimulatedFeed<Element: Sendable> {
  private var consumer: CheckedContinuation<Element?, Never>?
  private var driver: CheckedContinuation<Void, Never>?
  private var isFinished = false

  private(set) lazy var stream = AsyncStream<Element>(unfolding: { [weak self] in await self?.next() })

  private func next() async -> Element? {
    if isFinished { return nil }
    driver?.resume()
    driver = nil
    return await withCheckedContinuation { consumer = $0 }
  }

  func deliver(_ element: Element) async {
    if consumer == nil { await withCheckedContinuation { driver = $0 } }
    let waiting = consumer
    consumer = nil
    await withCheckedContinuation {
      driver = $0
      waiting?.resume(returning: element)
    }
  }

  /// Ends the consumer's loop. The feed must be idle.
  func finish() {
    isFinished = true
    consumer?.resume(returning: nil)
    consumer = nil
  }
}

/// The stall deadline and the heartbeat, in simulated time.
@MainActor
final class SimulatedDeadline: PlayerStallScheduling {
  let feed = SimulatedFeed<Int>()
  private let schedule: SimulatedSchedule
  private let deliver: (Int) -> Void
  private var pending: Int?

  /// `deliver` receives a token at its deadline and is expected to pass it to `feed`.
  init(schedule: SimulatedSchedule, deliver: @escaping (Int) -> Void) {
    self.schedule = schedule
    self.deliver = deliver
  }

  var timeouts: AsyncStream<Int> { feed.stream }

  func schedule(after seconds: Double, token: Int) {
    cancel()
    pending = schedule.after(seconds) { [weak self] in
      self?.pending = nil
      self?.deliver(token)
    }
  }

  func cancel() {
    schedule.cancel(pending)
    pending = nil
  }
}
