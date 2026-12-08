import Foundation
import SyncEngine
import Synchronization
import Testing

@testable import Whirr

/// The outbox drains when the server stops being known-unreachable. The sequences below are the
/// ones `ServerReachabilityMonitor` publishes: a returning path takes `.unreachable(.noNetworkPath)`
/// to `.unknown`, and a response or probe takes a proven outage to `.reachable`.
@Suite("Outbox reachability drain trigger")
struct OutboxReachabilityDrainTriggerTests {
  private static let since = Date(timeIntervalSince1970: 1_000)
  private static let noPath = ServerReachability.unreachable(.noNetworkPath, since: since)
  private static let serverDown = ServerReachability.unreachable(.serverUnreachable, since: since)

  private func recoveries(for states: [ServerReachability]) async -> Int {
    let (stream, continuation) = AsyncStream<ServerReachability>.makeStream()
    for state in states { continuation.yield(state) }
    continuation.finish()
    let count = Mutex(0)
    await OutboxReachabilityDrainTrigger.run(changes: stream) { count.withLock { $0 += 1 } }
    return count.withLock { $0 }
  }

  @Test("a returning network path drains once")
  func pathReturns() async {
    #expect(await recoveries(for: [.unknown, Self.noPath, .unknown]) == 1)
  }

  @Test("a proven outage ending on a probe or response drains once")
  func outageEnds() async {
    #expect(await recoveries(for: [.reachable, Self.serverDown, .reachable]) == 1)
  }

  @Test("subscribing while unreachable and then recovering drains once")
  func seededUnreachable() async {
    #expect(await recoveries(for: [Self.noPath, .unknown]) == 1)
  }

  @Test("the initial replay, and losing an already-known state, never drain")
  func nonRecoveries() async {
    #expect(await recoveries(for: [.unknown]) == 0)
    #expect(await recoveries(for: [.reachable, .unknown, .reachable]) == 0)
    #expect(await recoveries(for: [.unknown, Self.noPath, Self.serverDown]) == 0)
  }

  @Test("each separate recovery drains")
  func flaps() async {
    #expect(await recoveries(for: [.unknown, Self.noPath, .unknown, Self.noPath, .reachable]) == 2)
  }

  @Test("a cancelled subscription no longer drains")
  func cancelled() async {
    let (stream, continuation) = AsyncStream<ServerReachability>.makeStream()
    let count = Mutex(0)
    let task = Task { await OutboxReachabilityDrainTrigger.run(changes: stream) { count.withLock { $0 += 1 } } }
    task.cancel()
    await task.value
    continuation.yield(Self.noPath)
    continuation.yield(.unknown)
    continuation.finish()
    #expect(count.withLock { $0 } == 0)
  }

  @Test("a recovery runs the keyed drain and then local-all")
  func drainOrder() async {
    let (stream, continuation) = AsyncStream<ServerReachability>.makeStream()
    let (calls, callsContinuation) = AsyncStream<String>.makeStream()
    let task = OutboxReachabilityDrainTrigger.start(
      changes: stream,
      drainOutbox: { callsContinuation.yield("keyed") },
      drainLocalSessionUploads: {
        callsContinuation.yield("local-all")
        callsContinuation.finish()
      })
    continuation.yield(Self.noPath)
    continuation.yield(.unknown)

    var order: [String] = []
    for await call in calls { order.append(call) }
    task.cancel()
    #expect(order == ["keyed", "local-all"])
  }
}
