import Foundation
import Persistence
import WatchPlayback
import WatchProtocol

@testable import SyncEngine

enum RSSHandoverMessage {
  case offer(WatchEpisodeSendOffer)
  case inventory(RSSWatchInventory)
  case listens([WatchNativeProgressEntry])
  /// The Watch has this episode, playing or not. Only the latest is kept, as an application context.
  case watchHasIt
}

/// The phone: `RSSPlaybackCoordinator`'s use of the real stores, with the App target's Watch wiring.
struct RSSHandoverPhone {
  private struct Session {
    var place: Double
    var sequence: Int64
    var isPlaying = true
    var unsaved = 0.0
  }

  private let clock: RSSHandoverClock
  private let states: RSSEpisodeStateStore
  private let copies: RSSWatchCopyStore
  private var writer: RSSPeerListenWriter
  private let episodeID: Int64
  private let selection: WatchNativeSelection

  private var session: Session?
  /// The Watch took the episode over: still loaded and paused, with its session closed.
  private var isLoadedWithoutSession = false
  private var held: WatchNativeProgressEntry?
  private var lastSent: (generation: UInt64, entries: [WatchEpisodeOfferEntry])?
  private var offeredPlace: RSSEpisodeStateRecord?
  private var outbox: [RSSHandoverMessage] = []
  private(set) var lastPlace: Double?

  var isPlaying: Bool { session?.isPlaying ?? false }

  init(clock: RSSHandoverClock) async throws {
    self.clock = clock
    let database = try AppDatabase.inMemory()
    let audio = URL(string: "https://example.com/episode.mp3")!
    let feedID = try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.com/feed.xml")!, title: "Feed", author: nil, synopsis: nil,
      artworkURL: nil, subscribedAt: clock.now)
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedID,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "episode", title: "Episode", enclosureURL: audio, enclosureType: "audio/mpeg",
          durationSeconds: Double(RSSHandoverSimulation.length))
      ])
    episodeID = try await database.readAsync { try Int64.fetchOne($0, sql: "SELECT id FROM rssEpisode")! }
    selection = try WatchNativeSelection(feedID: String(feedID), episodeID: "episode")
    states = RSSEpisodeStateStore(database: database)
    copies = RSSWatchCopyStore(database: database)
    writer = RSSPeerListenWriter(store: states)
  }

  mutating func takeMessage() -> RSSHandoverMessage? { outbox.isEmpty ? nil : outbox.removeFirst() }

  func stored() async throws -> (place: Double, finished: Bool) {
    let row = try await states.fetchState(episodeId: episodeID)
    return (row?.position ?? 0, row?.finished ?? false)
  }

  // MARK: Playing

  /// A paused session resumes in place; anything else starts from the stored row, or from a Watch
  /// that is playing it and answers.
  mutating func play(asking watch: RSSHandoverWatch?) async throws -> Double {
    if var resumed = session {
      resumed.isPlaying = true
      session = resumed
      _ = try await watch?.answerPause()
      return resumed.place
    }
    isLoadedWithoutSession = false
    var place: Double?
    if let live = try await watch?.answerPause() {
      try await applyListen(live.place, finished: false, at: live.at)
      place = live.place
    }
    let row = try await states.fetchState(episodeId: episodeID)
    let start = place ?? (row?.finished == true ? 0 : row?.position ?? 0)
    session = Session(place: start, sequence: row?.localSequence ?? 0)
    lastPlace = start
    return start
  }

  /// Returns whether the episode ended.
  mutating func hear(_ seconds: Double) async throws -> Bool {
    guard var current = session, current.isPlaying else { return false }
    let end = Double(RSSHandoverSimulation.length)
    current.place = min(current.place + seconds, end)
    current.unsaved += seconds
    session = current
    lastPlace = current.place
    let ended = current.place >= end
    if ended || current.unsaved >= 15 { try await save(finished: ended) }
    if ended { try await endSession(saving: false) }
    return ended
  }

  mutating func pause() async throws {
    guard session?.isPlaying == true else { return }
    try await save(finished: false)
    session?.isPlaying = false
    try await placeSettled()
  }

  mutating func close() async throws {
    isLoadedWithoutSession = false
    try await endSession(saving: true)
  }

  mutating func seek(to place: Double) async throws -> Bool {
    if session == nil, isLoadedWithoutSession { return try await seekWithoutSession(to: place) }
    guard session != nil else { return false }
    session?.place = place
    lastPlace = place
    try await save(finished: false, isSeek: true)
    if session?.isPlaying == false { try await placeSettled() }
    return true
  }

  /// `RSSPlaybackCoordinator.persistSeekAfterClose`.
  private mutating func seekWithoutSession(to place: Double) async throws -> Bool {
    let row = try await states.fetchState(episodeId: episodeID)
    lastPlace = place
    _ = try await states.recordTick(
      episodeId: episodeID, position: place, finished: false, capturedSequence: row?.localSequence ?? 0,
      now: clock.now)
    try await placeSettled()
    return true
  }

  /// The session, the Watch's held listens and the memory of what it wrote all go with the process.
  mutating func relaunch() {
    session = nil
    isLoadedWithoutSession = false
    held = nil
    lastSent = nil
    offeredPlace = nil
    writer = RSSPeerListenWriter(store: states)
  }

  mutating func mark(finished: Bool) async throws {
    if finished {
      _ = try await states.setFinished(episodeId: episodeID, finished: true, now: clock.now)
    } else {
      _ = try await states.resetProgress(episodeId: episodeID, now: clock.now)
    }
    try await placeSettled()
  }

  private mutating func endSession(saving: Bool) async throws {
    guard session != nil else { return }
    if saving { try await save(finished: false) }
    session = nil
    try await placeSettled()
    if let entry = held {
      held = nil
      try await apply(entry)
    }
  }

  /// `RSSPlaybackCoordinator.persist`: a stale tick is dropped, and a stale seek tries again.
  private mutating func save(finished: Bool, isSeek: Bool = false) async throws {
    session?.unsaved = 0
    for _ in 0..<(isSeek ? 2 : 1) {
      guard let current = session else { return }
      do {
        let outcome = try await states.recordTick(
          episodeId: episodeID, position: current.place, finished: finished, capturedSequence: current.sequence,
          now: clock.now, isPaused: current.isPlaying == false)
        if case .applied(let sequence) = outcome { session?.sequence = sequence }
        return
      } catch RSSEpisodeStateStoreError.staleLocalSequence(_, let durable) {
        session?.sequence = durable
      }
    }
  }

  // MARK: The Watch

  /// The menu offers Remove, not Send, while a copy is owed, in flight or on the Watch.
  mutating func sendCopy() async throws {
    switch try await copies.copy(episodeId: episodeID)?.state {
    case .wanted, .waitingForWatch, .sending, .delivered: return
    case nil, .removed, .declined, .failed: break
    }
    _ = try await copies.request(episodeId: episodeID, now: clock.now)
    try await publish()
  }

  /// `WatchEpisodeSendPublisher.placeSettled`.
  private mutating func placeSettled() async throws {
    let row = try await states.fetchState(episodeId: episodeID)
    guard row != offeredPlace, try await copies.notePlaceChange(episodeIds: [episodeID]) else { return }
    offeredPlace = row
    try await publish()
  }

  mutating func receive(_ message: RSSHandoverMessage) async throws {
    switch message {
    case .offer: return
    case .inventory(let inventory):
      let named = RSSWatchInventory(
        watchInstallID: inventory.watchInstallID, sequence: inventory.sequence,
        acknowledgedGeneration: inventory.acknowledgedGeneration, acceptsCopies: true,
        entries: inventory.entries.map {
          .init(episodeId: episodeID, revision: $0.revision, state: $0.state, committedBytes: $0.committedBytes)
        }, budgetTotalBytes: inventory.budgetTotalBytes, budgetUsedBytes: inventory.budgetUsedBytes,
        observedAt: inventory.observedAt)
      _ = try await copies.applyInventory(named, now: clock.now)
      try await publish()
    case .listens(let entries):
      for entry in entries {
        try await letGoIfPaused()
        if session == nil { try await apply(entry) } else { held = entry }
      }
    case .watchHasIt: try await letGoIfPaused()
    }
  }

  /// `WatchCompanionRuntime+NativeTakeover`.
  private mutating func letGoIfPaused() async throws {
    guard session?.isPlaying == false else { return }
    isLoadedWithoutSession = true
    try await endSession(saving: false)
  }

  private mutating func apply(_ entry: WatchNativeProgressEntry) async throws {
    let outcome = try await applyListen(entry.position, finished: entry.isFinished, at: entry.lastListenedAt)
    guard entry.isFinished else { return }
    switch outcome {
    case .applied, .rejected(.converged):
      _ = try await copies.removeFromWatch(episodeId: episodeID, now: clock.now)
      try await publish()
    case .rejected: return
    }
  }

  @discardableResult
  private func applyListen(_ place: Double, finished: Bool, at: Date) async throws -> RSSPeerListenOutcome {
    try await writer.apply(
      episodeId: episodeID, position: place, finished: finished, listenedAt: at,
      duration: Double(RSSHandoverSimulation.length), now: clock.now)
  }

  /// `WatchEpisodeSendPublisher.runRefresh`: a copy finished since it was asked for leaves the Watch,
  /// and only a set the Watch has not acknowledged is sent.
  private mutating func publish() async throws {
    let row = try await states.fetchState(episodeId: episodeID)
    if let copy = try await copies.copy(episodeId: episodeID), copy.state != .removed, copy.state != .declined,
      let row, row.finished, row.updatedAt > copy.requestedAt
    {
      _ = try await copies.removeFromWatch(episodeId: episodeID, now: clock.now)
    }
    let set = try await copies.setState()
    let entries = try await copies.copies().filter(\.isOffered).map {
      try WatchEpisodeOfferEntry(
        selection: selection, revision: UInt64($0.revision), title: "Episode", showTitle: "Feed",
        duration: Double(RSSHandoverSimulation.length), declaredBytes: 4,
        enclosureURL: URL(string: "https://example.com/episode.mp3")!, mimeType: "audio/mpeg",
        position: row?.finished == true ? 0 : row?.position ?? 0, lastListenedAt: row?.updatedAt)
    }
    let generation = UInt64(set.generation)
    guard set.generation > set.acknowledgedGeneration else { return }
    if let lastSent, lastSent.generation == generation, lastSent.entries == entries { return }
    lastSent = (generation, entries)
    offeredPlace = row
    outbox.append(
      .offer(
        try WatchEpisodeSendOffer(
          generation: generation, watchInstallID: set.watchInstallID, entries: entries, sentAt: clock.now)))
  }
}

/// The Watch: the real copy store, journal and row lifecycle, driven as `WatchPlaybackController`
/// does. The download is instant.
final class RSSHandoverWatch {
  private static let installID = "11111111-2222-3333-4444-555555555555"

  private struct Session {
    var place: Double
    let lifecycle: WatchLocalProgressLifecycle
    var isPlaying = true
    var sinceCheckpoint = 0.0
    var heardAt: Date
  }

  private let folder: URL
  private let clock: RSSHandoverClock
  private var copies: WatchReceivedEpisodeStore
  private var journal: WatchNativeProgressJournal
  private var session: Session?
  private var sequence: UInt64 = 0
  private var outbox: [RSSHandoverMessage] = []
  private(set) var lastPlace: Double?

  var isPlaying: Bool { session?.isPlaying ?? false }
  var loaded: Double? { session?.place }

  init(folder: URL, clock: RSSHandoverClock) throws {
    self.folder = folder
    self.clock = clock
    (copies, journal) = try Self.open(folder, clock)
  }

  private static func open(
    _ folder: URL, _ clock: RSSHandoverClock
  ) throws -> (WatchReceivedEpisodeStore, WatchNativeProgressJournal) {
    let stamp = try WatchAccountStamp.device(installID: installID)
    let copies = try WatchReceivedEpisodeStore(
      rootURL: folder.appending(path: "copies"), accountStamp: stamp, installID: installID,
      budget: WatchStorageBudget(), now: { clock.now })
    let journal = try WatchNativeProgressJournal(
      fileURL: folder.appending(path: "journal.json"), accountStamp: stamp, now: { clock.now })
    return (copies, journal)
  }

  func takeMessage() -> RSSHandoverMessage? { outbox.isEmpty ? nil : outbox.removeFirst() }

  // MARK: Playing

  /// `nil` when there is no copy to play.
  func play() async throws -> Double? {
    if var paused = session {
      let copy = await copies.entries().first { $0.state == .ready }
      paused.place =
        WatchNativeResumePosition.movedOnPhone(
          since: WatchNativeListen(
            position: paused.place, lastListenedAt: paused.heardAt, isFinished: false, duration: nil),
          phonePosition: copy?.phonePosition, phoneLastListenedAt: copy?.phoneLastListenedAt,
          duration: Double(RSSHandoverSimulation.length)) ?? paused.place
      try await paused.lifecycle.play(at: paused.place)
      paused.isPlaying = true
      paused.heardAt = clock.now
      session = paused
      lastPlace = paused.place
      report()
      return paused.place
    }
    guard let copy = await copies.entries().first(where: { $0.state == .ready }) else { return nil }
    let length = Double(RSSHandoverSimulation.length)
    let place = WatchNativeResumePosition.resolve(
      local: await journal.latest(for: copy.selection), phonePosition: copy.phonePosition,
      phoneLastListenedAt: copy.phoneLastListenedAt, duration: length)
    let lifecycle = WatchLocalProgressLifecycle(
      store: journal, selection: copy.selection.selection, duration: length, sharedPosition: nil,
      sharedObservedAt: nil)
    try await lifecycle.play(at: place)
    session = Session(place: place, lifecycle: lifecycle, heardAt: clock.now)
    lastPlace = place
    report()
    return place
  }

  /// Returns whether the episode ended.
  func hear(_ seconds: Double) async throws -> Bool {
    guard var current = session, current.isPlaying else { return false }
    let end = Double(RSSHandoverSimulation.length)
    current.place = min(current.place + seconds, end)
    current.sinceCheckpoint += seconds
    current.heardAt = clock.now
    lastPlace = current.place
    if current.place >= end {
      session = nil
      _ = try await current.lifecycle.stop(at: end, listened: seconds, finished: true)
      report()
      try await sendListens()
      for copy in await copies.entries() { try await copies.remove(copy.selection) }
      try await sendInventory()
      return true
    }
    try await current.lifecycle.record(position: current.place, listened: seconds)
    if current.sinceCheckpoint >= 600 {
      current.sinceCheckpoint = 0
      _ = try await current.lifecycle.checkpoint(at: current.place, listened: 0, now: clock.now)
      session = current
      try await sendListens()
    }
    session = current
    return false
  }

  func pause() async throws {
    guard let current = session, current.isPlaying else { return }
    session?.isPlaying = false
    _ = try await current.lifecycle.pause(at: current.place, listened: 0)
    report()
    try await sendListens()
  }

  func close() async throws {
    guard session != nil else { return }
    try await pause()
    session = nil
    report()
  }

  func seek(to place: Double) async throws -> Bool {
    guard let current = session else { return false }
    session?.place = place
    session?.heardAt = clock.now
    lastPlace = place
    if try await current.lifecycle.seek(to: place) == .upload {
      report()
      try await sendListens()
    }
    return true
  }

  func relaunch() async throws {
    session = nil
    let opened = try Self.open(folder, clock)
    copies = opened.0
    journal = opened.1
    try await sendListens()
  }

  /// `answerNativePause`: only a Watch that is playing says where it is.
  func answerPause() async throws -> (place: Double, at: Date)? {
    guard let current = session, current.isPlaying else { return nil }
    try await pause()
    return (current.place, clock.now)
  }

  // MARK: The phone

  func receive(_ message: RSSHandoverMessage) async throws {
    guard case .offer(let offer) = message else { return }
    guard case .applied(_, _, let dropped) = try await copies.apply(offer) else { return }
    if dropped.isEmpty == false { try await close() }
    for copy in await copies.pendingDownloads() {
      let file = folder.appending(path: "download")
      try Data([1, 2, 3, 4]).write(to: file)
      _ = try await copies.commitDownloadedFile(
        selection: copy.selection, revision: copy.revision, temporaryFileURL: file, acceptedBytes: 4)
    }
    try await journal.retainOnly(Set(await copies.entries().filter { $0.state != .removed }.map(\.selection)))
    try await sendInventory()
  }

  private func report() {
    outbox.removeAll { if case .watchHasIt = $0 { true } else { false } }
    if session != nil { outbox.append(.watchHasIt) }
  }

  private func sendListens() async throws {
    let open = await session?.lifecycle.openRowID
    let entries = try await journal.pendingReport(excluding: Set([open].compactMap(\.self)))
    guard entries.isEmpty == false else { return }
    outbox.append(.listens(entries))
    try await journal.markReported(entries)
  }

  private func sendInventory() async throws {
    sequence += 1
    let entries = await copies.entries().map {
      RSSWatchInventory.Entry(
        episodeId: 0, revision: Int64($0.revision), state: $0.state == .removed ? .removed : .ready,
        committedBytes: $0.committedBytes)
    }
    outbox.append(
      .inventory(
        RSSWatchInventory(
          watchInstallID: Self.installID, sequence: sequence, acknowledgedGeneration: await copies.appliedGeneration,
          acceptsCopies: true, entries: entries, budgetTotalBytes: 2_000_000_000, budgetUsedBytes: 0,
          observedAt: clock.now)))
  }
}
