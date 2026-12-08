import Foundation
import Persistence

/// Writes the sampler's samples off the main actor, in order, and prunes the trace to 72 hours
/// at launch and about once an hour while recording.
@MainActor
final class ListeningTraceRecorder {
  static let retention: TimeInterval = 72 * 60 * 60
  static let pruneInterval: TimeInterval = 60 * 60

  private let store: any ListeningTraceStoring
  private var tail: Task<Void, Never>?
  private var lastPrunedAt: Date?

  init(store: any ListeningTraceStoring) {
    self.store = store
  }

  func record(_ samples: [ListeningTraceSample], now: Date) {
    guard samples.isEmpty == false else { return }
    let prune = lastPrunedAt.map { now.timeIntervalSince($0) >= Self.pruneInterval } ?? true
    if prune { lastPrunedAt = now }
    enqueue { store in
      try? await store.append(samples)
      if prune { try? await store.prune(olderThan: now.addingTimeInterval(-Self.retention)) }
    }
  }

  func prune(now: Date) {
    lastPrunedAt = now
    enqueue { store in
      try? await store.prune(olderThan: now.addingTimeInterval(-Self.retention))
    }
  }

  func clear() {
    enqueue { store in try? await store.clear() }
  }

  /// Waits for every write queued so far, so a read sees them.
  func settle() async {
    await tail?.value
  }

  private func enqueue(_ work: @escaping @Sendable (any ListeningTraceStoring) async -> Void) {
    let previous = tail
    let store = store
    tail = Task.detached(priority: .utility) {
      await previous?.value
      await work(store)
    }
  }
}
