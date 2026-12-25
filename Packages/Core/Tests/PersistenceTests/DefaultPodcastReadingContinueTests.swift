import Foundation
import GRDB
import Testing

@testable import Persistence

/// The server show page's Continue slot reads Home's per-show rule, narrowed to one show.
@Suite(.timeLimit(.minutes(1))) struct DefaultPodcastReadingContinueTests {
  @Test("the show's most recently touched in-progress episode wins")
  func picksTheMostRecentlyTouchedInProgressEpisode() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    let older = try await seed.episode(of: show, "older", title: "Older", durationSeconds: 1_800)
    let newer = try await seed.episode(of: show, "newer", title: "Newer", durationSeconds: 1_800)
    try await seed.progress(show, episode: older, currentTime: 600, isFinished: false, localSequence: 1)
    try await seed.progress(show, episode: newer, currentTime: 120, isFinished: false, localSequence: 2)

    #expect(await Self.continueID(seed, "show") == .some("newer"))
  }

  /// Each exclusion is more recent than the episode that should win, so ignoring it would change
  /// the answer rather than merely lose a tie-break.
  @Test("finished, unstarted, hidden and nearly finished episodes never win")
  func skipsFinishedUnstartedHiddenAndNearlyFinishedEpisodes() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    let kept = try await seed.episode(of: show, "kept", title: "Kept", durationSeconds: 1_800)
    let finished = try await seed.episode(of: show, "finished", title: "F", durationSeconds: 1_800)
    let unstarted = try await seed.episode(of: show, "unstarted", title: "U", durationSeconds: 1_800)
    let hidden = try await seed.episode(of: show, "hidden", title: "H", durationSeconds: 1_800)
    let finalMinute = try await seed.episode(of: show, "final-minute", title: "M", durationSeconds: 1_800)
    try await seed.progress(show, episode: kept, currentTime: 120, isFinished: false, localSequence: 1)
    try await seed.progress(show, episode: finished, currentTime: 120, isFinished: true, localSequence: 2)
    try await seed.progress(show, episode: unstarted, currentTime: 0, isFinished: false, localSequence: 3)
    try await seed.progress(show, episode: hidden, currentTime: 120, isFinished: false, localSequence: 4)
    try await seed.progress(
      show, episode: finalMinute, currentTime: 1_741, isFinished: false, localSequence: 5)
    try await seed.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE mediaProgress SET hideFromContinueListening = 1 WHERE podcastEpisodeId = ?",
        arguments: [hidden])
    }

    #expect(await Self.continueID(seed, "show") == .some("kept"))
  }

  @Test("a show with nothing in progress offers no episode")
  func answersNilWhenNothingIsInProgress() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    _ = try await seed.episode(of: show, "new", title: "New", durationSeconds: 1_800)

    #expect(await Self.continueID(seed, "show") == .some(nil))
  }

  /// One rule, not two: whatever Home's Continue Listening offers for a show, the show page offers
  /// the same episode, and another show's progress never leaks in.
  @Test("the show page and Home name the same episode for every show")
  func agreesWithHomeForEveryShow() async throws {
    let seed = try await ReadingSeed.make()
    let first = try seed.item("show-1", .podcast)
    let second = try seed.item("show-2", .podcast)
    let a1 = try await seed.episode(of: first, "a1", title: "A1", durationSeconds: 1_800)
    let a2 = try await seed.episode(of: first, "a2", title: "A2", durationSeconds: 1_800)
    let b1 = try await seed.episode(of: second, "b1", title: "B1", durationSeconds: 1_800)
    let b2 = try await seed.episode(of: second, "b2", title: "B2", durationSeconds: 1_800)
    try await seed.progress(first, episode: a1, currentTime: 120, isFinished: false, localSequence: 3)
    try await seed.progress(first, episode: a2, currentTime: 120, isFinished: false, localSequence: 1)
    try await seed.progress(second, episode: b1, currentTime: 120, isFinished: false, localSequence: 2)
    try await seed.progress(second, episode: b2, currentTime: 120, isFinished: false, localSequence: 4)

    var home = DefaultHomeReading(database: seed.database)
      .observeContinueListening(category: .podcast, limit: 10).makeAsyncIterator()
    let shelf = try #require(await home.next())
    #expect(shelf.count == 2)
    for showID in ["show-1", "show-2"] {
      let homeEpisode = shelf.first { $0.serverItemId == showID }?.episodeID
      #expect(await Self.continueID(seed, showID) == .some(homeEpisode))
    }
  }

  /// A tick moves the ranking key on every save. Only a change of winner may reach the page.
  @Test("a progress tick on the winner does not re-emit")
  func aProgressTickOnTheWinnerDoesNotReemit() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    let playing = try await seed.episode(of: show, "playing", title: "P", durationSeconds: 1_800)
    let other = try await seed.episode(of: show, "other", title: "O", durationSeconds: 1_800)
    try await seed.progress(show, episode: other, currentTime: 120, isFinished: false, localSequence: 1)
    try await seed.progress(show, episode: playing, currentTime: 120, isFinished: false, localSequence: 2)

    var values = DefaultPodcastReading(database: seed.database)
      .observeContinueEpisodeID(itemId: "show").makeAsyncIterator()
    #expect(await values.next() == .some("playing"))

    try await Self.tick(seed, episode: playing, currentTime: 180, localSequence: 3)
    try await Self.tick(seed, episode: other, currentTime: 180, localSequence: 4)
    #expect(await values.next() == .some("other"))
  }

  // MARK: - Fixtures

  private static func continueID(_ seed: ReadingSeed, _ showID: String) async -> String?? {
    for await value in DefaultPodcastReading(database: seed.database)
      .observeContinueEpisodeID(itemId: showID)
    {
      return value
    }
    return nil
  }

  private static func tick(
    _ seed: ReadingSeed, episode: Int64, currentTime: Double, localSequence: Int64
  ) async throws {
    try await seed.database.writeAsync { db in
      try db.execute(
        sql: """
          UPDATE mediaProgress SET currentTime = ?, localSequence = ?, lastActivityAt = ?
          WHERE podcastEpisodeId = ?
          """,
        arguments: [
          currentTime, localSequence, HomeReadingFixtures.activityStamp(for: localSequence),
          episode,
        ])
    }
  }
}
