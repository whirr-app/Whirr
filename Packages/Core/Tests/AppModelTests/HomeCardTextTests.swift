import Persistence
import Testing

@testable import AppModel

private func makeItem(
  title: String = "Carl's Doomsday Scenario",
  author: String? = "Matt Dinniman",
  category: ItemMediaCategory = .audiobook,
  durationSeconds: Double? = 1000,
  progressSeconds: Double = 250,
  ebookProgress: Double = 0,
  isFinished: Bool = false,
  episodeID: String? = nil,
  episodeTitle: String? = nil,
  hasReadableEbook: Bool = false
) -> HomeItem {
  HomeItem(
    serverItemId: "li_1",
    title: title,
    author: author,
    category: category,
    hasReadableEbook: hasReadableEbook,
    durationSeconds: durationSeconds,
    progressSeconds: progressSeconds,
    ebookProgress: ebookProgress,
    isFinished: isFinished,
    addedAt: nil,
    isDownloaded: false,
    episodeID: episodeID,
    episodeTitle: episodeTitle)
}

@Suite struct HomeCardTextTests {
  @Test("a book reads title then author, with its listening progress as the bar")
  func bookCard() {
    let text = HomeCardText(item: makeItem(), showsProgress: true)
    #expect(text.title == "Carl's Doomsday Scenario")
    #expect(text.subtitle == "Matt Dinniman")
    #expect(text.badgeCategory == .audiobook)
    #expect(text.progressFraction == 0.25)
  }

  @Test("an empty or missing author yields no second line rather than a blank one")
  func emptyAuthorHasNoSubtitle() {
    #expect(HomeCardText(item: makeItem(author: nil), showsProgress: false).subtitle == nil)
    #expect(HomeCardText(item: makeItem(author: ""), showsProgress: false).subtitle == nil)
  }

  @Test("a podcast continuation leads with the episode and names its show second")
  func episodeContinuation() {
    let item = makeItem(
      title: "The Show", author: "Host", category: .podcast, episodeID: "ep_1",
      episodeTitle: "Episode One")
    let text = HomeCardText(item: item, showsProgress: true)
    #expect(text.title == "Episode One")
    #expect(text.subtitle == "The Show")

    let untitled = HomeCardText(
      item: makeItem(category: .podcast, episodeID: "ep_1"), showsProgress: true)
    #expect(untitled.title == PodcastCopy.untitledEpisode)
  }

  @Test("a numbered episode continuation draws its title without the number and keeps it apart")
  func numberedEpisodeContinuation() {
    let item = makeItem(
      title: "The Rest Is Politics", category: .podcast, episodeID: "ep_1",
      episodeTitle: "593. The Return of the Far Right")
    let text = HomeCardText(item: item, showsProgress: true)
    #expect(text.title == "The Return of the Far Right")
    #expect(text.subtitle == "The Rest Is Politics")
    #expect(text.episodeNumber == 593)

    let unnumbered = HomeCardText(
      item: makeItem(category: .podcast, episodeID: "ep_1", episodeTitle: "10 Things"),
      showsProgress: true)
    #expect(unnumbered.title == "10 Things")
    #expect(unnumbered.episodeNumber == nil)
  }

  @Test("a book or a show row never carries an episode number")
  func nonEpisodeRowsHaveNoNumber() {
    #expect(HomeCardText(item: makeItem(title: "1. Ringworld"), showsProgress: true).episodeNumber == nil)
    let show = makeItem(
      title: "The Show", category: .podcast, episodeID: "ep_1", episodeTitle: "593. Episode")
    #expect(HomeCardText(item: show, showsProgress: false).episodeNumber == nil)
  }

  @Test("without progress a podcast row is its show, not an episode")
  func podcastWithoutProgressIsTheShow() {
    let item = makeItem(
      title: "The Show", author: "Host", category: .podcast, episodeID: "ep_1",
      episodeTitle: "Episode One")
    let text = HomeCardText(item: item, showsProgress: false)
    #expect(text.title == "The Show")
    #expect(text.subtitle == "Host")
  }

  @Test("ebook progress swaps both the badge and the bar's source")
  func ebookProgress() {
    let text = HomeCardText(
      item: makeItem(ebookProgress: 0.6), showsProgress: true, usesEbookProgress: true)
    #expect(text.badgeCategory == .ebook)
    #expect(text.progressFraction == 0.6)
  }

  @Test("a shelf without progress badges an audiobook with an EPUB as both media")
  func dualFormatBadgeWithoutProgress() {
    let text = HomeCardText(item: makeItem(hasReadableEbook: true), showsProgress: false)
    #expect(text.badgeCategory == .audiobook)
    #expect(text.badgeHasReadableEbook)
  }

  @Test("a progress shelf badges only the medium its progress belongs to")
  func progressShelfBadgesOneMedium() {
    let listening = HomeCardText(item: makeItem(hasReadableEbook: true), showsProgress: true)
    #expect(listening.badgeCategory == .audiobook)
    #expect(listening.badgeHasReadableEbook == false)
    let reading = HomeCardText(
      item: makeItem(ebookProgress: 0.6, hasReadableEbook: true), showsProgress: true,
      usesEbookProgress: true)
    #expect(reading.badgeCategory == .ebook)
    #expect(reading.badgeHasReadableEbook == false)
  }

  @Test("a displayed position replaces the persisted listening progress, not reading progress")
  func displayedPositionReplacesListeningProgress() {
    #expect(
      HomeCardText(item: makeItem(), showsProgress: true, progressSeconds: 500).progressFraction
        == 0.5)
    #expect(
      HomeCardText(
        item: makeItem(ebookProgress: 0.6), showsProgress: true, usesEbookProgress: true,
        progressSeconds: 500
      ).progressFraction == 0.6)
  }

  @Test("a finished item, or a surface without progress, draws no bar")
  func barSuppression() {
    #expect(
      HomeCardText(item: makeItem(isFinished: true), showsProgress: true).progressFraction == nil)
    #expect(HomeCardText(item: makeItem(), showsProgress: false).progressFraction == nil)
    #expect(
      HomeCardText(item: makeItem(durationSeconds: nil), showsProgress: true).progressFraction
        == nil)
  }
}
