import Testing

@testable import Persistence

@Suite struct EpisodeDisplayTitleTests {
  @Test("a numbered title is stripped and its number reported; the show line stays plain")
  func numberedEpisode() {
    let title = EpisodeDisplayTitle(
      episodeTitle: "247. Why Trump's Jensen Huang Rescue Will Backfire",
      showTitle: "The Rest Is Politics: US")
    #expect(title.primary == "Why Trump's Jensen Huang Rescue Will Backfire")
    #expect(title.rawPrimary == "247. Why Trump's Jensen Huang Rescue Will Backfire")
    #expect(title.secondary == "The Rest Is Politics: US")
    #expect(title.episodeNumber == 247)
  }

  @Test("an un-numbered title passes through with no number")
  func unnumberedEpisode() {
    let title = EpisodeDisplayTitle(episodeTitle: "10 Things I Hate", showTitle: "Show")
    #expect(title.primary == "10 Things I Hate")
    #expect(title.episodeNumber == nil)
  }

  @Test("a blank or missing title falls back to the show's, unstripped and unnumbered")
  func fallsBackToShowTitle() {
    for missing in [nil, ""] as [String?] {
      let title = EpisodeDisplayTitle(episodeTitle: missing, showTitle: "5. Show")
      #expect(title.primary == "5. Show")
      #expect(title.rawPrimary == "5. Show")
      #expect(title.episodeNumber == nil)
    }
  }

  @Test("a stored number that differs keeps the prefix in the title; one that matches strips it")
  func storedNumberDecides() {
    let conflicting = EpisodeDisplayTitle(
      episodeTitle: "247. Foo", showTitle: "Show", storedEpisodeNumber: 5)
    #expect(conflicting.primary == "247. Foo")
    #expect(conflicting.episodeNumber == nil)

    let matching = EpisodeDisplayTitle(
      episodeTitle: "2024: The Year in Review", showTitle: "Show", storedEpisodeNumber: 2024)
    #expect(matching.primary == "The Year in Review")
    #expect(matching.episodeNumber == 2024)
  }

  @Test("ABS's text number decides the same way")
  func storedNumberText() {
    let matching = EpisodeDisplayTitle(
      episodeTitle: "12 - Foo", showTitle: "Show", storedEpisodeNumberText: " 12 ")
    #expect(matching.primary == "Foo")
    #expect(matching.episodeNumber == 12)

    let conflicting = EpisodeDisplayTitle(
      episodeTitle: "12 - Foo", showTitle: "Show", storedEpisodeNumberText: "13")
    #expect(conflicting.primary == "12 - Foo")
    #expect(conflicting.episodeNumber == nil)

    let unreadable = EpisodeDisplayTitle(
      episodeTitle: "12 - Foo", showTitle: "Show", storedEpisodeNumberText: "S2E1")
    #expect(unreadable.primary == "Foo")
  }
}
