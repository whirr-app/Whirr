import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// Episode type labels, the sort picker in the show menu, and the Share gate (SECURITY rule 8d).
@Suite struct PodcastShowSortAndShareTests {
  // MARK: Episode type labels

  @Test func trailerAndBonusAreLabelledAndFullIsNot() {
    #expect(PodcastShowViewPresentation.episodeTypeLabel("trailer") == "Trailer")
    #expect(PodcastShowViewPresentation.episodeTypeLabel(" Bonus ") == "Bonus")
    #expect(PodcastShowViewPresentation.episodeTypeLabel("full") == nil)
    #expect(PodcastShowViewPresentation.episodeTypeLabel(nil) == nil)
    #expect(PodcastShowViewPresentation.episodeTypeLabel("teaser") == nil)
  }

  @Test func theLabelJoinsTheDateAndNumberCaption() {
    let plain = Self.row(episodeType: "trailer")
    #expect(plain.dateText.hasSuffix(" · Trailer") || plain.dateText == "Trailer")
    let numbered = Self.row(season: "2", number: "5", episodeType: "bonus")
    #expect(numbered.dateText.hasSuffix("S2 · E5 · Bonus"))
    #expect(Self.row(episodeType: "full").dateText.contains("Trailer") == false)
    #expect(Self.row(episodeType: nil).dateText.contains("Bonus") == false)
  }

  // MARK: Sort rows

  /// Sort is a picker submenu drawn by the view, not a pair of menu rows: a row pair puts the
  /// unchecked order's text out of line with every glyph-led row around it.
  @Test func sortIsNotAMenuRowAndEachOrderHasALabel() {
    #expect(Self.menu().contains { $0.id.hasPrefix("sort-") } == false)
    #expect(PodcastShowViewPresentation.sortLabel(.newestFirst) == "Newest First")
    #expect(PodcastShowViewPresentation.sortLabel(.oldestFirst) == "Oldest First")
    #expect(PodcastShowViewPresentation.sortPickerTitle == "Sort")
  }

  @Test func theDestructiveRowIsGroupedSeparately() {
    let items = Self.menu(shareURL: URL(string: "https://example.com/show"))
    #expect(items.last?.id == PodcastShowMenuAction.unsubscribe.rawValue)
    let groups = items.map(\.group)
    #expect(groups == groups.sorted())
    #expect(Set(groups).count == 2)
    #expect(items.filter { $0.group == items.last?.group }.count == 1)
  }

  // MARK: Share gate

  @Test func aPlainWebsiteLinkIsShareable() {
    let url = URL(string: "https://example.com/shows/one")
    #expect(PodcastShareGate.shareableURL(url, credentialReadCleared: true) == url)
    let http = URL(string: "http://example.com/")
    #expect(PodcastShareGate.shareableURL(http, credentialReadCleared: true) == http)
  }

  @Test func aCredentialedOrUnreadFeedSharesNothing() {
    let url = URL(string: "https://example.com/shows/one")
    #expect(PodcastShareGate.shareableURL(url, credentialReadCleared: false) == nil)
  }

  @Test(
    "links that could carry a secret or are not web pages are never shared",
    arguments: [
      "https://example.com/ep?token=abc",
      "https://example.com/ep?a=1&b=2",
      "https://user:pass@example.com/ep",
      "https://user@example.com/ep",
      "https://example.com/ep#access_token=abc",
      "ftp://example.com/ep",
      "file:///etc/hosts",
      "whirr://widget/player",
      "https:///no-host",
    ])
  func unsafeLinksAreWithheld(_ text: String) {
    #expect(
      PodcastShareGate.shareableURL(URL(string: text), credentialReadCleared: true) == nil)
  }

  @Test func noURLMeansNoRow() {
    #expect(PodcastShareGate.shareableURL(nil, credentialReadCleared: true) == nil)
    #expect(PodcastShowViewPresentation.shareEpisodeAction(url: nil) == nil)
    #expect(Self.menu(shareURL: nil).contains { $0.id == "share-show" } == false)
  }

  @Test func shareShowLeadsShowSettingsAndCarriesItsURL() throws {
    let url = try #require(URL(string: "https://example.com/show"))
    let items = Self.menu(shareURL: url)
    let share = try #require(items.first { $0.id == "share-show" })
    #expect(share.label == "Share Show")
    #expect(share.shareURL == url)
    let settings = try #require(items.first { $0.id == "open-settings" })
    #expect(share.group == settings.group)
    #expect(
      items.firstIndex { $0.id == "share-show" }! < items.firstIndex { $0.id == "open-settings" }!)
  }

  @Test func shareEpisodeIsTheLastRowAndOnlyWithAURL() throws {
    let url = try #require(URL(string: "https://example.com/ep/1"))
    let shared = Self.row(shareURL: url)
    let action = try #require(shared.actions.last)
    #expect(action.id == "share-episode")
    #expect(action.label == "Share Episode")
    #expect(action.shareURL == url)
    #expect(shared.actionSections.last?.count == 1)

    #expect(Self.row().actions.contains { $0.id == "share-episode" } == false)
  }

  // MARK: Fixtures

  private static func menu(shareURL: URL? = nil) -> [PodcastShowViewPresentation.ShowMenuItem] {
    PodcastShowViewPresentation.showMenu(
      removableCount: 1, isNativeFeed: true, shareURL: shareURL)
  }

  private static func row(
    season: String? = nil, number: String? = nil, episodeType: String? = nil,
    shareURL: URL? = nil
  ) -> PodcastShowViewPresentation.Episode {
    PodcastShowViewPresentation.episode(
      PodcastEpisodeSummary(
        id: "episode", title: "Episode", subtitle: nil, episodeDescription: nil,
        seasonNumber: season, episodeNumber: number, episodeType: episodeType,
        durationSeconds: 100, sizeBytes: 10, publishedAt: Date(timeIntervalSince1970: 0),
        progressSeconds: 0, isPlayed: false, isFinished: false, downloadStatus: .notDownloaded,
        isAvailableOnServer: true),
      queueAvailability: .both, shareURL: shareURL)
  }
}
