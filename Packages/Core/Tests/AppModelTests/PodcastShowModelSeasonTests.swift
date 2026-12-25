import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

@Suite struct PodcastShowModelSeasonTests {
  @MainActor
  @Test("seasons come from the full list, numerically sorted, and stay hidden for a cut-short prefix")
  func seasonsComeFromTheFullList() async {
    let reading = FakePodcastReading()
    let prefix = [Self.episode("a", season: "1"), Self.episode("b", season: "1")]
    let all =
      prefix + [
        Self.episode("c", season: "10"), Self.episode("d", season: "2"),
        Self.episode("e", season: nil), Self.episode("f", season: " "),
      ]
    reading.stubEpisodePrefix(.init(episodes: prefix, isComplete: false), itemID: "show-1")
    let model = PodcastShowModel(itemID: "show-1", reading: reading)

    #expect(model.availableSeasons.isEmpty)
    model.selectSeason("1")
    #expect(model.selectedSeason == nil)

    reading.pushEpisodes(all, itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }
    #expect(model.availableSeasons == ["1", "2", "10"])
  }

  @MainActor
  @Test("a show with one distinct season offers no picker")
  func oneSeasonOffersNoPicker() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    reading.pushEpisodes(
      [
        Self.episode("a", season: "1"), Self.episode("b", season: "1"),
        Self.episode("c", season: nil),
      ], itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }

    #expect(model.availableSeasons.isEmpty)
  }

  @MainActor
  @Test("non-numeric seasons sort after numeric ones")
  func nonNumericSeasonsSortLast() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    reading.pushEpisodes(
      [
        Self.episode("a", season: "Bonus"), Self.episode("b", season: "2"),
        Self.episode("c", season: "1"),
      ], itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }

    #expect(model.availableSeasons == ["1", "2", "Bonus"])
  }

  @MainActor
  @Test("a season composes with the status filter and the search query")
  func seasonComposesWithFilterAndQuery() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    reading.pushEpisodes(
      [
        Self.episode("a", season: "1", isPlayed: true), Self.episode("b", season: "1"),
        Self.episode("c", season: "2", isPlayed: true), Self.episode("d", season: "2"),
      ], itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }

    model.selectSeason("2")
    #expect(model.filteredEpisodes.map(\.id) == ["c", "d"])
    model.filter = .unplayed
    #expect(model.filteredEpisodes.map(\.id) == ["d"])
    model.filter = .all
    model.episodeQuery = "c"
    #expect(model.filteredEpisodes.map(\.id) == ["c"])
    model.episodeQuery = ""
    model.selectSeason(nil)
    #expect(model.filteredEpisodes.count == 4)
  }

  @MainActor
  @Test("selecting a season the show lacks leaves the list unfiltered")
  func unknownSeasonIsIgnored() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    reading.pushEpisodes(
      [Self.episode("a", season: "1"), Self.episode("b", season: "2")], itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }

    model.selectSeason("7")
    #expect(model.selectedSeason == nil)
    #expect(model.filteredEpisodes.count == 2)
  }

  @MainActor
  @Test("the selection clears when its season leaves the cache")
  func selectionClearsWhenSeasonDisappears() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    let episodes = [
      Self.episode("a", season: "1"), Self.episode("b", season: "2"),
      Self.episode("c", season: "3"),
    ]
    reading.pushEpisodes(episodes, itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }
    model.selectSeason("3")
    #expect(model.selectedSeason == "3")

    reading.pushEpisodes(Array(episodes.prefix(2)), itemID: "show-1")
    await waitUntil { model.episodes.count == 2 }
    #expect(model.selectedSeason == nil)
    #expect(model.filteredEpisodes.count == 2)

    model.selectSeason("2")
    reading.pushEpisodes([episodes[1]], itemID: "show-1")
    await waitUntil { model.episodes.count == 1 }
    #expect(model.selectedSeason == nil)
    #expect(model.availableSeasons.isEmpty)
  }

  @MainActor
  @Test("the selection is per page and resets when the model shows another show")
  func selectionResetsOnShowChange() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "show-1", reading: reading)
    reading.pushEpisodes(
      [Self.episode("a", season: "1"), Self.episode("b", season: "2")], itemID: "show-1")
    await waitUntil { model.hasReadEpisodeCache }
    model.selectSeason("2")

    model.show(itemID: "show-2")
    #expect(model.selectedSeason == nil)
    #expect(model.availableSeasons.isEmpty)
  }

  @MainActor @Test func archivesAreSearchableAndComposeWithFilters() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "rss:1", reading: reading)
    reading.pushEpisodes(
      [
        Self.episode("hidden", season: "1", isPlayed: true, archived: true),
        Self.episode("visible", season: "2"),
      ], itemID: "rss:1")
    await waitUntil { model.hasReadEpisodeCache }
    #expect(model.filteredEpisodes.map(\.id) == ["visible"])
    model.episodeQuery = "hidden"
    #expect(model.filteredEpisodes.map(\.id) == ["hidden"])
    model.filter = .unplayed
    #expect(model.filteredEpisodes.isEmpty)
    model.filter = .all
    model.selectSeason("2")
    #expect(model.filteredEpisodes.isEmpty)
    model.selectSeason(nil)
    model.episodeQuery = ""
    #expect(model.filteredEpisodes.map(\.id) == ["visible"])
    model.showArchived = true
    #expect(model.filteredEpisodes.count == 2)
    model.showArchived = false
    #expect(model.filteredEpisodes.count == 1)
  }

  @MainActor @Test func archivedCountFollowsChipAndSeasonButNotTheToggle() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "rss:1", reading: reading)
    reading.pushEpisodes(
      [
        Self.episode("played-archived", season: "1", isPlayed: true, archived: true),
        Self.episode("unplayed-archived", season: "2", archived: true),
        Self.episode("visible", season: "2"),
      ], itemID: "rss:1")
    await waitUntil { model.hasReadEpisodeCache }
    #expect(model.archivedCount == 2)
    model.showArchived = true
    #expect(model.archivedCount == 2, "the line stays to offer Hide Archived")
    model.filter = .unplayed
    #expect(model.archivedCount == 1)
    model.filter = .all
    model.selectSeason("1")
    #expect(model.archivedCount == 1)
    model.selectSeason(nil)
    model.episodeQuery = "visible"
    #expect(model.archivedCount == 2, "search reveals archives on its own, so it does not change the line")
  }

  @Test func archivedCountCopy() {
    #expect(PodcastShowListCopy.archivedCount(1) == "1 archived")
    #expect(PodcastShowListCopy.archivedCount(12) == "12 archived")
    #expect(PodcastShowListCopy.archivedToggle(isShowing: false) == "Show Archived")
    #expect(PodcastShowListCopy.archivedToggle(isShowing: true) == "Hide Archived")
  }

  private static func episode(
    _ id: String, season: String?, isPlayed: Bool = false, archived: Bool = false
  ) -> PodcastEpisodeSummary {
    PodcastEpisodeSummary(
      id: id, title: id, subtitle: nil, episodeDescription: nil, seasonNumber: season,
      episodeNumber: nil, episodeType: nil, durationSeconds: nil, sizeBytes: nil,
      publishedAt: nil, progressSeconds: 0, isPlayed: isPlayed, isFinished: isPlayed,
      downloadStatus: .notDownloaded, isAvailableOnServer: true, isArchived: archived)
  }
}
