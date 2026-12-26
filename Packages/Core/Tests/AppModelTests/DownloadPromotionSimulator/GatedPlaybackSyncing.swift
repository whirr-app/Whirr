import Foundation
import Persistence
import SyncEngine
import TestSupport

/// Counts work that has left the main actor, so a history knows when it has all come back.
final class OutstandingWork: Sendable {
  private let count = Locked(0)
  var isIdle: Bool { count.value == 0 }

  func track<Value: Sendable>(
    isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Value
  ) async rethrows -> Value {
    count.withValue { $0 += 1 }
    defer { count.withValue { $0 -= 1 } }
    return try await work()
  }
}

/// Something wrong on purpose, to prove that a rule can fail.
enum PromotionPlantedFault: Sendable {
  /// A play from before the switch reaches the engine after it, and is taken back at once.
  case stalePlay
  /// A removal waits its turn, then closes only what was loaded when it was asked for.
  case removalOverlooksAWaitingStart
}

/// Stands where the App's `StreamConfiguringPlaybackSyncing` does: forwards to the real coordinator,
/// gives the engine its addresses, and holds a switch where the scenario asks. The coordinator takes
/// starts, stops, switches and reports strictly in turn, so those made behind a held switch wait here
/// in the same order. It takes a change of phase or a sync trigger at once, and so does this.
@MainActor
final class GatedPlaybackSyncing: PlaybackSyncing {
  nonisolated private let base: any PlaybackSyncing
  private let engine: SimulatedAudioEngine
  private let work: OutstandingWork
  private let plantedFault: PromotionPlantedFault?
  let gates: [PromotionHoldPoint: TestGate<Void>]
  private var lastCall: Task<Void, Never>?
  /// What each title's reports amount to: seconds listened, and the last place. One that has been
  /// handed over is always recorded in the end, even where the title closes meanwhile.
  private(set) var handedOver: [String: (seconds: Double, place: Double)] = [:]
  private(set) var secondsRecorded: [String: Double] = [:]

  init(
    base: any PlaybackSyncing, engine: SimulatedAudioEngine, work: OutstandingWork,
    plantedFault: PromotionPlantedFault?
  ) {
    self.plantedFault = plantedFault
    self.base = base
    self.engine = engine
    self.work = work
    gates = Dictionary(
      uniqueKeysWithValues: PromotionHoldPoint.allCases.map {
        ($0, TestGate(label: "promotion \($0)", ignoresCancellation: true))
      })
  }

  var heldAt: PromotionHoldPoint? { gates.first { $0.value.parkedCount > 0 }?.key }

  private func inOrder<Value: Sendable>(_ call: @escaping @MainActor @Sendable () async throws -> Value) async throws
    -> Value
  {
    let previous = lastCall
    let task = Task {
      await previous?.value
      return try await call()
    }
    lastCall = Task { _ = await task.result }
    return try await task.value
  }

  private func forward(_ call: @escaping @MainActor @Sendable () async throws -> Void) async {
    try? await inOrder { try await self.work.track(call) }
  }

  func startSession(itemID: String, episodeID: String?) async throws -> PreparedPlayback {
    try await inOrder { [base, engine, work] in
      try await work.track {
        let prepared = try await base.startSession(itemID: itemID, episodeID: episodeID)
        engine.configure(prepared)
        return prepared
      }
    }
  }

  func promoteStreamingSessionToLocalDownload(
    itemID: String, episodeID: String?, currentPosition: Double, streamedDuration: Double?
  ) async -> PreparedPlayback? {
    let prepared = try? await inOrder { [base, engine, work, gates] in
      await gates[.beforeSessionChanges]?.pass()
      return await work.track {
        let prepared = await base.promoteStreamingSessionToLocalDownload(
          itemID: itemID, episodeID: episodeID, currentPosition: currentPosition,
          streamedDuration: streamedDuration)
        if let prepared { engine.configure(prepared) }
        return prepared
      }
    }
    await gates[.afterSessionChanges]?.pass()
    if plantedFault == .stalePlay, prepared != nil {
      engine.play()
      engine.pause()
    }
    return prepared
  }

  func renewStreamAuthorization() async throws -> PlaybackStreamAuthorization? {
    try await base.renewStreamAuthorization()
  }
  func streamAuthorization(renewing: Bool) async throws -> PlaybackStreamAuthorization? {
    try await base.streamAuthorization(renewing: renewing)
  }
  func stopSession() async throws {
    try await inOrder { [base, work] in try await work.track { try await base.stopSession() } }
  }
  func notifyPlaybackPhase(_ phase: PlaybackCadencePhase) async {
    await work.track { await base.notifyPlaybackPhase(phase) }
  }
  nonisolated func willStartPlayback(itemID: String) { base.willStartPlayback(itemID: itemID) }
  func notifyImmediateSyncTrigger(_ trigger: PlaybackImmediateSyncTrigger) async {
    await work.track { await base.notifyImmediateSyncTrigger(trigger) }
  }
  func handleAppBackgrounded() async { await forward { [base] in await base.handleAppBackgrounded() } }
  func recoverOpenSessions() async { await forward { [base] in await base.recoverOpenSessions() } }
  func quiesceForLogout() async { await forward { [base] in await base.quiesceForLogout() } }
  func recordProgressTick(
    itemID: String, episodeID: String?, currentTime: Double, listenedDelta: Double,
    isFinished: Bool, isSeek: Bool, sleepTimerExpired: Bool
  ) async {
    handedOver[itemID] = (handedOver[itemID, default: (0, 0)].seconds + listenedDelta, currentTime)
    await forward { [base] in
      await base.recordProgressTick(
        itemID: itemID, episodeID: episodeID, currentTime: currentTime, listenedDelta: listenedDelta,
        isFinished: isFinished, isSeek: isSeek, sleepTimerExpired: sleepTimerExpired)
    }
    secondsRecorded[itemID, default: 0] += listenedDelta
  }
}

/// The real download observation, which can also be made to say the same thing twice.
final class RepeatingDownloadReading: DownloadReading, Sendable {
  private struct Observer {
    let itemID: String
    let continuation: AsyncStream<ItemDownloadStatus>.Continuation
    var last: ItemDownloadStatus?
    var isLive = true
  }

  private let base: any DownloadReading
  private let observers = Locked<[Int: Observer]>([:])

  init(_ base: any DownloadReading) { self.base = base }

  func observeItemDownloadStatus(itemId: String) -> AsyncStream<ItemDownloadStatus> {
    let source = base.observeItemDownloadStatus(itemId: itemId)
    let observers = observers
    return AsyncStream { continuation in
      let id = observers.withValue { all -> Int in
        all[all.count] = Observer(itemID: itemId, continuation: continuation)
        return all.count - 1
      }
      let forwarding = Task {
        for await status in source {
          observers.withValue { $0[id]?.last = status }
          continuation.yield(status)
        }
      }
      continuation.onTermination = { _ in
        observers.withValue { $0[id]?.isLive = false }
        forwarding.cancel()
      }
    }
  }

  /// Whether every live observer of the book has been told that its download is, or is not, complete.
  func hasReported(completed: Bool, for itemID: String) -> Bool {
    observers.value.values.filter { $0.isLive && $0.itemID == itemID }
      .allSatisfy { $0.last.map { ($0 == .completed) == completed } ?? false }
  }

  /// Returns how many observers it reached.
  func repeatLast(for itemID: String) -> Int {
    let live = observers.value.values.filter { $0.isLive && $0.itemID == itemID && $0.last != nil }
    for observer in live { if let last = observer.last { observer.continuation.yield(last) } }
    return live.count
  }

  func currentItemDownloadStatus(itemId: String) -> ItemDownloadStatus {
    base.currentItemDownloadStatus(itemId: itemId)
  }
  func currentItemDownloadStatusAsync(itemId: String) async -> ItemDownloadStatus {
    await base.currentItemDownloadStatusAsync(itemId: itemId)
  }
  func observeItemDownloadAggregate(itemId: String) -> AsyncStream<DownloadAggregate> {
    base.observeItemDownloadAggregate(itemId: itemId)
  }
  func currentItemFormatDownloadStatus(itemId: String) -> ItemFormatDownloadStatus {
    base.currentItemFormatDownloadStatus(itemId: itemId)
  }
  func currentItemFormatDownloadStatusAsync(itemId: String) async -> ItemFormatDownloadStatus {
    await base.currentItemFormatDownloadStatusAsync(itemId: itemId)
  }
  func observeItemFormatDownloadStatus(itemId: String) -> AsyncStream<ItemFormatDownloadStatus> {
    base.observeItemFormatDownloadStatus(itemId: itemId)
  }
  func observeItemDownloadPresence() -> AsyncStream<[String: ItemDownloadPresence]> {
    base.observeItemDownloadPresence()
  }
  func observeItemAudioDownloadPresence() -> AsyncStream<[String: ItemDownloadPresence]> {
    base.observeItemAudioDownloadPresence()
  }
  func observeEpisodeDownloadPresence() -> AsyncStream<[EpisodeDownloadKey: ItemDownloadPresence]> {
    base.observeEpisodeDownloadPresence()
  }
}
