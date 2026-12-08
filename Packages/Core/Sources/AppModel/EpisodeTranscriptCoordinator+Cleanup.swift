import AdSkip
import Foundation
import Persistence

/// Keeps the stored transcripts in step with the downloads.
extension EpisodeTranscriptCoordinator {
  func scheduleCleanup() {
    guard cleanup == nil else {
      isCleanupOwed = true
      return
    }
    cleanup = Task {
      await self.runCleanup()
    }
  }

  func runCleanup() async {
    repeat {
      isCleanupOwed = false
      try? await cleanUp()
    } while isCleanupOwed
    cleanup = nil
    publish()
    pump()
  }

  /// Deletes rows whose download has gone or changed; on the first pass also rows whose file is
  /// missing, then files on the transcript root that no row names.
  func cleanUp() async throws {
    let store = dependencies.store
    let records = try await store.allRecords()
    var removals: [AdSkipEpisodeIdentity] = []
    for record in records {
      guard let episode = localEpisodes[record.identity],
        let current = dependencies.fingerprinting.fingerprint(ofFileAt: episode.fileURL),
        current.byteSize == record.fileByteSize,
        current.modificationTime == record.fileModificationTime
      else {
        removals.append(record.identity)
        continue
      }
    }
    // A re-download under the same identity replaces the file the session is reading.
    if let running, let active, active.identity == running.identity, isCurrent(active) == false {
      running.task.cancel()
    }
    if removals.isEmpty == false {
      try await store.deleteEpisodes(removals)
      for identity in removals { summaries[identity] = nil }
      let complete = Set(records.filter { $0.state == .complete }.map(\.identity))
      for identity in removals where complete.contains(identity) { publishCompleteChange(identity) }
    }
    guard hasSwept == false else { return }
    let removed = Set(removals)
    for record in records where removed.contains(record.identity) == false {
      switch record.state {
      case .failed:
        summaries[record.identity] = Summary(state: .failed, coveredThrough: 0, duration: 0)
      case .partial, .complete:
        // Deletes a row whose file did not come back from a restore.
        if let entry = try await store.transcript(for: record.identity) {
          summaries[record.identity] = Summary(
            state: record.state, coveredThrough: entry.transcript.coverage.first?.end ?? 0,
            duration: entry.transcript.duration)
        }
      }
    }
    // Files this process wrote are newer than its start, so the cutoff cannot catch a save whose
    // row is still being written.
    _ = try await store.sweepFiles(modifiedBefore: startedAt ?? dependencies.now())
    hasSwept = true
  }
}
