import AppIntents
import AppModel
import CoreSupport
import Foundation
import Persistence
import SyncEngine
import os

nonisolated enum LibraryFailure: Error, CustomLocalizedStringResourceConvertible {
  case unavailable
  var localizedStringResource: LocalizedStringResource { "This item is unavailable." }
}

/// Owns the publication for one graph at a time. Every write, donation and wipe waits for
/// its predecessor, even when a cancelled OS operation takes time to return.
@available(iOS 27.0, *)
@MainActor
final class LibraryDiscovery {
  static let shared = LibraryDiscovery()
  static let log = CoreLogging.logger(category: "LibraryDiscovery")

  struct Graph {
    let binding: String
    let resolver: LibraryEntityResolver
    let seeds: LibraryOpenSeeds
    let coordinator: LibraryIndexCoordinator
    let queue: any ListeningQueueStoring
    let refresh: any PodcastRefreshing
    let connectivity: ConnectivityModel?
    weak var playback: PlaybackModel?
  }

  private(set) var graph: Graph?
  private(set) var epoch = UUID()
  private var nativeWatcher: Task<Void, Never>?
  private var watcher: Task<Void, Never>?
  private var scheduled: Task<Void, Never>?
  private(set) var preparation: Task<Void, Error>?
  private var active: Task<Void, Error>?
  private var tail: Task<Void, Error>?
  private var pending = Set<LibraryIndexChange>()
  private var baseline: Task<Void, Error>?
  var donatedLibraries: [String: String] = [:]
  private var ready = false
  /// Whether this graph's index has been checked against its client state since bind.
  private var verified = false
  /// Consecutive failed refills; each retry waits longer, and the background task covers the rest.
  private var failures = 0
  /// A refill is waiting out its debounce or backoff, not yet running.
  private var waiting = false
  /// The background retry is booked and should be withdrawn by the next clean pass.
  private var retryBooked = false
  var lastSuggestions: [String]?
  let writer = LibraryIndexWriter()
  let cleanup = LibraryCleanup()
  var lastDonation: CompanionSelection?

  var admitted: Bool {
    graph?.playback?.isQuiescedForLogout == false && ready && !cleanup.requiresWipe(for: graph?.binding)
  }

  func bind(_ root: RootComposition, database: AppDatabase) {
    let binding: String
    let account: Int64?
    switch root.discoveryBinding {
    case .account(let identity):
      binding = identity.clientUUID
      account = identity.id
    case .device(let token):
      binding = CompanionCatalogueBuilder.deviceIdentityHashes(token: token).account
      account = nil
    case nil:
      writer.artwork = nil
      replace(nil)
      return
    }
    let reader = SpotlightLibraryReader(
      database: database, digester: SpotlightEpisodeDigester(),
      native: root.environment.dependencies.nativePodcastSubscriptionsReading)
    let store = SpotlightDomainStore(database: database, account: account)
    writer.artwork = root.environment.artworkClient
    replace(
      Graph(
        binding: binding, resolver: LibraryEntityResolver(reader: reader, accountID: account),
        seeds: LibraryOpenSeeds(
          library: root.environment.dependencies.library,
          nativeShows: root.environment.dependencies.nativePodcastShowsReading),
        coordinator: LibraryIndexCoordinator(binding: binding, store: store),
        queue: root.environment.dependencies.listeningQueueStoring,
        refresh: root.environment.dependencies.podcastRefreshing, connectivity: root.environment.connectivityModel,
        playback: root.root.playback))
  }

  private func replace(_ next: Graph?) {
    epoch = UUID()
    graph = next
    ready = false
    verified = false
    failures = 0
    lastDonation = nil
    lastSuggestions = nil
    donatedLibraries.removeAll()
    pending.removeAll()
    baseline?.cancel()
    baseline = nil
    LibraryOpenMailbox.shared.clear()
    nativeWatcher?.cancel()
    watcher?.cancel()
    scheduled?.cancel()
    scheduled = nil
    waiting = false
    active?.cancel()
    tail?.cancel()
    let owner = next?.binding
    if cleanup.requiresWipe(for: owner) { cleanup.mark() }
    preparation = enqueue { [self] in try await prepare(owner) }
    guard let next else { return }
    let token = epoch
    observePlayback(token)
    nativeWatcher = Task { [weak self] in
      for await _ in next.resolver.reader.native.observeEnabled().dropFirst() {
        guard let self, token == self.epoch, !Task.isCancelled else { return }
        self.replace(next)
        return
      }
    }
    startBaseline(next.resolver.reader.changes(accountID: next.resolver.accountID)) { [self] in
      try await refill()
    }
  }

  /// Publish the task synchronously at bind so a cold background wake can join it even
  /// before GRDB has produced the first snapshot. Later events buffer during the read.
  func startBaseline(
    _ events: AsyncStream<Set<LibraryIndexChange>>, operation: @escaping @MainActor () async throws -> Void
  ) {
    let token = epoch
    baseline = Task(priority: .utility) { [self] in
      defer { if token == epoch { baseline = nil } }
      var iterator = events.makeAsyncIterator()
      guard await iterator.next() != nil, token == epoch else { throw CancellationError() }
      watcher = Task { [weak self] in
        for await changes in events {
          guard let self, token == self.epoch, !Task.isCancelled else { return }
          self.schedule(changes)
        }
      }
      do { try await enqueue(operation).value } catch {
        if token == epoch, !(error is CancellationError) {
          failures = 1
          schedule([.full])
        }
        throw error
      }
    }
  }

  func backgroundWork() -> LibraryRefill.Work {
    if let baseline { return .init(task: baseline, shared: true) }
    return .init(task: enqueue { [self] in try await refill() }, shared: false)
  }

  func removeAccount() async {
    cleanup.mark()
    replace(nil)
    writer.artwork = nil
    _ = await tail?.result
  }

  private func prepare(_ binding: String?) async throws {
    if cleanup.requiresWipe(for: binding) {
      try await cleanup.wipe(
        for: binding, index: { try await self.writer.clear() },
        donations: {
          _ = try await IntentDonationManager.shared.deleteDonations(matching: .intentType(PlayAudioIntent.self))
        },
        suggestions: { try await RelevantEntities.shared.removeAllEntities() })
    }
    try Task.checkCancellation()
    ready = binding != nil
  }

  @discardableResult
  func enqueue(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
    let prior = tail
    let token = epoch
    let task = Task<Void, Error>(priority: .utility) {
      _ = await prior?.result
      guard token == self.epoch else { throw CancellationError() }
      try Task.checkCancellation()
      let work = Task { try await operation() }
      self.active = work
      defer { self.active = nil }
      do {
        try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
      } catch {
        if !(error is CancellationError) {
          Self.log.error("Library publication incomplete. Will retry.")
          LibraryRefill.schedule()
          self.retryBooked = true
        }
        throw error
      }
    }
    tail = task
    return task
  }

  private static let retryDelays: [Duration] = [.seconds(30), .seconds(120), .seconds(300)]
  private static let retryLimit = 5

  private func schedule(_ changes: Set<LibraryIndexChange> = [], immediate: Bool = false) {
    pending.formUnion(changes)
    guard scheduled == nil else { return }
    let token = epoch
    let delay = immediate ? nil : Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
    waiting = delay != nil
    scheduled = Task(priority: .utility) {
      if let delay { try? await Task.sleep(for: delay) }
      guard !Task.isCancelled, token == epoch else { return }
      waiting = false
      let changes: Set<LibraryIndexChange> = pending.contains(.full) ? [.full] : pending
      pending.removeAll()
      let result = await enqueue { [self] in try await refill(changes: changes) }.result
      guard token == epoch else { return }
      scheduled = nil
      let arrivedDuringWrite = !pending.isEmpty
      switch result {
      case .success: failures = 0
      case .failure(let error) where !(error is CancellationError):
        pending.formUnion(changes)
        failures += 1
      case .failure: break
      }
      if arrivedDuringWrite || (failures > 0 && failures <= Self.retryLimit) { schedule() }
    }
  }

  private func refill(
    changes: Set<LibraryIndexChange> = [.full], requested: Set<String> = [], rebuild: SpotlightLibraryEntry.Kind? = nil
  ) async throws {
    guard let graph else {
      try await prepare(nil)
      return
    }
    try await prepare(graph.binding)
    guard admitted else { return }
    let resolver = graph.resolver
    let rows = try await resolver.reader.indexEntries(accountID: resolver.accountID, changes: changes)
    try Task.checkCancellation()
    if changes != [.suggestions] {
      do {
        let ids = try await graph.coordinator.reconcile(
          rows, writer: writer, requested: requested, rebuild: rebuild, verify: !verified, changes: changes)
        verified = true
        try Task.checkCancellation()
        try await pruneDonations(rows: rows, indexed: ids, resolver: resolver, changes: changes)
      } catch is LibraryIndexCoordinator.IndexLost {
        verified = false
        try Task.checkCancellation()
        return try await refill()
      }
    }
    try Task.checkCancellation()
    let visible =
      changes.contains(.full) ? rows : try await resolver.reader.recentPlayables(accountID: resolver.accountID)
    try await updateSuggestions(rows: visible, resolver: resolver)
    if writer.changed || retryBooked {
      writer.changed = false
      retryBooked = false
      LibraryRefill.cancel()
    }
  }

  /// Returning to the app costs one client-state read, not a library read: the change streams
  /// already cover every write made while the app ran, and no other process writes the database.
  func foreground() {
    guard let graph else {
      if cleanup.requiresWipe(for: nil) { enqueue { [self] in try await prepare(nil) } }
      return
    }
    // A failed pass or a pending wipe retries at once, cutting short any backoff. Before the first
    // pass of a bind, its baseline refill is already on the way.
    guard baseline == nil else { return }
    if failures > 0 || cleanup.requiresWipe(for: graph.binding) {
      if waiting {
        scheduled?.cancel()
        scheduled = nil
        waiting = false
      }
      return schedule([.full], immediate: true)
    }
    guard admitted, verified else { return }
    let token = epoch
    enqueue { [self] in
      guard token == epoch, admitted, try await graph.coordinator.indexLost(writer: writer) else { return }
      verified = false
      schedule([.full], immediate: true)
    }
  }

  /// Covers cached after an entry was indexed reach it on a full pass, which rewrites only the
  /// domains that gained one.
  func coversArrived() {
    guard graph != nil else { return }
    schedule([.full])
  }

  func reindex(ids: [String] = [], rebuild: SpotlightLibraryEntry.Kind? = nil) async throws {
    guard SiriPlaybackIntentRuntime.router.isBound else { return }
    try await enqueue { [self] in try await refill(requested: Set(ids), rebuild: rebuild) }.value
  }
}
