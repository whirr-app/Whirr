import AdSkip
import Foundation
import Persistence

/// Generates the listener's transcript of a downloaded episode on request, one episode at a time,
/// and keeps the stored transcripts in step with the downloads.
///
/// A session holds the shared `TranscriberGate` for its whole life, paused or not. A hold (Low
/// Power Mode, serious heat) pauses its feed; a hold that outlasts `pauseLimit`, the app leaving
/// the foreground while nothing plays, a removed download or the listener's cancel ends it at a
/// checkpoint: what was final is saved, and a later session resumes a pad before the first
/// uncovered second. A request survives a checkpoint, and runs again once the app is in the
/// foreground and the conditions allow. In the background a session starts only under a grant:
/// an overnight run (`transcribeOvernight`) or a listener grant
/// (`runListenerRequestsInBackground`). A grant never claims the foreground, so a background
/// refusal stays a checkpoint and never marks the file failed.
///
/// The transcript is user content: never log its words.
public actor EpisodeTranscriptCoordinator: CompleteEpisodeTranscriptReading {
  public struct Dependencies: Sendable {
    public var store: EpisodeTranscriptStore
    public var session: any EpisodeTranscriptSessionRunning
    public var gate: TranscriberGate
    public var fingerprinting: any AdSkipFileFingerprinting
    public var transcriberRevision: String
    /// Progress is written at most this often while a session runs, and at every checkpoint.
    public var saveInterval: TimeInterval
    /// How long a held session keeps its analyser before it checkpoints.
    public var pauseLimit: Duration
    /// How long a listener grant may go without progress before it ends.
    public var grantIdleLimit: Duration
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (Duration) async throws -> Void

    public init(
      store: EpisodeTranscriptStore, session: any EpisodeTranscriptSessionRunning,
      gate: TranscriberGate,
      fingerprinting: any AdSkipFileFingerprinting = FileSystemAdSkipFingerprinting(),
      transcriberRevision: String, saveInterval: TimeInterval = 10,
      pauseLimit: Duration = .seconds(300), grantIdleLimit: Duration = .seconds(300),
      now: @escaping @Sendable () -> Date = Date.init,
      sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
      self.store = store
      self.session = session
      self.gate = gate
      self.fingerprinting = fingerprinting
      self.transcriberRevision = transcriberRevision
      self.saveInterval = saveInterval
      self.pauseLimit = pauseLimit
      self.grantIdleLimit = grantIdleLimit
      self.now = now
      self.sleep = sleep
    }
  }

  /// Counts for the debug trigger's measurement: never words.
  public struct Counts: Sendable, Equatable {
    public var sessions = 0
    public var checkpoints = 0
    public var holds = 0
    /// Leading words of a resumed session dropped as a repeat of the word before the join.
    public var joinRepeatsDropped = 0
    /// Final results the session delivered, and progress saves with their total and longest
    /// duration (each rewrites the whole transcript, so these grow with coverage).
    public var finalResults = 0
    public var saves = 0
    public var saveSeconds = 0.0
    public var maxSaveSeconds = 0.0
  }

  struct Summary: Equatable {
    var state: EpisodeTranscriptState
    var coveredThrough: Double
    var duration: Double

    var covered: Double {
      duration > 0 ? min(1, max(0, coveredThrough / duration)) : 0
    }
  }

  struct Running {
    let identity: AdSkipEpisodeIdentity
    /// `.filler` for an overnight episode, `.session` for the listener's request.
    let claimant: TranscriberGate.Claimant
    let task: Task<Void, Never>
    let hold: EpisodeTranscriptHold
    var pauseTimer: Task<Void, Never>?
    /// False while it waits at the gate for ad skip's call in flight.
    var hasGate = false
    /// Whether it has been held: a held analyser idles and may not survive to resume.
    var wasHeld = false
  }

  /// The transcript a session is adding to, in memory.
  struct Active {
    let identity: AdSkipEpisodeIdentity
    let fingerprint: EpisodeTranscriptFingerprint
    var words: [TranscriptWord]
    var coveredThrough: Double
    var duration: Double
    /// Where this session's words begin: a word belongs to it when its midpoint is at or after.
    let sessionStart: Double
    /// True until the session's first kept word, which may repeat the word before the join.
    var isAtJoin: Bool
    var hasUnsavedWords = false
    var lastSaved: Date
  }

  enum Outcome {
    case finished
    case stopped
    /// A session that would not start or run in the background under a grant: a checkpoint that
    /// also ends the grant.
    case refused
    case deferred
    case failed
  }

  struct Observer {
    let identity: AdSkipEpisodeIdentity
    let continuation: AsyncStream<EpisodeTranscriptStatus>.Continuation
    var last: EpisodeTranscriptStatus?
  }

  struct IdentityObserver {
    let itemID: String
    let episodeID: String
    let continuation: AsyncStream<AdSkipEpisodeIdentity?>.Continuation
    var last: AdSkipEpisodeIdentity?
  }

  let dependencies: Dependencies
  var localEpisodes: [AdSkipEpisodeIdentity: AdSkipLocalEpisode] = [:]
  private var hasLocalEpisodes = false
  private var pauseReason: EpisodeTranscriptStatus.PauseReason? = .checking
  private var readPauseReason: (@Sendable () -> EpisodeTranscriptStatus.PauseReason?)?
  private var conditionRecheck: Task<Void, Never>?
  var isAllowed: Bool { pauseReason == nil }
  var isForeground = false
  private var isPlaying = false
  private var isDeferred = false
  var requests: [AdSkipEpisodeIdentity] = []
  var summaries: [AdSkipEpisodeIdentity: Summary] = [:]
  var running: Running?
  var active: Active?
  var observers: [UInt64: Observer] = [:]
  var identityObservers: [UInt64: IdentityObserver] = [:]
  var completeObservers: [UInt64: AsyncStream<AdSkipEpisodeIdentity>.Continuation] = [:]
  private var nextObserverID: UInt64 = 0
  private var feeders: [Task<Void, Never>] = []
  var cleanup: Task<Void, Never>?
  var isCleanupOwed = false
  var hasSwept = false
  /// True while Look Back has the recogniser: no session starts, whichever input calls `pump()`.
  /// Open yields: Look Back, Pick Up and read-along each hold one, and read-along's spans theirs.
  /// No session starts until every one is resumed.
  private var yieldCount = 0
  var startedAt: Date?
  private var counts = Counts()
  /// The overnight run in progress, if any: its queue, allowance and what it has done.
  var overnight: OvernightRun?
  /// The listener grant in progress, if any: what it covers and what it has reported.
  var listenerGrant: ListenerGrant?
  var isListeningForContention = false

  public init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  // MARK: - Inputs

  /// Feeds the inputs from their streams for the life of the process. Idempotent.
  /// Register notifications before the initial read so a transition cannot fall between them.
  public func start(
    localEpisodes: AsyncStream<[AdSkipLocalEpisode]>, conditionChanges: AsyncStream<Void>,
    readPauseReason: @escaping @Sendable () -> EpisodeTranscriptStatus.PauseReason?,
    isForeground: AsyncStream<Bool>, isPlaying: AsyncStream<Bool>
  ) {
    guard feeders.isEmpty else { return }
    startedAt = dependencies.now()
    self.readPauseReason = readPauseReason
    refreshConditions()
    feeders = [
      Task { [weak self] in
        for await episodes in localEpisodes { await self?.setLocalEpisodes(episodes) }
      },
      Task { [weak self] in
        for await _ in conditionChanges { await self?.refreshConditions() }
      },
      Task { [weak self] in
        for await foreground in isForeground { await self?.setForeground(foreground) }
      },
      Task { [weak self] in
        for await playing in isPlaying { await self?.setPlaying(playing) }
      },
    ]
  }

  public func setLocalEpisodes(_ episodes: [AdSkipLocalEpisode]) {
    if startedAt == nil { startedAt = dependencies.now() }
    localEpisodes = Dictionary(episodes.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
    hasLocalEpisodes = true
    requests.removeAll { isEligible($0) == false }
    if let running, isEligible(running.identity) == false {
      running.task.cancel()
    }
    scheduleCleanup()
    publish()
    publishIdentities()
    pump()
  }

  private func refreshConditions() {
    guard let readPauseReason else { return }
    setPauseReason(readPauseReason())
  }

  /// A missed notification must not leave a request held after the device recovers.
  /// Only wake while there is work. The checkpoint timer remains independent of this check.
  private func scheduleConditionRecheck() {
    guard readPauseReason != nil, !isAllowed,
      running != nil || !requests.isEmpty || overnight != nil
    else {
      conditionRecheck?.cancel()
      conditionRecheck = nil
      return
    }
    guard conditionRecheck == nil else { return }
    let sleep = dependencies.sleep
    conditionRecheck = Task { [weak self] in
      do { try await sleep(.seconds(15)) } catch { return }
      await self?.recheckConditions()
    }
  }

  private func recheckConditions() {
    guard !Task.isCancelled else { return }
    conditionRecheck = nil
    refreshConditions()
    scheduleConditionRecheck()
  }

  func setPauseReason(_ reason: EpisodeTranscriptStatus.PauseReason?) {
    guard pauseReason != reason else { return }
    pauseReason = reason
    let allowed = isAllowed
    if allowed { isDeferred = false }
    if var running {
      if allowed {
        running.pauseTimer?.cancel()
        running.pauseTimer = nil
        running.hold.set(false)
      } else if running.hold.isHeld == false {
        running.hold.set(true)
        running.wasHeld = true
        counts.holds += 1
        running.pauseTimer = pauseTimer(for: running.identity)
      }
      self.running = running
    }
    publish()
    pump()
  }

  /// Each move to the foreground also retries a deferred request: the speech asset may have
  /// arrived meanwhile.
  public func setForeground(_ foreground: Bool) {
    isForeground = foreground
    if foreground { isDeferred = false }
    checkpointIfNotLive()
    publish()
    pump()
  }

  public func setPlaying(_ playing: Bool) {
    isPlaying = playing
    checkpointIfNotLive()
  }

  // MARK: - Listener

  /// Asks for `identity`'s transcript, or for it again after a failure. Ignored for an episode
  /// that is not eligible or is already transcribed.
  public func request(_ identity: AdSkipEpisodeIdentity) {
    guard isEligible(identity), summaries[identity]?.state != .complete else { return }
    if requests.contains(identity) == false { requests.append(identity) }
    joinListenerGrant(identity)
    refreshConditions()
    // The listener goes first: an overnight session makes way at a checkpoint and resumes after.
    if let running, running.claimant == .filler, running.identity != identity {
      running.task.cancel()
    }
    publish()
    pump()
  }

  /// Withdraws a request; a running session checkpoints.
  public func cancel(_ identity: AdSkipEpisodeIdentity) {
    requests.removeAll { $0 == identity }
    if let running, running.identity == identity { running.task.cancel() }
    publish()
    settleListenerGrant()
    scheduleConditionRecheck()
  }

  /// Makes way for Look Back: the running session, if any, stops at a checkpoint as it does on
  /// leaving the foreground (what was final is saved, the request is kept), and no session starts
  /// until every yield has had its `resumeAfterLookBack()`. Returns once that session has finished
  /// and released the gate.
  public func yieldForLookBack() async {
    yieldCount += 1
    guard let running else { return }
    running.task.cancel()
    await running.task.value
  }

  /// Ends one yield; once none is open, a request stopped by them resumes a pad before its first
  /// uncovered second. A resume with no open yield does nothing.
  public func resumeAfterLookBack() {
    guard yieldCount > 0 else { return }
    yieldCount -= 1
    guard yieldCount == 0 else { return }
    pump()
  }

  /// Retries a request deferred for the speech asset.
  public func retry() {
    isDeferred = false
    publish()
    pump()
  }

  public func status(for identity: AdSkipEpisodeIdentity) -> EpisodeTranscriptStatus {
    guard isEligible(identity) else { return .unavailable }
    let summary = summaries[identity]
    if summary?.state == .complete { return .complete }
    let covered = summary?.covered ?? 0
    if let running, running.identity == identity {
      guard running.hasGate else { return .waiting(.queued, covered: covered) }
      if let pauseReason { return .waiting(.held(pauseReason), covered: covered) }
      return .generating(covered: covered)
    }
    if requests.contains(identity) {
      if isDeferred { return .waiting(.deferred, covered: covered) }
      if let pauseReason { return .waiting(.held(pauseReason), covered: covered) }
      return .waiting(.queued, covered: covered)
    }
    switch summary?.state {
    case .failed: return .failed
    case .partial: return .stopped(covered: covered)
    case .complete, nil: return .notStarted
    }
  }

  /// The status now, then on every change.
  public func statusChanges(of identity: AdSkipEpisodeIdentity) -> AsyncStream<EpisodeTranscriptStatus> {
    let (stream, continuation) = AsyncStream<EpisodeTranscriptStatus>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    nextObserverID += 1
    let id = nextObserverID
    let current = status(for: identity)
    continuation.yield(current)
    observers[id] = Observer(identity: identity, continuation: continuation, last: current)
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeObserver(id) }
    }
    return stream
  }

  /// The eligible downloaded episode behind the player's item and episode: now, then on every
  /// change. Nil when it is not downloaded, not eligible, or downloaded under two accounts, which
  /// identity alone cannot tell apart.
  public func identityChanges(
    itemID: String, episodeID: String
  ) -> AsyncStream<AdSkipEpisodeIdentity?> {
    let (stream, continuation) = AsyncStream<AdSkipEpisodeIdentity?>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    nextObserverID += 1
    let id = nextObserverID
    let current = eligibleIdentity(itemID: itemID, episodeID: episodeID)
    continuation.yield(current)
    identityObservers[id] = IdentityObserver(
      itemID: itemID, episodeID: episodeID, continuation: continuation, last: current)
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeIdentityObserver(id) }
    }
    return stream
  }

  public func currentCounts() -> Counts { counts }

  var hasCompletedFirstCleanup: Bool { hasSwept }

  /// The words so far: the running session's in memory, else the stored transcript.
  public func transcript(for identity: AdSkipEpisodeIdentity) async throws -> StoredTranscript? {
    if let active, active.identity == identity { return stored(active) }
    return try await dependencies.store.transcript(for: identity)?.transcript
  }

  public func completeTranscript(
    for identity: AdSkipEpisodeIdentity
  ) async -> CompleteEpisodeTranscript? {
    guard let episode = localEpisodes[identity],
      let entry = try? await dependencies.store.transcript(for: identity),
      entry.record.state == .complete, let fileName = entry.record.transcriptFileName,
      let current = dependencies.fingerprinting.fingerprint(ofFileAt: episode.fileURL),
      current.byteSize == entry.record.fileByteSize,
      current.modificationTime == entry.record.fileModificationTime
    else { return nil }
    return CompleteEpisodeTranscript(fileName: fileName, transcript: entry.transcript.transcript)
  }

  public func completeTranscriptChanges() -> AsyncStream<AdSkipEpisodeIdentity> {
    let (stream, continuation) = AsyncStream<AdSkipEpisodeIdentity>.makeStream()
    nextObserverID += 1
    let id = nextObserverID
    completeObservers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeCompleteObserver(id) }
    }
    return stream
  }

  private func removeCompleteObserver(_ id: UInt64) {
    completeObservers[id] = nil
  }

  func publishCompleteChange(_ identity: AdSkipEpisodeIdentity) {
    for continuation in completeObservers.values { continuation.yield(identity) }
  }

  // MARK: - Sessions

  func isEligible(_ identity: AdSkipEpisodeIdentity) -> Bool {
    guard let episode = localEpisodes[identity] else { return false }
    return ShowLanguagePolicy.isAnalysable(languageTag: episode.languageTag)
  }

  func pump() {
    defer { scheduleConditionRecheck() }
    requests.removeAll { summaries[$0]?.state == .complete }
    // Before the guard: a grant must be able to end while a session runs or before the sweep.
    settleListenerGrant()
    guard running == nil, hasSwept else { return }
    settleOvernight()
    guard yieldCount == 0, isAllowed, isForeground || hasBackgroundGrant, isDeferred == false,
      let (identity, claimant) = nextSession(), let episode = localEpisodes[identity]
    else { return }
    let hold = EpisodeTranscriptHold()
    running = Running(
      identity: identity, claimant: claimant,
      task: Task { await self.run(episode, claimant: claimant, hold: hold) }, hold: hold)
    if claimant == .filler { overnight?.started(identity) }
    counts.sessions += 1
    publish()
  }

  /// The listener's request first, then the overnight run's next episode.
  private func nextSession() -> (AdSkipEpisodeIdentity, TranscriberGate.Claimant)? {
    if let identity = requests.first { return (identity, .session) }
    if let overnight, overnight.ending == nil, let identity = overnight.queue.first {
      return (identity, .filler)
    }
    return nil
  }

  private func run(
    _ episode: AdSkipLocalEpisode, claimant: TranscriberGate.Claimant, hold: EpisodeTranscriptHold
  ) async {
    let identity = episode.identity
    let outcome: Outcome
    do {
      let start = try await prepare(episode)
      try await dependencies.gate.acquire(for: claimant)
      running?.hasGate = true
      publish()
      do {
        try await dependencies.session.transcribe(
          fileAt: episode.fileURL, from: start, hold: hold
        ) { [weak self] event in
          await self?.handle(event, for: identity)
        }
        await dependencies.gate.release()
      } catch {
        await dependencies.gate.release()
        throw error
      }
      outcome = .finished
    } catch is CancellationError {
      outcome = .stopped
    } catch is AdSkipAnalysisDeferred {
      outcome = .deferred
    } catch {
      // A recogniser that will not start in the background is waiting for the foreground, and
      // one that did not survive a hold is owed a resume; neither is a failure of the file.
      if isForeground && running?.wasHeld != true {
        outcome = .failed
      } else {
        outcome = hasBackgroundGrant && isForeground == false ? .refused : .stopped
      }
    }
    // A checkpoint arrives as this task's cancellation, and the database refuses a write from a
    // cancelled task, so the save runs in a task of its own.
    await Task { await self.finish(identity, outcome) }.value
  }

  /// Loads what earlier sessions kept for this file and returns where this session starts.
  private func prepare(_ episode: AdSkipLocalEpisode) async throws -> Double {
    guard let current = dependencies.fingerprinting.fingerprint(ofFileAt: episode.fileURL) else {
      throw CancellationError()
    }
    let fingerprint = EpisodeTranscriptFingerprint(
      fileByteSize: current.byteSize, fileModificationTime: current.modificationTime)
    var words: [TranscriptWord] = []
    var coveredThrough = 0.0
    var duration = 0.0
    if let entry = try await dependencies.store.transcript(for: episode.identity),
      entry.record.fingerprint == fingerprint, entry.record.state == .partial
    {
      words = entry.transcript.words.map { TranscriptWord(text: $0.text, start: $0.start, end: $0.end) }
      coveredThrough = entry.transcript.coverage.first?.end ?? 0
      duration = entry.transcript.duration
    }
    try Task.checkCancellation()
    active = Active(
      identity: episode.identity, fingerprint: fingerprint, words: words,
      coveredThrough: coveredThrough, duration: duration, sessionStart: coveredThrough,
      isAtJoin: words.isEmpty == false, lastSaved: dependencies.now())
    return max(0, coveredThrough - TranscriptionWindows.padSeconds)
  }

  private func handle(_ event: EpisodeTranscriptSessionEvent, for identity: AdSkipEpisodeIdentity) async {
    guard var active, active.identity == identity else { return }
    switch event {
    case .started(let duration):
      active.duration = duration
    case .finalized(let words, let through):
      counts.finalResults += 1
      for word in words where (word.start + word.end) / 2 >= active.sessionStart {
        if active.isAtJoin {
          active.isAtJoin = false
          if let last = active.words.last, TranscriptJoin.repeats(word, last) {
            counts.joinRepeatsDropped += 1
            continue
          }
        }
        active.words.append(word)
        active.hasUnsavedWords = true
      }
      if through > active.coveredThrough {
        countOvernightCoverage(through - active.coveredThrough, of: identity)
        active.coveredThrough = through
        active.hasUnsavedWords = true
      }
    }
    self.active = active
    summaries[identity] = Summary(
      state: .partial, coveredThrough: active.coveredThrough, duration: active.duration)
    if active.hasUnsavedWords,
      dependencies.now().timeIntervalSince(active.lastSaved) >= dependencies.saveInterval
    {
      await save(isComplete: false)
    }
    publish()
  }

  private func finish(_ identity: AdSkipEpisodeIdentity, _ outcome: Outcome) async {
    // Only the listener's own session ends a listener grant; a filler refusal ends only the night.
    let isListenerSession = running?.claimant == .session
    running?.pauseTimer?.cancel()
    switch outcome {
    case .finished:
      if var active, active.identity == identity, isCurrent(active) {
        active.coveredThrough = max(active.coveredThrough, active.duration)
        self.active = active
        await save(isComplete: true)
      }
      requests.removeAll { $0 == identity }
      overnight?.finished(identity)
    case .stopped:
      await saveIfStillCurrent(identity)
      counts.checkpoints += 1
    case .refused:
      await saveIfStillCurrent(identity)
      counts.checkpoints += 1
      overnight?.end(.refused)
      if isListenerSession { listenerGrant?.end(.refused) }
    case .deferred:
      isDeferred = true
      await saveIfStillCurrent(identity)
      overnight?.end(.refused)
      if isListenerSession { listenerGrant?.end(.deferred) }
    case .failed:
      requests.removeAll { $0 == identity }
      overnight?.dropped(identity)
      if let active, active.identity == identity {
        do {
          try await dependencies.store.markFailed(
            identity, fingerprint: active.fingerprint,
            transcriberRevision: dependencies.transcriberRevision, at: dependencies.now())
          summaries[identity] = Summary(state: .failed, coveredThrough: 0, duration: 0)
        } catch {
          summaries[identity] = nil
        }
      }
    }
    active = nil
    running = nil
    publish()
    pump()
  }

  /// A checkpoint keeps what was final, unless the download it belongs to has gone or changed.
  private func saveIfStillCurrent(_ identity: AdSkipEpisodeIdentity) async {
    guard let active, active.identity == identity, active.hasUnsavedWords, isCurrent(active) else {
      return
    }
    await save(isComplete: false)
  }

  /// Whether the download `active` is transcribing is still there, unchanged.
  func isCurrent(_ active: Active) -> Bool {
    guard let episode = localEpisodes[active.identity],
      let current = dependencies.fingerprinting.fingerprint(ofFileAt: episode.fileURL)
    else { return false }
    return current.byteSize == active.fingerprint.fileByteSize
      && current.modificationTime == active.fingerprint.fileModificationTime
  }

  private func save(isComplete: Bool) async {
    guard var active else { return }
    let started = ContinuousClock.now
    defer {
      let elapsed = ContinuousClock.now - started
      let seconds =
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      counts.saves += 1
      counts.saveSeconds += seconds
      counts.maxSaveSeconds = max(counts.maxSaveSeconds, seconds)
    }
    do {
      try await dependencies.store.saveProgress(
        stored(active), for: active.identity, fingerprint: active.fingerprint,
        transcriberRevision: dependencies.transcriberRevision, isComplete: isComplete,
        at: dependencies.now())
      active.hasUnsavedWords = false
      active.lastSaved = dependencies.now()
      if self.active?.identity == active.identity {
        self.active?.hasUnsavedWords = false
        self.active?.lastSaved = active.lastSaved
      }
      summaries[active.identity] = Summary(
        state: isComplete ? .complete : .partial, coveredThrough: active.coveredThrough,
        duration: active.duration)
      if isComplete { publishCompleteChange(active.identity) }
    } catch {
      // Kept in memory; the next save or checkpoint tries again.
    }
  }

  private func stored(_ active: Active) -> StoredTranscript {
    StoredTranscript(
      words: active.words.map { StoredTranscriptWord(text: $0.text, start: $0.start, end: $0.end) },
      silences: [], duration: active.duration,
      coverage: [StoredTimeSpan(start: 0, end: min(active.coveredThrough, active.duration))])
  }

  private func pauseTimer(for identity: AdSkipEpisodeIdentity) -> Task<Void, Never> {
    let limit = dependencies.pauseLimit
    let sleep = dependencies.sleep
    return Task { [weak self] in
      do { try await sleep(limit) } catch { return }
      await self?.pauseLimitReached(identity)
    }
  }

  private func pauseLimitReached(_ identity: AdSkipEpisodeIdentity) {
    guard let running, running.identity == identity, running.hold.isHeld else { return }
    running.task.cancel()
  }

  /// Without the foreground, audio or a grant the process may be suspended at any moment:
  /// checkpoint now.
  func checkpointIfNotLive() {
    guard isForeground == false, isPlaying == false, hasBackgroundGrant == false, let running
    else { return }
    running.task.cancel()
  }
}
