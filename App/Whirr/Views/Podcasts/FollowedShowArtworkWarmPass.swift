import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

/// Warms followed-show artwork, and the own artwork of the newest Latest episodes, without entering
/// SyncEngine. The pass is a small App-side observer: RSS follows and artwork URL changes appear in
/// the show snapshot, episode images in the Latest reading. ADR 0004 class 4 bounds what it may
/// fetch; while native subscriptions are off it fetches nothing.
@MainActor
final class FollowedShowArtworkWarmPass {
  struct Candidate: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
      /// A followed show's cover: fetched, and its palette derived for the player and Home.
      case show
      /// A Latest episode's own image: bytes only, so its card has them before it is opened.
      case episode
    }

    let itemID: String
    let source: ArtworkSource
    /// The show's own revision, so the row is filed under the identity the player reads.
    let revision: ArtworkRevision
    let kind: Kind

    init(itemID: String, source: ArtworkSource, revision: ArtworkRevision, kind: Kind = .show) {
      self.itemID = itemID
      self.source = source
      self.revision = revision
      self.kind = kind
    }
  }

  /// Pure state and decision rules for the pass. Transport, persistence, and lifecycle signals
  /// stay in `FollowedShowArtworkWarmPass`, which keeps snapshot-diff behavior testable without a
  /// network or a running URLCache.
  struct Policy: Sendable {
    enum Action: Sendable, Equatable {
      case skip
      case derive
      case fetch
      case fetchAndDerive
    }

    private(set) var seen: Set<Candidate> = []

    mutating func candidates(from snapshot: NativePodcastShowsSnapshot) -> [Candidate] {
      var newCandidates: [Candidate] = []
      for show in snapshot.shows {
        guard let source = show.providerArtworkSource else { continue }
        let candidate = Candidate(
          itemID: show.serverItemId, source: source, revision: show.artworkRevision)
        if seen.insert(candidate).inserted {
          newCandidates.append(candidate)
        }
      }
      return newCandidates
    }

    /// How many of Latest's newest episodes are warmed (ADR 0004 class 4).
    static let episodeLimit = 30

    /// Episodes with their own image, in Latest's newest-first order. Episodes without one draw
    /// the show cover, which the show candidates already warm.
    mutating func episodeCandidates(from episodes: [HomePodcastEpisode]) -> [Candidate] {
      var newCandidates: [Candidate] = []
      for episode in episodes.prefix(Self.episodeLimit) {
        guard
          let source = makeEpisodeArtworkSource(
            itemID: episode.itemID, episodeArtworkURL: episode.episodeArtworkURL,
            artworkFeedURL: episode.artworkFeedURL)
        else { continue }
        let candidate = Candidate(
          itemID: episode.itemID, source: source, revision: .unversioned, kind: .episode)
        if seen.insert(candidate).inserted {
          newCandidates.append(candidate)
        }
      }
      return newCandidates
    }

    /// Where a candidate joins `pending`. Shows always run ahead of episodes: a followed show's
    /// cover is drawn in more places than one episode's card. A new candidate joins the back of its
    /// kind's run; a cancelled one (`requeue`) resumes at the front of it.
    static func insertionIndex(for kind: Candidate.Kind, requeue: Bool, in pending: [Candidate])
      -> Int
    {
      let firstEpisode = pending.firstIndex { $0.kind == .episode } ?? pending.endIndex
      switch (kind, requeue) {
      case (.show, true): return 0
      case (.show, false), (.episode, true): return firstEpisode
      case (.episode, false): return pending.endIndex
      }
    }

    static func canTransfer(
      isForeground: Bool, isConstrainedOrCellular: Bool, subscriptionsEnabled: Bool = true
    ) -> Bool {
      isForeground && !isConstrainedOrCellular && subscriptionsEnabled
    }

    static func action(bytesHeld: Bool, isSaved: Bool) -> Action {
      if isSaved {
        return bytesHeld ? .skip : .fetch
      }
      return bytesHeld ? .derive : .fetchAndDerive
    }
  }

  private let artworkClient: ProviderArtworkClient
  private let service: CoverPaletteService
  private let lifecycle: any AppLifecycle
  private var policy = Policy()
  private var pending: [Candidate] = []
  private var activeTask: Task<Void, Never>?
  private var isConstrainedOrCellular: Bool
  private var isSuspended: Bool
  /// Starts false when a preference is given: no RSS traffic before it has reported (ADR 0004).
  private var subscriptionsEnabled: Bool
  private var showsTask: Task<Void, Never>?
  private var latestTask: Task<Void, Never>?
  private var subscriptionsTask: Task<Void, Never>?
  private var networkTask: Task<Void, Never>?
  private var lifecycleTask: Task<Void, Never>?

  init(
    reading: any NativePodcastShowsReading,
    artworkClient: ProviderArtworkClient,
    service: CoverPaletteService,
    networkConditions: any NetworkConditions,
    lifecycle: any AppLifecycle,
    latestEpisodes: (any NativeLatestPodcastEpisodesReading)? = nil,
    subscriptions: (any NativePodcastSubscriptionsReading)? = nil
  ) {
    self.artworkClient = artworkClient
    self.service = service
    self.lifecycle = lifecycle
    isConstrainedOrCellular = networkConditions.isConstrainedOrCellular
    isSuspended = !lifecycle.isForeground
    subscriptionsEnabled = subscriptions == nil

    if let subscriptions {
      subscriptionsTask = Task { [weak self, subscriptions] in
        for await enabled in subscriptions.observeEnabled() {
          guard Task.isCancelled == false else { return }
          self?.subscriptionsChanged(enabled: enabled)
        }
      }
    }
    if let latestEpisodes {
      latestTask = Task { [weak self, latestEpisodes] in
        let stream = latestEpisodes.observeLatestPodcastEpisodes(
          cutoff: { HomeRecency.cutoff(now: Date()) }, limit: Policy.episodeLimit)
        for await episodes in stream {
          guard Task.isCancelled == false else { return }
          self?.receiveLatest(episodes)
        }
      }
    }

    showsTask = Task { [weak self, reading] in
      for await snapshot in reading.observeShows() {
        guard Task.isCancelled == false else { return }
        self?.receive(snapshot)
      }
    }
    networkTask = Task { [weak self, networkConditions] in
      for await snapshot in networkConditions.changes {
        guard Task.isCancelled == false else { return }
        self?.networkChanged(isConstrainedOrCellular: snapshot.isConstrainedOrCellular)
      }
    }
    lifecycleTask = Task { [weak self, lifecycle] in
      for await transition in lifecycle.transitions {
        guard Task.isCancelled == false else { return }
        self?.lifecycleChanged(transition)
      }
    }
  }

  /// Exposes the policy's snapshot diff for tests and for callers that need to inspect a planned
  /// pass without starting I/O.
  func candidates(from snapshot: NativePodcastShowsSnapshot) -> [Candidate] {
    policy.candidates(from: snapshot)
  }

  /// Applies one observed snapshot and starts at most one transfer. The RSS client has two gate
  /// permits, but visible artwork must always retain one free permit; this pass therefore caps
  /// itself at one transfer even when more candidates are queued.
  func receive(_ snapshot: NativePodcastShowsSnapshot) {
    enqueue(policy.candidates(from: snapshot))
    pump()
  }

  /// Applies one Latest emission: its newest episodes' own images queue behind every show.
  func receiveLatest(_ episodes: [HomePodcastEpisode]) {
    enqueue(policy.episodeCandidates(from: episodes))
    pump()
  }

  private func enqueue(_ candidates: [Candidate]) {
    for candidate in candidates {
      let index = Policy.insertionIndex(for: candidate.kind, requeue: false, in: pending)
      pending.insert(candidate, at: index)
    }
  }

  func setSuspended(_ suspended: Bool) {
    guard isSuspended != suspended else { return }
    isSuspended = suspended
    if suspended {
      activeTask?.cancel()
    } else {
      pump()
    }
  }

  private func networkChanged(isConstrainedOrCellular: Bool) {
    let wasConstrained = self.isConstrainedOrCellular
    self.isConstrainedOrCellular = isConstrainedOrCellular
    if isConstrainedOrCellular {
      activeTask?.cancel()
    } else if wasConstrained {
      pump()
    }
  }

  private func subscriptionsChanged(enabled: Bool) {
    guard subscriptionsEnabled != enabled else { return }
    subscriptionsEnabled = enabled
    if enabled {
      pump()
    } else {
      activeTask?.cancel()
    }
  }

  private func lifecycleChanged(_ transition: AppLifecycleTransition) {
    setSuspended(transition == .background)
  }

  private func pump() {
    guard activeTask == nil,
      pending.isEmpty == false,
      Policy.canTransfer(
        isForeground: lifecycle.isForeground && !isSuspended,
        isConstrainedOrCellular: isConstrainedOrCellular,
        subscriptionsEnabled: subscriptionsEnabled)
    else { return }

    let candidate = pending.removeFirst()
    activeTask = Task { [weak self] in
      await self?.execute(candidate)
    }
  }

  /// The home card key every palette surface derives from (`CoverPaletteSource`), so the bytes this
  /// warms are the ones the player and Home read and the row lands under their identity.
  static func key(for candidate: Candidate) -> ArtworkKey {
    CoverPaletteSource.cardKey(
      source: candidate.source, itemID: candidate.itemID, revision: candidate.revision)
  }

  private func execute(_ candidate: Candidate) async {
    let key = Self.key(for: candidate)
    var completed = false
    do {
      switch candidate.kind {
      case .show: try await warmShow(key)
      case .episode: try await warmEpisodeBytes(key)
      }
      completed = true
    } catch {
      // A policy pause cancels the current operation and puts it back below. Other transport
      // failures are consumed for this snapshot; a later artwork URL snapshot retries.
    }
    finish(candidate, completed: completed)
  }

  private func warmShow(_ key: ArtworkKey) async throws {
    let isSaved = await service.unsaved([CoverPaletteIdentity(key)]).isEmpty
    let bytesHeld = await artworkClient.data(for: key) != nil
    switch Policy.action(bytesHeld: bytesHeld, isSaved: isSaved) {
    case .skip:
      break
    case .derive:
      try Task.checkCancellation()
      await service.save(key)
      try Task.checkCancellation()
    case .fetch:
      try Task.checkCancellation()
      _ = try await artworkClient.fetch(key)
    case .fetchAndDerive:
      try Task.checkCancellation()
      _ = try await artworkClient.fetch(key)
      try Task.checkCancellation()
      await service.save(key)
      try Task.checkCancellation()
    }
  }

  /// Bytes only: the card decodes its own variant from them, and no palette reads an episode image.
  private func warmEpisodeBytes(_ key: ArtworkKey) async throws {
    guard await artworkClient.data(for: key) == nil else { return }
    try Task.checkCancellation()
    _ = try await artworkClient.fetch(key)
  }

  private func finish(_ candidate: Candidate, completed: Bool) {
    if !completed && Task.isCancelled {
      let index = Policy.insertionIndex(for: candidate.kind, requeue: true, in: pending)
      pending.insert(candidate, at: index)
    }
    activeTask = nil
    pump()
  }

  deinit {
    showsTask?.cancel()
    latestTask?.cancel()
    subscriptionsTask?.cancel()
    networkTask?.cancel()
    lifecycleTask?.cancel()
    activeTask?.cancel()
  }
}
