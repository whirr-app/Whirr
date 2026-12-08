import AppModel
import Foundation
import HealthKit
import PlayerCore
import Testing

@testable import Whirr

@Suite("Sleep rewind presentation")
struct SleepRewindPresentationTests {

  // MARK: - Banner copy

  /// The title asks; the clock time sits in a sentence, so it cannot be read as a book position.
  @Test func theTitleAsksAndTheDetailNamesTheOnsetAsATimeOfDay() {
    #expect(SleepRewindCopy.title == "Fell asleep listening?")
    let chapters = [
      PlaybackChapter(title: "Chapter 11", start: 0, end: 1_000),
      PlaybackChapter(title: "Chapter 12", start: 1_000, end: 5_000),
    ]
    let target = Self.target(position: 1_200, skippedBack: 48 * 60, onset: Self.lateOnset)
    #expect(
      SleepRewindCopy.detail(target: target, chapters: chapters, timeZone: Self.utc, locale: Self.britain)
        == "You fell asleep at 23:42, in Chapter 12")
  }

  @Test func withoutATitledChapterTheDetailIsTheOnsetAlone() {
    let target = Self.target(position: 1_200, skippedBack: 48 * 60, onset: Self.lateOnset)
    #expect(
      SleepRewindCopy.detail(target: target, chapters: [], timeZone: Self.utc, locale: Self.britain)
        == "You fell asleep at 23:42")
    let untitled = [PlaybackChapter(title: "  ", start: 0, end: 5_000)]
    #expect(
      SleepRewindCopy.detail(target: target, chapters: untitled, timeZone: Self.utc, locale: Self.britain)
        == "You fell asleep at 23:42")
  }

  static let rewinds: [(seconds: Double, long: String, short: String)] = [
    (120, "Rewind 2 Minutes", "Rewind 2 min"),
    (40, "Rewind 1 Minute", "Rewind 1 min"),
    (5_340, "Rewind 1 Hour 29 Minutes", "Rewind 1 hr 29 min"),
    (3_600, "Rewind 1 Hour", "Rewind 1 hr"),
    (3_660, "Rewind 1 Hour 1 Minute", "Rewind 1 hr 1 min"),
    (7_500, "Rewind 2 Hours 5 Minutes", "Rewind 2 hr 5 min"),
  ]

  /// The button names its verb and how far, in whole minutes and hours; the short form is for
  /// a row too narrow for the long one.
  @Test func theRewindButtonNamesHowFarBack() {
    for rewind in Self.rewinds {
      #expect(SleepRewindCopy.rewind(seconds: rewind.seconds) == rewind.long)
      #expect(SleepRewindCopy.rewind(seconds: rewind.seconds, abbreviated: true) == rewind.short)
    }
  }

  // MARK: - Look Back button

  /// `isDownloaded` comes from the download store, which answers for a restored book before it
  /// loads, so a streamed restored book shows no button either.
  @Test func lookBackIsOfferedForADownloadedBookOnly() {
    #expect(SleptThroughPresentation.offersLookBack(isDownloaded: true))
    #expect(SleptThroughPresentation.offersLookBack(isDownloaded: false) == false)
  }

  // MARK: - Look Back tip

  @Test func theTipPromotesOnlyWhenSleepRewindIsNotDeciding() {
    #expect(LookBackTipPromotion.decide(gate: .open) == .promote)
    #expect(LookBackTipPromotion.decide(gate: .held) == .hold)
    #expect(LookBackTipPromotion.decide(gate: .consumed) == .consumeSilently)
  }

  @Test func theLookBackTipIsOnlyAboutLookBackAndSetUpIsItsOwnTip() {
    #expect(LookBackTip().actions.isEmpty)
    #expect(SleepRewindSetUpTip().actions.map(\.id) == [SleepRewindSetUpTip.setUpActionID])
  }

  @Test func setUpBecomesEligibleOnlyOnANightAfterTheLookBackTipRetired() {
    #expect(SleepRewindSetUpTipPromotion.makesEligible(lookBackRetired: true, offersSetUp: true))
    // The first sleep-timer night shows Look Back alone.
    #expect(
      SleepRewindSetUpTipPromotion.makesEligible(lookBackRetired: false, offersSetUp: true) == false)
    #expect(
      SleepRewindSetUpTipPromotion.makesEligible(lookBackRetired: true, offersSetUp: false) == false)
  }

  @Test func theOverflowCarriesSetUpOnlyWhenOfferedAndLookBackIsRetired() {
    #expect(
      PlayerOverflowTip.choice(
        includesLookBack: true, includesTranscript: false, offersSleepRewindSetUp: true,
        lookBackRetired: true) == .sleepRewindSetUp)
    // A streamed book has no Look Back entry but can still be invited.
    #expect(
      PlayerOverflowTip.choice(
        includesLookBack: false, includesTranscript: false, offersSleepRewindSetUp: true,
        lookBackRetired: true) == .sleepRewindSetUp)
    #expect(
      PlayerOverflowTip.choice(
        includesLookBack: true, includesTranscript: false, offersSleepRewindSetUp: true,
        lookBackRetired: false) == .lookBack)
    #expect(
      PlayerOverflowTip.choice(
        includesLookBack: true, includesTranscript: false, offersSleepRewindSetUp: false,
        lookBackRetired: true) == .lookBack)
    #expect(
      PlayerOverflowTip.choice(
        includesLookBack: false, includesTranscript: true, offersSleepRewindSetUp: false,
        lookBackRetired: true) == .transcript)
  }

  // MARK: - Mini player

  @Test func theMiniPlayerNamesTheOfferInPlaceOfItsPlainSubtitle() throws {
    let offer = Self.target(position: 1_200, skippedBack: 48 * 60)
    let plain = SleepRewindMiniPlayerPresentation.Subtitle(text: "Chapter 3 · Author", systemImage: nil)
    let shown = SleepRewindMiniPlayerPresentation.subtitle(
      offer: offer, itemID: "book", episodeID: nil, current: plain, isPlain: true)
    #expect(shown.text == SleepRewindCopy.miniSubtitle(target: offer))
    #expect(shown.systemImage == SleepRewindCopy.symbol)
    #expect(
      SleepRewindMiniPlayerPresentation.expandHint(showsOffer: true)
        == "Opens the full player to rewind.")
    #expect(SleepRewindMiniPlayerPresentation.expandHint(showsOffer: false) == "Opens the full player.")
  }

  @Test func theMiniPlayerKeepsItsSubtitleForAnotherItemAnEpisodeOrAStatus() {
    let offer = Self.target(position: 1_200, skippedBack: 48 * 60)
    let plain = SleepRewindMiniPlayerPresentation.Subtitle(text: "Author", systemImage: nil)
    let offline = SleepRewindMiniPlayerPresentation.Subtitle(text: "Offline", systemImage: "wifi.slash")
    func shown(
      _ offer: SleepRewindTarget?, item: String = "book", episode: String? = nil,
      current: SleepRewindMiniPlayerPresentation.Subtitle, isPlain: Bool = true
    ) -> SleepRewindMiniPlayerPresentation.Subtitle {
      SleepRewindMiniPlayerPresentation.subtitle(
        offer: offer, itemID: item, episodeID: episode, current: current, isPlain: isPlain)
    }
    #expect(shown(nil, current: plain) == plain)
    #expect(shown(offer, item: "other", current: plain) == plain)
    #expect(shown(offer, episode: "ep", current: plain) == plain)
    #expect(shown(offer, current: offline, isPlain: false) == offline)
  }

  /// An offer, not a fact: the short rewind, as a question, so it fits the bar's one line.
  @Test func theMiniSubtitleOffersTheRewind() {
    #expect(
      SleepRewindCopy.miniSubtitle(target: Self.target(position: 1_200, skippedBack: 13 * 60))
        == "Rewind 13 min?")
    #expect(
      SleepRewindCopy.miniSubtitle(target: Self.target(position: 9_000, skippedBack: 4_800))
        == "Rewind 1 hr 20 min?")
  }

  // MARK: - Setting

  @Test func theSettingAppearsOnlyWhereHealthIsAvailable() {
    #expect(SleepRewindSettingsPresentation.showsSetting(isHealthDataAvailable: true))
    #expect(SleepRewindSettingsPresentation.showsSetting(isHealthDataAvailable: false) == false)
  }

  @Test func theTipInvitesSetUpOnlyWhileItCanBeTurnedOn() {
    #expect(
      SleepRewindSettingsPresentation.offersSetUp(isHealthDataAvailable: true, isEnabled: false))
    #expect(
      SleepRewindSettingsPresentation.offersSetUp(isHealthDataAvailable: true, isEnabled: true)
        == false)
    #expect(
      SleepRewindSettingsPresentation.offersSetUp(isHealthDataAvailable: false, isEnabled: false)
        == false)
  }

  /// Where to change Health access is said only once a read found no sleep: that is the one time
  /// the listener needs it, since a denial cannot be told apart from no tracker.
  @Test func theFooterNamesTheTrackerAndAddsTheNoSleepLinesOnlyWhenNoneWasFound() {
    let base = SleepRewindSettingsPresentation.footer(hasRecentSleep: nil)
    #expect(base == SleepRewindCopy.settingFooter)
    #expect(base.contains("Apple Watch"))
    #expect(base.contains("Health"))
    #expect(base.localizedCaseInsensitiveContains("iPhone") == false)
    #expect(SleepRewindSettingsPresentation.footer(hasRecentSleep: true) == base)
    #expect(
      SleepRewindSettingsPresentation.footer(hasRecentSleep: false)
        == base + " " + SleepRewindCopy.noRecentSleep + " " + SleepRewindCopy.changeAccess)
  }

  @Test func preferencesRoundTripThroughUserDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "SleepRewind.\(UUID().uuidString)"))
    let preferences = UserDefaultsSleepRewindPreferences(defaults: defaults)
    #expect(preferences.isEnabled == false)
    #expect(preferences.candidate == nil)

    let candidate = SleepRewindCandidate(
      itemID: "book", closedAt: Date(timeIntervalSince1970: 1_800_000_000))
    preferences.isEnabled = true
    preferences.candidate = candidate
    let reread = UserDefaultsSleepRewindPreferences(defaults: defaults)
    #expect(reread.isEnabled)
    #expect(reread.candidate == candidate)

    reread.candidate = nil
    #expect(preferences.candidate == nil)
  }

  // MARK: - HealthKit mapping

  @Test func everyAsleepStageReadsAsAsleep() {
    for value in [
      HKCategoryValueSleepAnalysis.asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM,
    ] {
      #expect(HealthKitSleepDataReader.kind(of: value.rawValue) == .asleep)
    }
    #expect(HealthKitSleepDataReader.kind(of: HKCategoryValueSleepAnalysis.awake.rawValue) == .awake)
    #expect(HealthKitSleepDataReader.kind(of: HKCategoryValueSleepAnalysis.inBed.rawValue) == .inBed)
    #expect(HealthKitSleepDataReader.kind(of: 999) == nil)
  }

  // A fixed zone and locale, so the onset reads "23:42" on any test machine.
  private static let utc = TimeZone(identifier: "UTC") ?? .gmt
  private static let britain = Locale(identifier: "en_GB")
  /// 2026-11-30T23:42:10Z.
  private static let lateOnset = Date(timeIntervalSince1970: 1_796_082_130)

  private static func target(
    position: Double, skippedBack: Double, onset: Date = Date(timeIntervalSince1970: 1_800_000_000)
  ) -> SleepRewindTarget {
    SleepRewindTarget(
      itemID: "book", onset: onset, onsetPosition: position,
      position: position, skippedBack: skippedBack)
  }
}
