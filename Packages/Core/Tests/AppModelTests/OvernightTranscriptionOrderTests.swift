import AdSkip
import Foundation
import Persistence
import Testing

@testable import AppModel

/// `OvernightTranscriptionOrder`: which downloads overnight transcription takes, and in what
/// order.
@Suite struct OvernightTranscriptionOrderTests {
  private func abs(_ item: String, _ episode: String) -> AdSkipEpisodeIdentity {
    AdSkipEpisodeIdentity(source: .abs, accountId: 1, itemID: item, episodeID: episode)
  }

  private func queued(_ identity: AdSkipEpisodeIdentity) -> ListeningIdentity {
    ListeningIdentity.resolving(itemID: identity.itemID, episodeID: identity.episodeID)!
  }

  private func date(_ day: Double) -> Date { Date(timeIntervalSince1970: day * 86_400) }

  private func order(
    _ candidates: [AdSkipEpisodeIdentity], playing: ListeningIdentity? = nil,
    upNext: [ListeningIdentity] = [], hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint] = [:],
    startedTonight: Set<AdSkipEpisodeIdentity> = [], cap: Int = 10
  ) -> [AdSkipEpisodeIdentity] {
    OvernightTranscriptionOrder.episodes(
      candidates: candidates, playing: playing, upNext: upNext, hints: hints,
      startedTonight: startedTonight, episodeCap: cap)
  }

  private func hint(
    started: Bool = false, finished: Bool = false, played: Date? = nil, published: Date? = nil
  ) -> AdSkipOvernightHint {
    AdSkipOvernightHint(
      isInProgress: started, isFinished: finished, lastPlayedAt: played, publishedAt: published)
  }

  @Test func playerThenUpNextThenInProgressThenNewest() {
    let player = abs("p", "1")
    let queuedA = abs("q", "a")
    let queuedB = abs("q", "b")
    let olderPlay = abs("s", "old")
    let newerPlay = abs("s", "new")
    let oldRelease = abs("d", "old")
    let newRelease = abs("d", "new")
    let candidates = [oldRelease, newRelease, olderPlay, newerPlay, queuedB, queuedA, player]
    let hints = [
      olderPlay: hint(started: true, played: date(1), published: date(9)),
      newerPlay: hint(started: true, played: date(2)),
      oldRelease: hint(published: date(3)),
      newRelease: hint(published: date(4)),
    ]

    let result = order(
      candidates, playing: queued(player), upNext: [queued(queuedA), queued(queuedB)],
      hints: hints)

    #expect(result == [player, queuedA, queuedB, newerPlay, olderPlay, newRelease, oldRelease])
  }

  @Test func queueEntriesThatAreNotCandidatesDropOut() {
    let downloaded = abs("d", "1")
    let book = ListeningIdentity.audiobook(itemID: "book")!
    let notDownloaded = queued(abs("x", "1"))

    #expect(order([downloaded], playing: book, upNext: [notDownloaded, book]) == [downloaded])
  }

  @Test func anEpisodeAppearsOnceEvenWhenPlayingAndQueued() {
    let episode = abs("p", "1")
    let other = abs("d", "1")

    let result = order(
      [other, episode], playing: queued(episode), upNext: [queued(episode)],
      hints: [episode: hint(started: true, played: date(1))])

    #expect(result == [episode, other])
  }

  @Test func finishedEpisodesCountOnlyFromThePlayerOrUpNext() {
    let finishedQueued = abs("q", "1")
    let finishedElsewhere = abs("d", "1")
    let hints = [
      finishedQueued: hint(finished: true), finishedElsewhere: hint(finished: true),
    ]

    let result = order(
      [finishedElsewhere, finishedQueued], upNext: [queued(finishedQueued)], hints: hints)

    #expect(result == [finishedQueued])
  }

  @Test func theCapCountsEpisodesStartedEarlierTonight() {
    let started = abs("a", "started")
    let candidates = (1...5).map { abs("d", "\($0)") }
    let hints = Dictionary(
      uniqueKeysWithValues: candidates.enumerated().map { index, identity in
        (identity, hint(published: date(Double(10 - index))))
      })

    let result = order(
      [started] + candidates, hints: hints, startedTonight: [started], cap: 3)

    #expect(result == [candidates[0], candidates[1], started])
  }

  @Test func nothingNewStartsOnceTheCapIsReached() {
    let started = Set((1...10).map { abs("s", "\($0)") })
    let fresh = abs("d", "new")

    #expect(order([fresh], startedTonight: started).isEmpty)
  }
}
