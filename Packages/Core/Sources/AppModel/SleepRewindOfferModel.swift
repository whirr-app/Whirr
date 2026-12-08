import Foundation
import Observation
import Persistence
import PlayerCore

/// Sleep rewind: records which book position played at which
/// clock time while the setting is on, and the morning after offers to play from a little before
/// Health says the listener fell asleep. Nothing moves without the listener's tap.
///
/// It arms when a book's stretch of listening stops after at least ten minutes, checks when the
/// expanded player opens for that book half an hour or more later or when Health reports new sleep
/// data, and retires the candidate after ten minutes of listening to the book since, when another
/// item plays, the offer is answered, or 18 hours pass. The Watch often syncs the night after the
/// first morning open, so a first play must not end the chance of an offer.
@MainActor
@Observable
public final class SleepRewindOfferModel {
  /// What the expanded player's banner shows, or nil.
  public private(set) var offer: SleepRewindTarget?
  public private(set) var isEnabled: Bool

  /// How the Look Back tip may behave for a book's open while sleep rewind decides.
  public enum LookBackTipGate: Sendable, Equatable {
    /// Behave as without sleep rewind.
    case open
    /// A check is pending or the offer is showing: leave the pending tip alone.
    case held
    /// The offer was accepted: consume the pending tip without showing it.
    case consumed
  }

  static let armingThreshold: Double = 10 * 60
  /// Listening to the candidate book after it stopped that retires the candidate.
  static let listeningAllowance: Double = 10 * 60
  static let checkDelay: TimeInterval = 30 * 60
  static let candidateLifetime: TimeInterval = 18 * 60 * 60
  static let sleepWindowPadding: TimeInterval = 60 * 60
  /// How far back a check reads the trace for the candidate's stretch.
  static let traceLookBack: TimeInterval = 24 * 60 * 60
  /// How far back Settings looks for any sleep at all.
  static let recentSleepWindow: TimeInterval = 7 * 24 * 60 * 60

  @ObservationIgnored private let traceStore: any ListeningTraceStoring
  @ObservationIgnored private let sleepData: any SleepDataReading
  @ObservationIgnored private let preferences: any SleepRewindPreferences
  @ObservationIgnored private let playback: PlaybackModel
  @ObservationIgnored private let now: @MainActor () -> Date
  @ObservationIgnored private let recorder: ListeningTraceRecorder
  @ObservationIgnored private var sampler = ListeningTraceSampler()
  /// The item an open is checking, so the tip holds until the check settles.
  private var checkingItemID: String?
  /// Items a check is reading for, and those whose overlapping check was skipped (revision 6).
  @ObservationIgnored private var checksInFlight: Set<String> = []
  @ObservationIgnored private var recheckRequested: Set<String> = []
  private var acceptedItemID: String?
  /// The trace stretch the offer was resolved from, for `sleptThroughWindow`; cleared with `offer`.
  @ObservationIgnored private var offerStretch: [SleepRewindResolver.Run]?
  /// Health's change observation, open while the setting is on. Nil once its stream
  /// ends, so the next foreground can open another.
  @ObservationIgnored private var sleepDataChangesTask: Task<Void, Never>?
  /// Which observation `sleepDataChangesTask` is, so an ended one clears only itself.
  @ObservationIgnored private var sleepDataChangesGeneration = 0

  /// The item whose slept-through sheet is showing, set by the App while it is presented. Holds the
  /// Look Back tip, since a play can retire the offer while the sheet stays up.
  public var sleptThroughSheetItemID: String?

  public init(
    dependencies: SleepRewindDependencies, playback: PlaybackModel,
    now: @escaping @MainActor () -> Date = { Date() }
  ) {
    traceStore = dependencies.traceStore
    sleepData = dependencies.sleepData
    preferences = dependencies.preferences
    self.playback = playback
    self.now = now
    recorder = ListeningTraceRecorder(store: dependencies.traceStore)
    isEnabled = dependencies.preferences.isEnabled
    playback.onTraceEvent = { [weak self] event, rate in
      self?.trace(event, rate: rate)
    }
    if isEnabled {
      recorder.prune(now: now())
      observeSleepDataChanges()
    }
  }

  /// Whether the device can read sleep at all. Settings hides the row and the tip offers nothing
  /// when it cannot.
  public var isHealthDataAvailable: Bool { sleepData.isAvailable }

  // MARK: - Setting

  /// Turning it on asks for Health access; whatever the answer, it stays on, since a denial cannot
  /// be detected. Turning it off clears the trace and any candidate or offer.
  public func setEnabled(_ enabled: Bool) async {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    preferences.isEnabled = enabled
    if enabled {
      observeSleepDataChanges()
      await sleepData.requestAccess()
    } else {
      sleepDataChangesTask?.cancel()
      sleepDataChangesTask = nil
      sampler.reset()
      preferences.candidate = nil
      offer = nil
      offerStretch = nil
      checkingItemID = nil
      recorder.clear()
    }
  }

  // MARK: - Tracing

  func trace(_ event: PlaybackProgressEvent, rate: Double) {
    guard isEnabled else { return }
    let at = now()
    if event.phase == .playing, event.listenedDelta > 0, let candidate = preferences.candidate {
      listened(event, to: candidate)
    }
    let step = sampler.ingest(
      ListeningTraceSampler.Input(
        itemID: event.itemId, episodeID: event.episodeID, phase: event.phase,
        position: event.currentTime, listenedDelta: event.listenedDelta,
        sleepTimerExpired: event.sleepTimerExpiry == .expired, rate: rate, now: at))
    recorder.record(step.samples, now: at)
    if let end = step.stretchEnd, end.playedSeconds >= Self.armingThreshold {
      preferences.candidate = SleepRewindCandidate(itemID: end.itemID, closedAt: end.endedAt)
      acceptedItemID = nil
    }
  }

  // MARK: - Checking

  public func lookBackTipGate(for itemID: String) -> LookBackTipGate {
    if acceptedItemID == itemID { return .consumed }
    if checkingItemID == itemID || offer?.itemID == itemID || sleptThroughSheetItemID == itemID {
      return .held
    }
    return .open
  }

  /// The App consumed the pending tip for an accepted offer; later opens behave as without sleep
  /// rewind, so a later sleep-timer pause still earns the tip.
  public func lookBackTipConsumed(itemID: String) {
    if acceptedItemID == itemID { acceptedItemID = nil }
  }

  /// Called synchronously when the expanded player opens for a book, before the Look Back tip
  /// decides: holds the tip while a check is due. Returns whether a check is due.
  @discardableResult
  public func playerOpened(itemID: String) -> Bool {
    guard offer?.itemID != itemID else { return false }
    guard isDue(itemID: itemID) else { return false }
    checkingItemID = itemID
    return true
  }

  /// Reads the night's sleep and resolves the offer for `itemID`. An empty read keeps the candidate
  /// for a later open, so a Watch that syncs late is still caught.
  ///
  /// Opens, foregrounds and Health changes can overlap. A check for an item already reading returns
  /// at once and asks the running one to read again if it finds nothing, so a night that lands
  /// mid-read is not dropped.
  public func check(itemID: String) async {
    // Before the defer: a skipped check must not release the tip hold the running one keeps.
    guard checksInFlight.contains(itemID) == false else {
      recheckRequested.insert(itemID)
      return
    }
    defer { if checkingItemID == itemID { checkingItemID = nil } }
    guard isDue(itemID: itemID) else { return }
    checksInFlight.insert(itemID)
    defer { checksInFlight.remove(itemID) }
    recheckRequested.remove(itemID)
    await resolveOffer(itemID: itemID)
    if recheckRequested.remove(itemID) != nil, offer?.itemID != itemID, isDue(itemID: itemID) {
      await resolveOffer(itemID: itemID)
    }
  }

  /// One read of the trace and the night's sleep for a due candidate, and the offer it resolves.
  private func resolveOffer(itemID: String) async {
    guard let candidate = preferences.candidate, let position = currentPosition(itemID: itemID)
    else { return }
    await recorder.settle()
    let samples =
      (try? await traceStore.samples(
        itemID: itemID, from: candidate.closedAt.addingTimeInterval(-Self.traceLookBack),
        to: candidate.closedAt)) ?? []
    guard let first = samples.first, let last = samples.last else { return }
    let window = DateInterval(
      start: first.recordedAt,
      end: max(last.recordedAt, first.recordedAt).addingTimeInterval(Self.sleepWindowPadding))
    let intervals = await sleepData.sleepIntervals(in: window)
    // The counters move with every tick while Health is read; only a new night or none voids it.
    guard let latest = preferences.candidate, latest.isSameNight(as: candidate), isEnabled
    else { return }
    let resolved = SleepRewindResolver.resolve(
      samples: samples, intervals: intervals, currentPosition: position,
      resumedFrom: latest.resumedFrom)
    offerStretch = resolved == nil ? nil : SleepRewindResolver.lastStretch(of: samples)
    offer = resolved
  }

  /// Whether Health holds any sleep from the last seven days, for Settings' no-sleep line. False
  /// with the setting off, when nothing is read. Only the answer leaves: the intervals are dropped
  /// here (SECURITY.md rule 22). A denial reads as none (F5).
  public func hasRecentSleep() async -> Bool {
    guard isEnabled, sleepData.isAvailable else { return false }
    let end = now()
    let intervals = await sleepData.sleepIntervals(
      in: DateInterval(start: end.addingTimeInterval(-Self.recentSleepWindow), end: end))
    return intervals.contains { $0.kind == .asleep && $0.end > $0.start }
  }

  /// The book around the offer's onset for the slept-through sheet, or nil without an offer. A
  /// snapshot: the App takes it when the banner appears, and it outlives the offer.
  public var sleptThroughWindow: SleptThroughWindow? {
    guard let offer, let offerStretch else { return nil }
    return SleptThroughWindow(target: offer, stretch: offerStretch)
  }

  /// Plays from the offer's target.
  public func accept() async {
    guard let offer else { return }
    await accept(from: offer.position)
  }

  /// Accepts the offer, playing from `position` rather than its target: a sentence tapped in the
  /// slept-through sheet. A restored book is loaded first; `startOrSeek` would not play.
  public func accept(from position: Double) async {
    guard let offer else { return }
    self.offer = nil
    offerStretch = nil
    acceptedItemID = offer.itemID
    preferences.candidate = nil
    if playback.isLoaded(itemID: offer.itemID, episodeID: nil) == false {
      guard await playback.loadForLookBack(itemID: offer.itemID) else { return }
    }
    playback.play(fromGlobalOffset: position)
  }

  /// Not Now: retires the candidate.
  public func dismiss() {
    guard offer != nil else { return }
    offer = nil
    offerStretch = nil
    preferences.candidate = nil
  }

  /// The app came to the foreground: reopens Health's observation if it ended. HealthKit ends it on
  /// any error, such as Health being unreadable while the phone was locked, and a night that syncs
  /// while the app is open would otherwise wait for the next open or foreground. Not reopened when
  /// it ends, so a lasting error such as a denial does not spin.
  public func resumeObservingSleepData() {
    guard isEnabled else { return }
    observeSleepDataChanges()
  }

  var isObservingSleepData: Bool { sleepDataChangesTask != nil }

  /// Waits for every trace write queued so far.
  func settleRecording() async {
    await recorder.settle()
  }

  // MARK: - Internals

  /// A playing tick while a candidate waits: another item retires it; its own book records where
  /// it resumed and retires it once the allowance is spent.
  private func listened(_ event: PlaybackProgressEvent, to candidate: SleepRewindCandidate) {
    guard event.itemId == candidate.itemID, event.episodeID == nil else {
      retire()
      return
    }
    var updated = candidate
    if updated.resumedFrom == nil { updated.resumedFrom = event.currentTime }
    updated.listenedSince += event.listenedDelta
    if updated.listenedSince >= Self.listeningAllowance {
      retire()
    } else {
      preferences.candidate = updated
    }
  }

  /// One observation while the setting is on. A change checks a due candidate whose offer is not
  /// already showing; the read is cheap, and a change that is not sleep resolves as before.
  private func observeSleepDataChanges() {
    guard sleepDataChangesTask == nil else { return }
    let changes = sleepData.sleepDataChanges()
    sleepDataChangesGeneration += 1
    let generation = sleepDataChangesGeneration
    sleepDataChangesTask = Task { [weak self] in
      for await _ in changes {
        guard let self else { return }
        guard let itemID = self.preferences.candidate?.itemID, self.offer?.itemID != itemID,
          self.isDue(itemID: itemID)
        else { continue }
        await self.check(itemID: itemID)
      }
      guard let self, self.sleepDataChangesGeneration == generation else { return }
      self.sleepDataChangesTask = nil
    }
  }

  private func isDue(itemID: String) -> Bool {
    guard isEnabled, let candidate = preferences.candidate, candidate.itemID == itemID else {
      return false
    }
    let age = now().timeIntervalSince(candidate.closedAt)
    if age >= Self.candidateLifetime {
      preferences.candidate = nil
      return false
    }
    guard age >= Self.checkDelay else { return false }
    return playback.isLoaded(itemID: itemID, episodeID: nil)
      || playback.isRestoredAudiobook(itemID: itemID)
  }

  /// The book's position now: the live playhead when loaded, the restored bookmark otherwise.
  private func currentPosition(itemID: String) -> Double? {
    guard
      playback.isLoaded(itemID: itemID, episodeID: nil)
        || playback.isRestoredAudiobook(itemID: itemID)
    else { return nil }
    return playback.displayedPositionSeconds(itemID: itemID, episodeID: nil, persisted: 0)
  }

  private func retire() {
    preferences.candidate = nil
    offer = nil
    offerStretch = nil
    checkingItemID = nil
  }
}
