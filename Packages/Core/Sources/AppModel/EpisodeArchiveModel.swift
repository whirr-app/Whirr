import Foundation
import Observation
import Persistence

/// Each window composes its own model, so it owns one Undo opportunity across its screens. The
/// store checks each revision independently, so another window can safely restore a subset before
/// Undo. The model, not a view, times the notice out: several screens host the banner, and a
/// view's task restarts whenever it reappears.
@MainActor @Observable public final class EpisodeArchiveModel {
  public struct Notice: Identifiable {
    public let id = UUID()
    public let message: String
    public let canUndo: Bool
  }
  public private(set) var notice: Notice?
  public private(set) var isWorking = false
  public private(set) var loaded = false
  private var membership = Set<ListeningIdentity>()
  private let store: EpisodeArchiveStore
  private let removeDownload: @MainActor (ListeningIdentity) async throws -> Void
  private var pending: EpisodeArchiveChange?
  /// How long Undo stays offered. The app lengthens it for assistive technology.
  @ObservationIgnored public var holdDuration: Duration = .seconds(8)
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private var expiry: Task<Void, Never>?

  public init(
    store: EpisodeArchiveStore,
    removeDownload: @escaping @MainActor (ListeningIdentity) async throws -> Void = { _ in },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.store = store
    self.sleep = sleep
    self.removeDownload = removeDownload
  }

  /// Every notice change goes through here, so each notice gets exactly one timer.
  private func show(_ next: Notice?) {
    expiry?.cancel()
    notice = next
    guard let next else { return }
    let hold = holdDuration
    expiry = Task { [weak self, sleep] in
      do { try await sleep(hold) } catch { return }
      guard let self, self.notice?.id == next.id else { return }
      // Detach first: dismissing cancels `expiry`, which would cancel this task's cleanup write.
      self.expiry = nil
      await self.dismiss(id: next.id)
    }
  }

  public func observe() async {
    try? await store.discardAbandonedRestores()
    for await rows in store.observe() {
      membership = Set(rows.map(\.id))
      loaded = true
    }
  }

  public func contains(_ id: ListeningIdentity) -> Bool { membership.contains(id) }

  public func dismiss(id: UUID) async {
    guard notice?.id == id, !isWorking else { return }
    let prior = pending
    pending = nil
    show(nil)
    if let prior { try? await store.expire(prior) }
  }

  @discardableResult
  public func set(_ ids: Set<ListeningIdentity>, archived: Bool) async -> Bool {
    guard !ids.isEmpty, !isWorking else { return false }
    isWorking = true
    defer { isWorking = false }
    let prior = pending
    pending = nil
    do {
      let change = try await store.set(ids, archived: archived)
      if let prior { try? await store.expire(prior) }
      let noun = change.count == 1 ? "episode" : "episodes"
      // Restore never promises a return to Latest: the episode may no longer qualify.
      let verb = archived ? "archived" : change.count == 1 ? "restored to its show" : "restored to their shows"
      var suffix = change.skipped > 0 ? " · \(change.skipped) skipped" : ""
      var failed = 0
      for id in change.downloadsToRemove {
        do { try await removeDownload(id) } catch { failed += 1 }
      }
      if failed > 0 {
        suffix += failed == 1 ? " · 1 download remains" : " · \(failed) downloads remain"
      }
      show(Notice(message: "\(change.count) \(noun) \(verb)\(suffix)", canUndo: change.count > 0))
      pending = change.count > 0 ? change : nil
      return true
    } catch {
      if let prior { try? await store.expire(prior) }
      show(Notice(message: "Couldn’t update the archive. Try again.", canUndo: false))
      return false
    }
  }

  public func undo() async {
    guard let pending, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    do {
      let result = try await store.undo(pending)
      self.pending = nil
      show(
        result.skipped == 0
          ? nil : Notice(message: "\(result.count) undone · \(result.skipped) changed elsewhere", canUndo: false))
      try? await store.expire(result)
      try? await store.expire(pending)
    } catch {
      show(Notice(message: "Couldn’t undo. Try again.", canUndo: true))
    }
  }
}
