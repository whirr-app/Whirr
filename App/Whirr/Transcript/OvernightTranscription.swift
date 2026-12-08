import AdSkip
import AppModel
import CryptoKit
import Foundation
import Persistence
import UIKit

/// Transcribe Overnight, off by default. Kept on this device, like Only While Charging:
/// whether the phone can spare the heat is a property of the phone, not the listener.
nonisolated enum TranscribeOvernightPreference {
  static let key = "com.remoteconcern.whirr.transcribeOvernight"

  static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
}

/// The overnight pass's last step: full transcripts of downloaded episodes once ad skip has
/// drained, on external power only, as filler below every other claimant of the recogniser.
@MainActor
enum OvernightTranscription {
  /// A night's caps: new episodes started, and audio transcribed.
  static let episodesPerNight = 10
  static let audioSecondsPerNight: Double = 6 * 60 * 60
  /// How many times one task hands the recogniser back to ad skip and starts again.
  static let maximumRounds = 4

  private static let budgetKey = "com.remoteconcern.whirr.overnightTranscriptionNight"

  /// Why a run did not start, or stopped before its first session.
  enum Skip: String, Codable, Sendable {
    case settingOff
    case adSkipBusy
    case notCharging
    case lowPowerMode
    case warm
    case unavailable
    case nightCapReached
    case nothingToDo
  }

  /// What the step did in one task: every round's report, and why it did not start if it didn't.
  struct Outcome: Equatable {
    var skip: Skip?
    var reports: [OvernightTranscriptionReport] = []
  }

  // MARK: - Conditions

  /// Nil when a run may start. Power always, whatever Only While Charging says (§4.4); heat and
  /// Low Power Mode as for ad skip; and only once ad skip has nothing left to do.
  static func skipReason(
    isEnabled: Bool, conditions: AdSkipAnalysisConditions.Snapshot, hasAdSkipDrained: Bool
  ) -> Skip? {
    guard isEnabled else { return .settingOff }
    guard conditions.isOnExternalPower else { return .notCharging }
    var charging = conditions
    charging.onlyWhileCharging = false
    switch AdSkipAnalysisConditions.pauseReason(charging) {
    case .lowPowerMode: return .lowPowerMode
    case .warm: return .warm
    case .notCharging, nil: break
    }
    return hasAdSkipDrained ? nil : .adSkipBusy
  }

  // MARK: - The night's budget

  /// Tonight's totals, kept in `UserDefaults` as a scheduling hint. Episodes are kept as digests,
  /// never as their server or feed ids.
  struct NightBudget: Codable, Equatable {
    var night: String
    var startedEpisodes: [String] = []
    var audioSeconds: Double = 0

    /// `previous` when it is tonight's, else a fresh night.
    static func tonight(_ previous: NightBudget?, night: String) -> NightBudget {
      if let previous, previous.night == night { return previous }
      return NightBudget(night: night)
    }

    mutating func record(_ report: OvernightTranscriptionReport) {
      for identity in report.started {
        let digest = OvernightTranscription.digest(identity)
        if startedEpisodes.contains(digest) == false { startedEpisodes.append(digest) }
      }
      audioSeconds += report.audioSeconds
    }

    func hasStarted(_ identity: AdSkipEpisodeIdentity) -> Bool {
      startedEpisodes.contains(OvernightTranscription.digest(identity))
    }
  }

  nonisolated static func digest(_ identity: AdSkipEpisodeIdentity) -> String {
    let key = [
      identity.source.rawValue, identity.accountId.map(String.init) ?? "", identity.itemID,
      identity.episodeID,
    ].joined(separator: "\u{1F}")
    return SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// Tonight's list: the order of §4.3, with episodes started earlier tonight counted toward the
  /// episode cap even once they are complete.
  static func tonightsEpisodes(
    incomplete: [AdSkipEpisodeIdentity], playing: ListeningIdentity?,
    upNext: [ListeningIdentity], hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint],
    budget: NightBudget
  ) -> [AdSkipEpisodeIdentity] {
    let resuming = Set(incomplete.filter(budget.hasStarted))
    let finishedEarlier = budget.startedEpisodes.count - resuming.count
    return OvernightTranscriptionOrder.episodes(
      candidates: incomplete, playing: playing, upNext: upNext, hints: hints,
      startedTonight: resuming, episodeCap: max(0, episodesPerNight - finishedEarlier))
  }

  // MARK: - Running

  /// The round in progress, so expiry can stop it and wait for its checkpoint.
  private static var current: Task<OvernightTranscriptionReport?, Never>?
  private static var currentSkip: Skip?

  /// Runs rounds until one ends for a reason other than ad skip wanting the recogniser, draining
  /// ad skip between rounds. Returns at once when the setting is off.
  static func run(adSkip: AdSkipCoordinator) async -> Outcome {
    guard TranscribeOvernightPreference.isEnabled() else { return Outcome(skip: .settingOff) }
    var outcome = Outcome()
    for _ in 0..<maximumRounds {
      guard Task.isCancelled == false else { break }
      if let skip = skipReason(
        isEnabled: TranscribeOvernightPreference.isEnabled(),
        conditions: AdSkipAnalysisConditions.current(),
        hasAdSkipDrained: await adSkip.hasDrainedForFiller)
      {
        if outcome.reports.isEmpty { outcome.skip = skip }
        break
      }
      currentSkip = nil
      let round = Task { await runRound() }
      current = round
      let report = await withTaskCancellationHandler {
        await round.value
      } onCancel: {
        round.cancel()
      }
      current = nil
      guard let report else {
        if outcome.reports.isEmpty { outcome.skip = currentSkip }
        break
      }
      outcome.reports.append(report)
      guard report.ending == .preempted else { break }
      await adSkip.drainBacklog()
    }
    return outcome
  }

  /// Stops the round in progress at a checkpoint and returns once it is saved.
  static func stopForExpiry() async {
    guard let current else { return }
    current.cancel()
    _ = await current.value
  }

  /// One round: tonight's list in order, stopped on unplugging. Nil, with `currentSkip` set, when
  /// there is nothing it may do.
  private static func runRound() async -> OvernightTranscriptionReport? {
    await TranscriptComposition.runForLaunch()
    guard let transcripts = TranscriptComposition.coordinator,
      let database = DatabaseHardware.sharedIfAvailable()
    else { return skipping(.unavailable) }
    var budget = NightBudget.tonight(
      loadBudget(), night: AdSkipBackgroundAnalysis.nightKey(for: Date()))
    let audioLeft = audioSecondsPerNight - budget.audioSeconds
    guard audioLeft > 0 else { return skipping(.nightCapReached) }

    let reader = AdSkipComposition.makeLocalEpisodeReader(database: database)
    guard let local = try? await reader.localEpisodes(),
      let hints = try? await reader.overnightHints(),
      let incomplete = await incompleteTranscripts(local.map(\.identity), transcripts)
    else { return skipping(.unavailable) }
    let episodes = tonightsEpisodes(
      incomplete: incomplete, playing: PlaybackHardware.shared.loadedEpisode,
      upNext: await upNext(database), hints: hints, budget: budget)
    guard episodes.isEmpty == false else {
      return skipping(budget.startedEpisodes.count >= episodesPerNight ? .nightCapReached : .nothingToDo)
    }

    let report = await stoppingOnUnplug {
      await transcripts.transcribeOvernight(episodes, audioSecondsAllowed: audioLeft)
    }
    budget.record(report)
    saveBudget(budget)
    return report
  }

  private static func skipping(_ skip: Skip) -> OvernightTranscriptionReport? {
    currentSkip = skip
    return nil
  }

  /// Waits for the coordinator's first cleanup on a cold launch, for at most half a minute.
  private static func incompleteTranscripts(
    _ identities: [AdSkipEpisodeIdentity], _ transcripts: EpisodeTranscriptCoordinator
  ) async -> [AdSkipEpisodeIdentity]? {
    for _ in 0..<60 {
      if let incomplete = await transcripts.incompleteTranscripts(among: identities) {
        return incomplete
      }
      guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return nil }
    }
    return nil
  }

  /// The signed-in account's Up Next, tombstones excluded.
  private static func upNext(_ database: AppDatabase) async -> [ListeningIdentity] {
    guard let account = try? AccountDAO(database: database).fetch(), let accountId = account.id
    else { return [] }
    let stream = ListeningQueueStore(database: database, accountId: accountId)
      .observeLiveQueue(limit: 50)
    for await items in stream { return items.map(\.identity) }
    return []
  }

  /// Runs `body`, cancelling it when external power goes, so the session stops at a checkpoint
  /// (§4.2: the transcript conditions ignore charging).
  private static func stoppingOnUnplug(
    _ body: @escaping @MainActor () async -> OvernightTranscriptionReport
  ) async -> OvernightTranscriptionReport {
    let work = Task { await body() }
    let watcher = Task {
      for await _ in NotificationCenter.default.notifications(
        named: UIDevice.batteryStateDidChangeNotification)
      where AdSkipAnalysisConditions.current().isOnExternalPower == false {
        work.cancel()
        return
      }
    }
    let report = await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
    watcher.cancel()
    return report
  }

  private static func loadBudget(defaults: UserDefaults = .standard) -> NightBudget? {
    defaults.data(forKey: budgetKey).flatMap { try? JSONDecoder().decode(NightBudget.self, from: $0) }
  }

  private static func saveBudget(_ budget: NightBudget, defaults: UserDefaults = .standard) {
    defaults.set(try? JSONEncoder().encode(budget), forKey: budgetKey)
  }
}
