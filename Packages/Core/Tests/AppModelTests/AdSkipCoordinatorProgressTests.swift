import AdSkip
import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

/// What the Reduce Ads settings page shows of the backlog: how many downloaded episodes are
/// analysed, how many could not be, and whether the rest are being worked on or waiting.
@Suite struct AdSkipCoordinatorProgressTests {
  typealias Harness = AdSkipCoordinatorTests.Harness

  @Test func thereIsNoProgressWhileTheSettingIsOff() async throws {
    let harness = try Harness()
    await harness.run([harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))], enabled: false)
    #expect(await harness.coordinator.progress == nil)
  }

  @Test func analysedEpisodesAreCountedAgainstEveryAnalysableDownload() async throws {
    let harness = try Harness()
    await harness.run([
      harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a")),
      harness.episode("b", transcript: AdSkipCoordinatorTests.withAd("b")),
      // Another language is never analysed, so it is not part of the count.
      harness.episode("c", transcript: AdSkipCoordinatorTests.withAd("c"), language: "fr"),
    ])
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 2, unanalysable: 0, total: 2, activity: .idle))
  }

  @Test func aFailedEpisodeAwaitingItsRetryIsCountedAsRetrying() async throws {
    let harness = try Harness()
    let a = harness.episode("a")
    harness.audio.fail(a.fileURL, AdSkipCoordinatorTests.Unexpected())
    await harness.run([a, harness.episode("b", transcript: AdSkipCoordinatorTests.withAd("b"))])
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 1, unanalysable: 0, retrying: 1, total: 2, activity: .idle))
  }

  @Test func aFailedEpisodeWhoseRetriesAreSpentIsCountedAsUnanalysable() async throws {
    let harness = try Harness()
    let a = harness.episode("a")
    harness.audio.fail(a.fileURL, AdSkipCoordinatorTests.Unexpected())
    await harness.run([a, harness.episode("b", transcript: AdSkipCoordinatorTests.withAd("b"))])
    for hours in [1.0, 6, 24] {
      harness.clock.advance(days: hours / 24)
      await harness.coordinator.setAllowed(true)
      await harness.coordinator.waitUntilIdle()
    }
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 1, unanalysable: 1, total: 2, activity: .idle))
  }

  @Test func episodesWaitingWhileAnalysisIsNotAllowedArePaused() async throws {
    let harness = try Harness()
    await harness.run(
      [harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))], allowed: false)
    let progress = try #require(await harness.coordinator.progress)
    #expect(progress == AdSkipProgress(analysed: 0, unanalysable: 0, total: 1, activity: .paused))
    #expect(progress.remaining == 1)
  }

  @Test func theEpisodeBeingTranscribedIsRemainingWhileAnalysing() async throws {
    let harness = try Harness(wholeFiles: true)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    harness.transcriber.hold(a.fileURL)
    await harness.coordinator.setLocalEpisodes([a])
    await harness.coordinator.setAllowed(true)
    await harness.coordinator.setEnabled(true)
    #expect(await waitUntil("transcription is held") { harness.transcriber.holding })

    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 0, unanalysable: 0, total: 1, activity: .analysing))

    harness.transcriber.release()
    await harness.coordinator.waitUntilIdle()
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 1, unanalysable: 0, total: 1, activity: .idle))
  }

  /// A jingle with no speech, 20 s from `start`.
  private static func jingle(from start: Double) -> [TranscriptWord] {
    (0..<40).map {
      TranscriptWord(
        text: "jingle\($0)", start: start + Double($0) * 0.5, end: start + Double($0) * 0.5 + 0.4)
    }
  }

  /// Every episode counts as analysed, but a's windows have grown and its new stretch is held: c
  /// arrives carrying the jingle a ends with, and is analysed first as the player's episode.
  private func holdGrownWindows(_ harness: Harness) async throws {
    let spoken = AdSkipCoordinatorTests.long("a")
    let a = harness.episode("a", transcript: Transcript(words: spoken.words, duration: 280))
    harness.audio.unspoken.withLock { $0[a.fileURL] = Self.jingle(from: 240) }
    let b = harness.episode("b", transcript: AdSkipCoordinatorTests.long("b"))
    await harness.run([a, b])

    let c = harness.episode("c", transcript: Transcript(words: [], duration: 200))
    harness.audio.unspoken.withLock { $0[c.fileURL] = Self.jingle(from: 100) }
    harness.transcriber.hold(a.fileURL)
    await harness.coordinator.prioritize(c.identity)
    await harness.coordinator.setLocalEpisodes([a, b, c])
    #expect(await waitUntil("a's grown window is held") { harness.transcriber.holding })
  }

  /// `holdGrownWindows`'s a, b and c, made again on a restarted harness's fakes.
  private func grownLibrary(_ harness: Harness) -> [AdSkipLocalEpisode] {
    let spoken = AdSkipCoordinatorTests.long("a")
    let a = harness.episode("a", transcript: Transcript(words: spoken.words, duration: 280))
    harness.audio.unspoken.withLock { $0[a.fileURL] = Self.jingle(from: 240) }
    let b = harness.episode("b", transcript: AdSkipCoordinatorTests.long("b"))
    let c = harness.episode("c", transcript: Transcript(words: [], duration: 200))
    harness.audio.unspoken.withLock { $0[c.fileURL] = Self.jingle(from: 100) }
    return [a, b, c]
  }

  @Test func checkNowFinishesGrownWindowsWithoutLosingPlayableSkips() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setActivitySettle(.zero)
    await coordinator.setPriorityConditionsAllowed(true)
    try await holdGrownWindows(harness)
    let episode = try #require(await coordinator.currentLocalEpisodes[Harness.identity("a")])
    let request = AdSkipCoordinatorTests.request(episode)
    let original = await coordinator.skipRanges(for: request)
    #expect(original.isEmpty == false)
    await coordinator.setAllowed(false)
    harness.transcriber.release()
    await coordinator.waitUntilIdle()
    #expect(await waitUntil("paused") { await coordinator.hasPendingSettle == false })
    #expect(await coordinator.analysisStatus(for: request) == .waiting(.conditions))
    // The card keeps the breaks the player still skips; the player offers the refresh.
    let ready = AdSkipEpisodeStatus.ready(AdSkipBreaks(servedRows: try await harness.ranges("a")))
    #expect(await coordinator.episodeStatus(itemID: request.itemID, episodeID: "a") == ready)
    let calls = harness.transcriber.calls.withLock { $0.count }
    await coordinator.checkNow(for: request)
    await coordinator.waitUntilIdle()
    #expect(harness.transcriber.calls.withLock { Array($0.dropFirst(calls)) } == [episode.fileURL])
    #expect(await coordinator.grantedPriority == nil)
    #expect(await coordinator.skipRanges(for: request) == original)
    #expect(await coordinator.analysisStatus(for: request) == .none)
    let row = try #require(try await harness.episodes.episode(for: episode.identity))
    #expect(try await coordinator.missingWindows(of: row).isEmpty)
  }

  @Test func failedRefreshKeepsPlayableRangesAndBacksOff() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    try await holdGrownWindows(harness)
    let episode = try #require(await coordinator.currentLocalEpisodes[Harness.identity("a")])
    let request = AdSkipCoordinatorTests.request(episode)
    let original = await coordinator.skipRanges(for: request)
    let spoken = try #require(harness.transcriber.fullTranscript(episode.fileURL))
    harness.transcriber.set(episode.fileURL, .failure(AdSkipCoordinatorTests.Unexpected()))
    harness.transcriber.release()
    await coordinator.waitUntilIdle()

    let row = try #require(try await harness.episodes.episode(for: episode.identity))
    #expect(row.state == .analysed)
    #expect(row.failureCount == 1)
    #expect(await coordinator.skipRanges(for: request) == original)
    let calls = harness.transcriber.calls.withLock { $0.count }
    harness.transcriber.set(episode.fileURL, .success(spoken))
    await coordinator.wake()
    await coordinator.waitUntilIdle()
    #expect(harness.transcriber.calls.withLock { $0.count } == calls)

    harness.clock.advance(days: 1)
    await coordinator.wake()
    await coordinator.waitUntilIdle()
    #expect(harness.transcriber.calls.withLock { Array($0.dropFirst(calls)) } == [episode.fileURL])
    #expect(try await harness.episodes.episode(for: episode.identity)?.failureCount == 0)
    #expect(await coordinator.skipRanges(for: request) == original)
  }

  @Test func aRefreshFoundBeforeARelaunchIsStillOfferedOnBattery() async throws {
    let first = try Harness()
    await first.coordinator.setPriorityConditionsAllowed(true)
    try await holdGrownWindows(first)
    await first.coordinator.setAllowed(false)
    first.transcriber.release()
    await first.coordinator.waitUntilIdle()
    await first.coordinator.stop()

    let harness = try Harness(reusing: first)
    let coordinator = harness.coordinator
    await coordinator.setActivitySettle(.zero)
    await coordinator.setPriorityConditionsAllowed(true)
    let episodes = grownLibrary(harness)
    await harness.run(episodes, allowed: false)
    let request = AdSkipCoordinatorTests.request(episodes[0])
    #expect(
      await waitUntil("the player is told the refresh waits") {
        await coordinator.analysisStatus(for: request) == .waiting(.conditions)
      })

    await coordinator.checkNow(for: request)
    await coordinator.waitUntilIdle()
    #expect(harness.transcriber.calls.withLock { $0 } == [episodes[0].fileURL])
    #expect(await coordinator.analysisStatus(for: request) == .none)
    let row = try #require(try await harness.episodes.episode(for: episodes[0].identity))
    #expect(row.refreshPending == false)
  }

  @Test func aPlayableEpisodeKeepsItsBreaksOnTheCardThroughARefreshAndItsFailures() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setActivitySettle(.zero)
    try await holdGrownWindows(harness)
    let a = try #require(await coordinator.currentLocalEpisodes[Harness.identity("a")])
    let ready = AdSkipEpisodeStatus.ready(AdSkipBreaks(servedRows: try await harness.ranges("a")))
    #expect(await coordinator.episodeStatus(itemID: a.identity.itemID, episodeID: "a") == ready)

    harness.transcriber.set(a.fileURL, .failure(AdSkipCoordinatorTests.Unexpected()))
    harness.transcriber.release()
    await coordinator.waitUntilIdle()
    for hours in [1.0, 6, 24] {
      harness.clock.advance(days: hours / 24)
      await coordinator.setAllowed(true)
      await coordinator.waitUntilIdle()
    }
    let row = try #require(try await harness.episodes.episode(for: a.identity))
    #expect(row.state == .analysed && row.refreshPending)
    #expect(await coordinator.retryDate(of: row) == nil)
    #expect(await coordinator.episodeStatus(itemID: a.identity.itemID, episodeID: "a") == ready)
  }

  @Test func aRefreshThatGaveUpIsTriedAgainAWeekLater() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    try await holdGrownWindows(harness)
    let a = try #require(await coordinator.currentLocalEpisodes[Harness.identity("a")])
    harness.transcriber.set(a.fileURL, .failure(AdSkipCoordinatorTests.Unexpected()))
    harness.transcriber.release()
    await coordinator.waitUntilIdle()
    for hours in [1.0, 6, 24] {
      harness.clock.advance(days: hours / 24)
      await coordinator.setAllowed(true)
      await coordinator.waitUntilIdle()
    }
    func attempts() -> Int { harness.transcriber.calls.withLock { $0.filter { $0 == a.fileURL }.count } }
    let gaveUp = attempts()

    harness.clock.advance(days: 6)
    await coordinator.setAllowed(true)
    await coordinator.waitUntilIdle()
    #expect(attempts() == gaveUp)

    harness.clock.advance(days: 1)
    await coordinator.setAllowed(true)
    await coordinator.waitUntilIdle()
    #expect(attempts() == gaveUp + 1)
  }

  @Test func checkNowEndsWhenOnlyNewDownloadsOweARecompute() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setPriorityConditionsAllowed(true)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    await harness.run([a])
    await coordinator.setAllowed(false)
    await coordinator.oweRecomputeToDecodesOnly()

    await coordinator.checkNow(for: AdSkipCoordinatorTests.request(a))
    await coordinator.waitUntilIdle()
    #expect(await coordinator.grantedPriority == nil)
    // The decodes' recompute reads every transcript, so it waits for the charger.
    #expect(await coordinator.isRecomputePending)
  }

  @Test func checkNowEndsOnAnAnalysedEpisodeWhoseFileCannotBeRead() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setPriorityConditionsAllowed(true)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    await harness.run([a])
    await coordinator.setAllowed(false)
    await coordinator.markUnreadable(a.identity)

    await coordinator.checkNow(for: AdSkipCoordinatorTests.request(a))
    await coordinator.waitUntilIdle()
    #expect(await coordinator.grantedPriority == nil)
  }

  @Test func aRefreshFlagWithNothingLeftToTranscribeIsCleared() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setActivitySettle(.zero)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    await harness.run([a])
    let id = try #require(try await harness.episodes.episode(for: a.identity)?.id)
    try await harness.episodes.setRefreshPending(true, forEpisodeId: id)

    await coordinator.wake()
    await coordinator.waitUntilIdle()
    #expect(try await harness.episodes.episode(for: a.identity)?.refreshPending == false)
    #expect(await coordinator.analysisStatus(for: AdSkipCoordinatorTests.request(a)) == .none)
  }

  @Test func checkNowOnAnAnalysedEpisodeEndsWhileTheSpeechModelIsMissing() async throws {
    let harness = try Harness(wholeFiles: true)
    let coordinator = harness.coordinator
    await coordinator.setPriorityConditionsAllowed(true)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    await harness.run([a])
    let d = harness.episode("d")
    harness.transcriber.set(d.fileURL, .failure(AdSkipAnalysisDeferred()))
    await coordinator.setLocalEpisodes([a, d])
    await coordinator.waitUntilIdle()
    #expect(await coordinator.isDeferred)
    await coordinator.setAllowed(false)

    await coordinator.checkNow(for: AdSkipCoordinatorTests.request(a))
    await coordinator.waitUntilIdle()
    #expect(await coordinator.grantedPriority == nil)
  }

  @Test func checkNowOnARefreshWithNothingLeftOnlyRecomputes() async throws {
    let harness = try Harness()
    let coordinator = harness.coordinator
    await coordinator.setActivitySettle(.zero)
    await coordinator.setPriorityConditionsAllowed(true)
    let a = harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))
    await harness.run([a])
    let id = try #require(try await harness.episodes.episode(for: a.identity)?.id)
    try await harness.episodes.setRefreshPending(true, forEpisodeId: id)
    await coordinator.setAllowed(false)
    let request = AdSkipCoordinatorTests.request(a)
    #expect(
      await waitUntil("the stale refresh is offered") {
        await coordinator.analysisStatus(for: request) == .waiting(.conditions)
      })

    let calls = harness.transcriber.calls.withLock { $0.count }
    await coordinator.checkNow(for: request)
    await coordinator.waitUntilIdle()
    #expect(harness.transcriber.calls.withLock { $0.count } == calls)
    #expect(try await harness.episodes.episode(for: a.identity)?.refreshPending == false)
    #expect(await coordinator.grantedPriority == nil)
    #expect(
      await waitUntil("nothing is offered") { await coordinator.analysisStatus(for: request) == .none })
  }

  @Test func windowsLeftOnAnalysedEpisodesAreStillAnalysing() async throws {
    let harness = try Harness()
    try await holdGrownWindows(harness)

    let held = await harness.coordinator.progress
    #expect(held == AdSkipProgress(analysed: 3, unanalysable: 0, total: 3, activity: .analysing))

    harness.transcriber.release()
    await harness.coordinator.waitUntilIdle()
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 3, unanalysable: 0, total: 3, activity: .idle))
  }

  @Test func windowsLeftOnAnalysedEpisodesArePausedWhileAnalysisIsNotAllowed() async throws {
    let harness = try Harness()
    try await holdGrownWindows(harness)

    await harness.coordinator.setAllowed(false)
    harness.transcriber.release()
    await harness.coordinator.waitUntilIdle()
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 3, unanalysable: 0, total: 3, activity: .paused))

    await harness.coordinator.setAllowed(true)
    await harness.coordinator.waitUntilIdle()
    #expect(
      await harness.coordinator.progress
        == AdSkipProgress(analysed: 3, unanalysable: 0, total: 3, activity: .idle))
  }

  @Test func aNewSubscriberIsToldTheCurrentProgressAtOnce() async throws {
    let harness = try Harness()
    await harness.run([harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))])
    var updates = harness.coordinator.progressUpdates().makeAsyncIterator()
    let first = await updates.next()
    #expect(first == AdSkipProgress(analysed: 1, unanalysable: 0, total: 1, activity: .idle))
  }

  @Test func turningTheSettingOffClearsTheProgress() async throws {
    let harness = try Harness()
    await harness.run([harness.episode("a", transcript: AdSkipCoordinatorTests.withAd("a"))])
    var updates = harness.coordinator.progressUpdates().makeAsyncIterator()
    _ = await updates.next()

    await harness.coordinator.setEnabled(false)
    await harness.coordinator.waitUntilIdle()
    #expect(await harness.coordinator.progress == nil)
    let cleared = await updates.next()
    #expect(cleared == .some(nil))
  }
}

extension AdSkipCoordinator {
  /// The state a pass leaves after storing decodes for new downloads on charge.
  fileprivate func oweRecomputeToDecodesOnly() {
    isRecomputePending = true
    isRecomputeOwedOnlyToDecodes = true
  }

  fileprivate func markUnreadable(_ identity: AdSkipEpisodeIdentity) {
    unreadableFiles.insert(identity)
  }
}
