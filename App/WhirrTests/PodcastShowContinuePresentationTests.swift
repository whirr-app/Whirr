import AppModel
import DesignSystem
import Foundation
import Persistence
import Testing

@testable import Whirr

/// When the show page's Continue slot appears, and which episode it holds.
@Suite struct PodcastShowContinuePresentationTests {
  nonisolated static let itemID = "li_show"

  @Test("the reader's pick shows on the plain list")
  func showsTheObservedEpisode() {
    #expect(Self.slot(observedID: "a")?.id == "a")
  }

  @Test("no pick, no slot")
  func noObservedEpisodeShowsNoSlot() {
    #expect(Self.slot(observedID: nil) == nil)
  }

  /// The first frame's 24-row prefix, or an episode that left the feed, must not show a stale slot.
  @Test("a pick missing from the list shows no slot")
  func anAbsentEpisodeShowsNoSlot() {
    #expect(Self.slot(observedID: "gone") == nil)
  }

  /// The slot is a card on the show's own wash, like Up Next's Next card, so it stands apart from
  /// the plain rows below it.
  @Test("a washed page cards Continue in the show's wash")
  func aWashedPageCardsContinueInItsWash() throws {
    let wash = CoverWash.from(hue: 0.58, saturation: 0.7, brightness: 0.6)
    let palette = PodcastShowViewPresentation.palette(for: wash)
    try #require(palette.headerWash != nil, "the fixture wash must colour the page")
    #expect(PodcastShowViewPresentation.continueCardFill(palette) == wash)
  }

  /// A grey cover leaves the page plain; the slot still needs a card to stand apart.
  @Test("a plain page still cards Continue, in the neutral fill")
  func aPlainPageCardsContinueNeutral() {
    let palette = PodcastShowViewPresentation.palette(for: .neutral)
    #expect(palette.headerWash == nil)
    #expect(PodcastShowViewPresentation.continueCardFill(palette) == .neutral)
  }

  /// Sentence case, like the Next card's label; the uppercase eyebrow read as a different system.
  @Test("the label reads Continue in sentence case")
  func theLabelIsSentenceCase() {
    #expect(PodcastShowViewPresentation.continueEyebrow == "Continue")
  }

  nonisolated struct HidingCase: Sendable, CustomTestStringConvertible {
    let name: String
    var filter: PodcastEpisodeFilter = .all
    var season: String?
    var query = ""
    var isSelecting = false
    var testDescription: String { name }
  }

  nonisolated static let hidingCases = [
    HidingCase(name: "a status filter", filter: .unplayed),
    HidingCase(name: "the downloaded filter", filter: .downloaded),
    HidingCase(name: "a season", season: "2"),
    HidingCase(name: "search text", query: "cable"),
    HidingCase(name: "selection", isSelecting: true),
  ]

  @Test("the slot belongs to the plain list only", arguments: hidingCases)
  func hidesOffThePlainList(_ hiding: HidingCase) {
    #expect(
      Self.slot(
        observedID: "a", filter: hiding.filter, season: hiding.season, query: hiding.query,
        isSelecting: hiding.isSelecting) == nil)
  }

  @Test("whitespace is not a search")
  func whitespaceQueryKeepsTheSlot() {
    #expect(Self.slot(observedID: "a", query: "  ")?.id == "a")
  }

  @Test("the loaded episode wins when it is this show's and in progress")
  func theLoadedInProgressEpisodeWins() {
    #expect(Self.slot(observedID: "a", loaded: Self.loaded("b"))?.id == "b")
    #expect(Self.slot(observedID: nil, loaded: Self.loaded("b"))?.id == "b")
  }

  @Test("an unstarted or finished loaded episode leaves the reader's pick")
  func aLoadedEpisodeNotInProgressDefers() {
    #expect(Self.slot(observedID: "a", loaded: Self.loaded("new"))?.id == "a")
    #expect(Self.slot(observedID: "a", loaded: Self.loaded("done"))?.id == "a")
  }

  @Test("another show's loaded episode leaves the reader's pick")
  func anotherShowsLoadedEpisodeDefers() {
    let elsewhere = ListeningIdentity.podcastEpisode(itemID: "li_other", episodeID: "b")
    #expect(Self.slot(observedID: "a", loaded: elsewhere)?.id == "a")
  }

  @Test("starting and playing suppress the card and its animation key across progress updates")
  func playbackSuppressesBothCandidates() {
    for loaded in [nil, Self.loaded("new"), Self.loaded("b")] {
      for observed in ["a", "b"] {
        #expect(Self.slot(observedID: observed, loaded: loaded, isStartingOrPlaying: true) == nil)
        #expect(Self.motionKey(observedID: observed, loaded: loaded, isStartingOrPlaying: true) == nil)
      }
    }
    #expect(Self.slot(observedID: "a", loaded: Self.loaded("b"))?.id == "b")
  }

  @Test("a stale reader pick cannot restore an unplayed or finished episode")
  func rejectsStaleProgress() {
    #expect(Self.slot(observedID: "new") == nil)
    #expect(Self.slot(observedID: "done", loaded: Self.loaded("done")) == nil)
  }

  // MARK: - Motion

  /// The card's entrance is keyed on what playback puts in the slot, not on the filter, season,
  /// search or selection gates: a chip tap must swap the list as it does today, not animate it.
  @Test("the motion key follows playback and ignores the list's gates")
  func motionKeyIgnoresTheGates() {
    #expect(Self.motionKey(observedID: "a") == "a")
    #expect(Self.motionKey(observedID: "a", loaded: Self.loaded("b")) == "b")
    #expect(Self.motionKey(observedID: nil) == nil)
    #expect(Self.motionKey(observedID: "gone") == nil)
  }

  /// The page's first load fills the slot a beat after the rows; sliding the list down on every
  /// open would be motion nobody caused.
  @Test("the card moves only once the page has settled, and never under Reduce Motion")
  func motionWaitsForTheSettledPage() {
    #expect(
      PodcastShowViewPresentation.continueSlotAnimation(isSettled: false, reduceMotion: false)
        == nil)
    #expect(
      PodcastShowViewPresentation.continueSlotAnimation(isSettled: true, reduceMotion: true)
        == nil)
    #expect(
      PodcastShowViewPresentation.continueSlotAnimation(isSettled: true, reduceMotion: false)
        != nil)
  }

  // MARK: - Fixtures

  private static func motionKey(
    observedID: String?, loaded: ListeningIdentity? = nil, isStartingOrPlaying: Bool = false
  ) -> String? {
    PodcastShowViewPresentation.continueSlotMotionKey(
      observedID: observedID, episodes: episodes, itemID: itemID, loaded: loaded,
      isStartingOrPlaying: isStartingOrPlaying)
  }

  private static func slot(
    observedID: String?, filter: PodcastEpisodeFilter = .all, season: String? = nil,
    query: String = "", isSelecting: Bool = false, loaded: ListeningIdentity? = nil, isStartingOrPlaying: Bool = false
  ) -> PodcastEpisodeSummary? {
    PodcastShowViewPresentation.continueEpisode(
      observedID: observedID, episodes: episodes, itemID: itemID, filter: filter, season: season,
      query: query, isSelecting: isSelecting, loaded: loaded,
      isStartingOrPlaying: isStartingOrPlaying)
  }

  private static func loaded(_ episodeID: String) -> ListeningIdentity? {
    .podcastEpisode(itemID: itemID, episodeID: episodeID)
  }

  nonisolated static let episodes = [
    episode("a", progress: 600),
    episode("b", progress: 120),
    episode("new", progress: 0),
    episode("done", progress: 1_800, isFinished: true),
  ]

  nonisolated static func episode(
    _ id: String, progress: Double, isFinished: Bool = false
  ) -> PodcastEpisodeSummary {
    PodcastEpisodeSummary(
      id: id, title: id, subtitle: nil, episodeDescription: nil, seasonNumber: nil,
      episodeNumber: nil, episodeType: nil, durationSeconds: 1_800, sizeBytes: nil,
      publishedAt: nil, progressSeconds: progress, isPlayed: isFinished, isFinished: isFinished,
      downloadStatus: .notDownloaded, isAvailableOnServer: true)
  }
}
