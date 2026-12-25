import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

@Suite("Podcast show episode number caption")
struct PodcastShowEpisodeNumberCaptionTests {
  @Test func seasonAndEpisodeJoin() {
    #expect(PodcastShowViewPresentation.numberCaption(season: "2", episode: "5") == "S2 · E5")
  }

  @Test func episodeAloneHasNoSeason() {
    #expect(PodcastShowViewPresentation.numberCaption(season: nil, episode: "5") == "E5")
    #expect(PodcastShowViewPresentation.numberCaption(season: " ", episode: "5") == "E5")
  }

  @Test func seasonAloneHasNoEpisode() {
    #expect(PodcastShowViewPresentation.numberCaption(season: "2", episode: nil) == "S2")
  }

  @Test func neitherNumberDrawsNothing() {
    #expect(PodcastShowViewPresentation.numberCaption(season: nil, episode: nil) == nil)
    #expect(PodcastShowViewPresentation.numberCaption(season: "", episode: " ") == nil)
  }

  @Test func seasonCopy() {
    #expect(PodcastShowViewPresentation.allSeasonsLabel == "All Seasons")
    #expect(PodcastShowViewPresentation.seasonLabel("2") == "Season 2")
  }

  @Test func storedNumbersFillTheRowsDateLine() {
    let row = Self.row(title: "Pilot", season: "2", episode: "5")

    #expect(row.title == "Pilot")
    #expect(row.dateText.hasSuffix(" · S2 · E5"))
  }

  @Test func titleParsedNumberIsTheFallbackAndLeavesTheTitle() {
    let row = Self.row(title: "247. Why It Matters", season: nil, episode: nil)

    #expect(row.title == "Why It Matters")
    #expect(row.dateText.hasSuffix(" · E247"))
  }

  @Test func titleNumberMatchingTheStoredNumberIsNotDrawnTwice() {
    let row = Self.row(title: "5: Pilot", season: "2", episode: "5")

    #expect(row.title == "Pilot")
    #expect(row.dateText.hasSuffix(" · S2 · E5"))
  }

  @Test func titleNumberDifferingFromTheStoredNumberStaysInTheTitle() {
    let row = Self.row(title: "7. Pilot", season: nil, episode: "5")

    #expect(row.title == "7. Pilot")
    #expect(row.dateText.hasSuffix(" · E5"))
  }

  @Test func unnumberedEpisodeDrawsNoCaption() {
    let row = Self.row(title: "Pilot", season: nil, episode: nil)

    #expect(row.title == "Pilot")
    #expect(row.dateText.contains(" · E") == false)
    #expect(row.dateText.contains(" · S") == false)
  }

  private static func row(
    title: String, season: String?, episode: String?
  ) -> PodcastShowViewPresentation.Episode {
    PodcastShowViewPresentation.episode(
      PodcastEpisodeSummary(
        id: "episode", title: title, subtitle: nil, episodeDescription: nil,
        seasonNumber: season, episodeNumber: episode, episodeType: nil, durationSeconds: 100,
        sizeBytes: nil, publishedAt: Date(timeIntervalSince1970: 0), progressSeconds: 0,
        isPlayed: false, isFinished: false, downloadStatus: .notDownloaded,
        isAvailableOnServer: true),
      queueAvailability: .none)
  }
}
