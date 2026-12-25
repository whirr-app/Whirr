import Foundation
import Persistence
import Testing

@testable import Whirr

/// Where an episode badge is drawn, and what VoiceOver says for it.
@MainActor
@Suite("Podcast episode badge presentation")
struct PodcastEpisodeBadgePresentationTests {
  @Test("the root's Downloads chip draws no badge; All and Your Shows do")
  func downloadsDrawsNoBadge() {
    #expect(PodcastsViewPresentation.showTileEpisodeBadgeCount(2, filter: .downloaded) == nil)
    #expect(PodcastsViewPresentation.showsEpisodeBadges(filter: .downloaded) == false)
    #expect(PodcastsViewPresentation.showTileEpisodeBadgeCount(2, filter: .all) == 2)
    #expect(PodcastsViewPresentation.showTileEpisodeBadgeCount(2, filter: .yourShows) == 2)
  }

  @Test("reordering draws no badge, since the unfollow control holds that corner")
  func editingDrawsNoBadge() {
    #expect(PodcastShowsViewPresentation.tileEpisodeBadgeCount(3, isEditing: true) == nil)
    #expect(PodcastShowsViewPresentation.tileEpisodeBadgeCount(3, isEditing: false) == 3)
  }

  /// Connected List still draws the recent count, on server rows, so it keeps the switch.
  @Test("the badge switch is offered for tiles everywhere, and in List only when connected")
  func controlIsHiddenInPodcastsOnlyList() {
    for scope in [PodcastShowGridDensity.Scope.podcastsOnly, .connected] {
      #expect(PodcastShowsViewPresentation.episodeBadgeControlIsOffered(density: .standard, scope: scope))
      #expect(PodcastShowsViewPresentation.episodeBadgeControlIsOffered(density: .compact, scope: scope))
    }
    #expect(
      PodcastShowsViewPresentation.episodeBadgeControlIsOffered(density: .list, scope: .podcastsOnly)
        == false)
    #expect(PodcastShowsViewPresentation.episodeBadgeControlIsOffered(density: .list, scope: .connected))
  }

  @Test("the tile's value joins the source and the count, singular and plural")
  func accessibilityValue() {
    #expect(
      PodcastShowsViewPresentation.tileAccessibilityValue(sourceLabel: nil, episodeBadgeCount: 1)
        == "1 unplayed episode from the last 30 days")
    #expect(
      PodcastShowsViewPresentation.tileAccessibilityValue(sourceLabel: "On your server", episodeBadgeCount: 843)
        == "On your server, 843 unplayed episodes from the last 30 days")
    #expect(
      PodcastShowsViewPresentation.tileAccessibilityValue(sourceLabel: "On your server", episodeBadgeCount: 0)
        == "On your server")
    #expect(PodcastShowsViewPresentation.tileAccessibilityValue(sourceLabel: nil, episodeBadgeCount: nil) == "")
  }

  @Test("the counts model passes positive counts, hides a known zero and clears")
  func countsModel() async {
    let counts = PodcastEpisodeBadgeCounts()
    let boundary = Date(timeIntervalSince1970: 1_800_100_000)
    let reader = FixedActivityReading(
      value: RecentEpisodeCounts(counts: ["rss:1": 2, "rss:2": 0], nextBoundary: boundary))
    await counts.observe(
      RecentEpisodeWindow(baseline: .distantPast, now: Date(timeIntervalSince1970: 1_800_000_000)),
      reader: reader)
    #expect(counts.count(for: "rss:1") == 2)
    #expect(counts.count(for: "rss:2") == nil)
    #expect(counts.count(for: "rss:3") == nil)
    #expect(counts.nextBoundary == boundary)
    counts.clear()
    #expect(counts.count(for: "rss:1") == nil)
    #expect(counts.nextBoundary == nil)
  }
}

private struct FixedActivityReading: PodcastShowActivityReading {
  let value: RecentEpisodeCounts

  func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts> {
    AsyncStream { continuation in
      continuation.yield(value)
      continuation.finish()
    }
  }
}
