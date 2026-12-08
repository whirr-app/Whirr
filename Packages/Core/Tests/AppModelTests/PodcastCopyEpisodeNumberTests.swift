import Testing

@testable import AppModel

/// The stripped episode number leads a show line and trails a date or metadata line.
@Suite struct PodcastCopyEpisodeNumberTests {
  @Test func leadsTheLineWithTheNumber() {
    #expect(PodcastCopy.numbered("Nov 30, 2026", episodeNumber: 247) == "Ep 247 · Nov 30, 2026")
    #expect(
      PodcastCopy.spokenNumbered("Nov 30, 2026", episodeNumber: 247) == "Episode 247, Nov 30, 2026")
  }

  @Test func leavesTheLineAloneWithoutANumber() {
    #expect(PodcastCopy.numbered("Nov 30, 2026", episodeNumber: nil) == "Nov 30, 2026")
    #expect(PodcastCopy.spokenNumbered("Nov 30, 2026", episodeNumber: nil) == "Nov 30, 2026")
  }

  @Test func trailsADetailLineWithTheNumber() {
    #expect(
      PodcastCopy.trailingNumbered("Nov 30, 2026 · 44 min", episodeNumber: 247)
        == "Nov 30, 2026 · 44 min · Ep 247")
    #expect(
      PodcastCopy.spokenTrailingNumbered("Nov 30, 2026 · 44 min", episodeNumber: 247)
        == "Nov 30, 2026 · 44 min, Episode 247")
    #expect(PodcastCopy.trailingNumbered("44 min", episodeNumber: nil) == "44 min")
    #expect(PodcastCopy.spokenTrailingNumbered("44 min", episodeNumber: nil) == "44 min")
  }
}
