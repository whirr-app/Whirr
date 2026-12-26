import Foundation
import Persistence

@testable import SyncEngine

/// `CompanionPlaybackHandoff`: what a phone does when the Watch takes over.
extension SimulatedDevice {
  /// `CompanionPlaybackPeerState`, read before the pause.
  struct PeerState {
    let book: SimulatedBook
    let position: Double
    let wasPlaying: Bool
  }

  /// Pauses the loaded title and keeps it loaded. Its next Play is a start.
  func pauseForPeer() async -> PeerState? {
    guard player.isLoaded else { return nil }
    let state = PeerState(book: book, position: player.position, wasPlaying: player.isPlaying)
    await pause()
    player.startsAfresh = true
    return state
  }

  /// `flushProgress`: closes the session, so that a later close cannot overwrite what the Watch uploads.
  func flushForPeer() async {
    await requestSync(.paused)
    guard player.isPlaying == false else { return }
    try? await sync.stopSession()
    await sync.notifyImmediateSyncTrigger(.catchUp)
    await sync.waitForDrainCompletion()
  }

  func storedListen(of book: SimulatedBook) -> StoredAudioProgress? {
    DefaultLibraryReading(database: process.database).currentAudioProgress(
      itemId: book.libraryItemID, episodeId: book.episodeID)
  }
}
