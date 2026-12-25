import AdSkip
import Foundation
import Persistence
import Testing

@testable import AppModel

/// A failed episode is tried again after a back-off, up to three times under one transcriber
/// (`FailureRetry`), then left until the transcriber changes.
extension AdSkipCoordinatorTests {

  /// Moves the clock on, then wakes the worker as the app's next activation does.
  func activate(_ harness: Harness, afterHours hours: Double) async {
    harness.clock.advance(days: hours / 24)
    await harness.coordinator.setAllowed(true)
    await harness.coordinator.waitUntilIdle()
  }

  func decodes(_ harness: Harness, _ episode: AdSkipLocalEpisode) -> Int {
    harness.audio.calls.withLock { $0.filter { $0 == episode.fileURL }.count }
  }

  @Test func aFailedFileIsNotRetriedBeforeItsBackOff() async throws {
    let harness = try Harness()
    let a = harness.episode("a", transcript: Self.withAd("a"))
    harness.audio.fail(a.fileURL, Unexpected())
    await harness.run([a])
    #expect(try await harness.episodes.episode(for: a.identity)?.failureCount == 1)

    await activate(harness, afterHours: 0.9)
    #expect(decodes(harness, a) == 1)
    #expect(try await harness.episodes.episode(for: a.identity)?.state == .failed)
  }

  @Test func aFailedFileIsRetriedOnceItsBackOffHasPassed() async throws {
    let harness = try Harness()
    let a = harness.episode("a", transcript: Self.withAd("a"))
    harness.audio.fail(a.fileURL, Unexpected())
    await harness.run([a])

    harness.audio.fail(a.fileURL, nil)
    await activate(harness, afterHours: 1)
    let row = try #require(try await harness.episodes.episode(for: a.identity))
    #expect(row.state == .analysed)
    #expect(row.failureCount == 0)
  }

  @Test func theFourthFailureUnderOneTranscriberIsFinal() async throws {
    let harness = try Harness()
    let a = harness.episode("a")
    harness.audio.fail(a.fileURL, Unexpected())
    await harness.run([a])
    for hours in [1.0, 6, 24] { await activate(harness, afterHours: hours) }
    #expect(decodes(harness, a) == 4)
    #expect(try await harness.episodes.episode(for: a.identity)?.failureCount == 4)

    await activate(harness, afterHours: 24 * 30)
    #expect(decodes(harness, a) == 4)
  }

  @Test func aTranscriptionThatKeepsFailingAfterARetriedDecodeStillReachesTheCap() async throws {
    let harness = try Harness()
    let a = harness.episode("a", transcript: Self.long("a"))
    let b = harness.episode("b", transcript: Self.long("b"))
    harness.transcriber.set(a.fileURL, .failure(Unexpected()))
    // The audio still carries the ad, so a window opens on every decode and its transcription fails.
    harness.audio.unspoken.withLock { $0[a.fileURL] = Self.long("a").words }
    await harness.run([a, b])
    #expect(try await harness.episodes.episode(for: a.identity)?.failureCount == 1)

    for hours in [1.0, 6, 24] { await activate(harness, afterHours: hours) }
    let row = try #require(try await harness.episodes.episode(for: a.identity))
    #expect(row.state == .failed)
    #expect(row.failureCount == 4)
    #expect(decodes(harness, a) == 4)

    await activate(harness, afterHours: 24 * 30)
    #expect(decodes(harness, a) == 4)
  }

  @Test func anEpisodeFailedBeforeFailuresWereCountedIsRetriedAtOnce() async throws {
    let harness = try Harness()
    let a = harness.episode("a", transcript: Self.withAd("a"))
    let size = try #require(harness.fingerprints.fingerprint(ofFileAt: a.fileURL))
    _ = try await harness.episodes.save(
      AdSkipEpisodeRecord(
        source: .rss, accountId: nil, itemID: a.identity.itemID, episodeID: a.identity.episodeID,
        fileByteSize: size.byteSize, fileModificationTime: size.modificationTime,
        transcriberRevision: "t1", rulesRevision: AdSkipRules.revision, state: .failed,
        transcriptFileName: nil, analysedAt: harness.clock.now()),
      ranges: [])

    await harness.run([a])
    #expect(try await harness.episodes.episode(for: a.identity)?.state == .analysed)
  }

  @Test func aNewTranscriberStartsTheCountAgain() async throws {
    let harness = try Harness()
    let a = harness.episode("a")
    harness.audio.fail(a.fileURL, Unexpected())
    await harness.run([a])
    for hours in [1.0, 6, 24] { await activate(harness, afterHours: hours) }

    let upgraded = try Harness(transcriberRevision: "t2", reusing: harness)
    upgraded.audio.fail(a.fileURL, Unexpected())
    await upgraded.run([a])
    let row = try #require(try await upgraded.episodes.episode(for: a.identity))
    #expect(row.transcriberRevision == "t2")
    #expect(row.failureCount == 1)
  }
}
