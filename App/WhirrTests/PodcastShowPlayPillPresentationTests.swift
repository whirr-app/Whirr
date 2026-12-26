import AppModel
import DesignSystem
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The show row's play pill: what it says for each playback status and player control, and what a
/// tap does. The look follows the status (Pause aside); the tap follows the control (a finished
/// episode aside, which always starts again).
@Suite("Podcast show play pill")
struct PodcastShowPlayPillPresentationTests {
  typealias Presentation = PodcastShowViewPresentation

  /// 1h 17m, with 45m listened leaves 32m.
  nonisolated static let duration: Double = 77 * 60
  nonisolated static let position: Double = 45 * 60

  nonisolated struct Cell: Sendable, CustomTestStringConvertible {
    let status: PodcastEpisodePlaybackStatus
    let control: PodcastEpisodeCardPlayControl
    let duration: Double?
    let glyph: PodcastEpisodePlayPillState.Glyph
    let text: String
    let widthClass: PodcastEpisodePlayPillState.WidthClass
    let accessibilityLabel: String
    let tap: Presentation.PlayPillTap
    var testDescription: String { "\(status) / \(control) / duration \(duration.map { "\($0)" } ?? "nil")" }
  }

  nonisolated static let cells: [Cell] = [
    Cell(
      status: .unplayed, control: .start, duration: duration, glyph: .play, text: "1h 17m",
      widthClass: .idle, accessibilityLabel: "Play, 1 hour 17 minutes",
      tap: .start(fromStart: false)),
    Cell(
      status: .unplayed, control: .start, duration: nil, glyph: .play, text: "Play",
      widthClass: .idle, accessibilityLabel: "Play", tap: .start(fromStart: false)),
    // Loaded but never started: it looks unplayed, and the tap resumes the prepared session.
    Cell(
      status: .unplayed, control: .resume, duration: duration, glyph: .play, text: "1h 17m",
      widthClass: .idle, accessibilityLabel: "Play, 1 hour 17 minutes",
      tap: .toggleLoaded(pause: false)),
    Cell(
      status: .inProgress, control: .start, duration: duration, glyph: .play, text: "32m left",
      widthClass: .inFlight, accessibilityLabel: "Resume, 32 minutes left",
      tap: .start(fromStart: false)),
    Cell(
      status: .inProgress, control: .resume, duration: duration, glyph: .play, text: "32m left",
      widthClass: .inFlight, accessibilityLabel: "Resume, 32 minutes left",
      tap: .toggleLoaded(pause: false)),
    Cell(
      status: .inProgress, control: .start, duration: nil, glyph: .play, text: "Resume",
      widthClass: .inFlight, accessibilityLabel: "Resume", tap: .start(fromStart: false)),
    Cell(
      status: .inProgress, control: .pause, duration: duration, glyph: .pause, text: "32m left",
      widthClass: .inFlight, accessibilityLabel: "Pause", tap: .toggleLoaded(pause: true)),
    Cell(
      status: .inProgress, control: .pause, duration: nil, glyph: .pause, text: "Pause",
      widthClass: .inFlight, accessibilityLabel: "Pause", tap: .toggleLoaded(pause: true)),
    // A finished episode starts again from the beginning, loaded or not: resuming its stored
    // position would land at the end.
    Cell(
      status: .played, control: .start, duration: duration, glyph: .played, text: "Played",
      widthClass: .idle, accessibilityLabel: "Play again", tap: .start(fromStart: true)),
    Cell(
      status: .played, control: .resume, duration: duration, glyph: .played, text: "Played",
      widthClass: .idle, accessibilityLabel: "Play again", tap: .start(fromStart: true)),
    Cell(
      status: .played, control: .start, duration: nil, glyph: .played, text: "Played",
      widthClass: .idle, accessibilityLabel: "Play again", tap: .start(fromStart: true)),
    // Playing a finished episode again: the pill pauses it, whatever the stored status says.
    Cell(
      status: .played, control: .pause, duration: duration, glyph: .pause, text: "32m left",
      widthClass: .inFlight, accessibilityLabel: "Pause", tap: .toggleLoaded(pause: true)),
  ]

  @Test("each status and control resolves one pill and one tap", arguments: cells)
  func everyCellResolves(cell: Cell) {
    let pill = Presentation.playPill(
      status: cell.status, control: cell.control, positionSeconds: Self.position,
      durationSeconds: cell.duration, progressFraction: cell.duration.map { Self.position / $0 })
    #expect(pill.state.glyph == cell.glyph)
    #expect(pill.state.text == cell.text)
    #expect(pill.state.widthClass == cell.widthClass)
    #expect(pill.state.accessibilityLabel == cell.accessibilityLabel)
    #expect(pill.tap == cell.tap)
  }

  @Test(arguments: [1.0, 59, 60, 89, 90, 119, 120, 3599, 3600])
  func unplayedDurationMatchesEpisodeDetails(seconds: Double) {
    let pill = Presentation.playPill(
      status: .unplayed, control: .start, positionSeconds: 0,
      durationSeconds: seconds, progressFraction: 0)
    #expect(pill.state.text == PodcastCopy.duration(seconds: seconds))
    if seconds < 120 { #expect(pill.state.accessibilityLabel == "Play, 1 minute") }
  }

  /// The bar draws only for an episode in flight with a known length, at the listened fraction.
  @Test func theBarFollowsTheListenedFraction() {
    let inFlight = Presentation.playPill(
      status: .inProgress, control: .start, positionSeconds: Self.position,
      durationSeconds: Self.duration, progressFraction: Self.position / Self.duration)
    #expect(inFlight.state.visibleProgressFraction == Self.position / Self.duration)

    let unknownLength = Presentation.playPill(
      status: .inProgress, control: .start, positionSeconds: Self.position, durationSeconds: nil,
      progressFraction: nil)
    #expect(unknownLength.state.visibleProgressFraction == nil)

    let played = Presentation.playPill(
      status: .played, control: .start, positionSeconds: Self.position,
      durationSeconds: Self.duration, progressFraction: Self.position / Self.duration)
    #expect(played.state.visibleProgressFraction == nil)
  }

  /// A zero or non-finite length is no length: the pill never prints "0m" for an unplayed episode.
  @Test(arguments: [0, -5, Double.nan, Double.infinity] as [Double])
  func aMeaninglessLengthReadsAsUnknown(duration: Double) {
    let pill = Presentation.playPill(
      status: .unplayed, control: .start, positionSeconds: 0, durationSeconds: duration,
      progressFraction: nil)
    #expect(pill.state.text == "Play")
    #expect(pill.state.accessibilityLabel == "Play")
  }

  /// Offline, only a tap that prepares a session is refused; the loaded episode still pauses and
  /// resumes.
  @Test func onlyAStartPreparesASession() {
    #expect(Presentation.PlayPillTap.start(fromStart: false).startsSession)
    #expect(Presentation.PlayPillTap.start(fromStart: true).startsSession)
    #expect(Presentation.PlayPillTap.toggleLoaded(pause: true).startsSession == false)
    #expect(Presentation.PlayPillTap.toggleLoaded(pause: false).startsSession == false)
  }

  @Test(
    "the spoken length rounds as the printed one does",
    arguments: [
      (30, "less than a minute"), (60, "1 minute"), (45 * 60, "45 minutes"),
      (3600, "1 hour"), (7200, "2 hours"), (77 * 60, "1 hour 17 minutes"),
      (61 * 60, "1 hour 1 minute"), (Double.nan, "less than a minute"),
    ] as [(Double, String)])
  func spokenDuration(seconds: Double, expected: String) {
    #expect(Presentation.spokenDuration(seconds) == expected)
  }

  /// The row's presentation carries the pill built from the same position it prints elsewhere.
  @Test func theEpisodePresentationCarriesThePill() {
    let episode = PodcastEpisodeSummary(
      id: "episode", title: "Episode", subtitle: nil, episodeDescription: nil,
      seasonNumber: nil, episodeNumber: nil, episodeType: nil,
      durationSeconds: Self.duration, sizeBytes: nil,
      publishedAt: Date(timeIntervalSince1970: 0), progressSeconds: Self.position,
      isPlayed: true, isFinished: false, downloadStatus: .notDownloaded, isAvailableOnServer: true)
    let row = Presentation.episode(episode, queueAvailability: .both, playControl: .resume)
    #expect(row.playPill.tap == .toggleLoaded(pause: false))
    #expect(row.playPill.state.text == "32m left")
  }
}
