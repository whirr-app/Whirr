import AppModel
import Persistence
import SwiftUI

/// Whether the player offers Read from Here and Read Along:
/// any book with a readable eBook, downloaded or not.
/// The reader asks for a missing audiobook and downloads its own
/// eBook, so the choice always leads somewhere.
enum PlayerPickUpPresentation {
  static func offersReadActions(
    episodeID: String?, playerItemID: String, loadedItemID: String?, hasReadableEbook: Bool
  ) -> Bool {
    episodeID == nil && loadedItemID == playerItemID && hasReadableEbook
  }
}

extension ExpandedPlayerView {
  private var readableItem: ItemSummary? {
    guard case .loaded(let item) = itemModel?.state,
      PlayerPickUpPresentation.offersReadActions(
        episodeID: episodeID, playerItemID: itemID, loadedItemID: item.serverItemId,
        hasReadableEbook: item.hasReadableEbook)
    else { return nil }
    return item
  }

  /// Read from here: pauses the book and raises the reader to find
  /// the audio's place. With the audio streamed or missing there is no request to hand over, so
  /// the reader takes one itself once the audiobook is here, asking for it first if needed.
  var readFromHere: (() -> Void)? {
    guard let onReadFromHere, let item = readableItem else { return nil }
    let itemID = itemID
    let playback = playback
    return {
      Task {
        let request = await playback.readFromHereRequest(itemID: itemID)
        onReadFromHere(
          ReaderPresentationItem(
            itemID: itemID, title: item.title, category: item.category, pickUp: request,
            readsFromAudio: request == nil))
      }
    }
  }

  /// Read Along: offered exactly when Read from here is. It raises the
  /// reader already following the audio, without pausing the book or taking a pick-up request.
  var readAlong: (() -> Void)? {
    guard let onReadFromHere, let item = readableItem else { return nil }
    let itemID = itemID
    return {
      onReadFromHere(
        ReaderPresentationItem(
          itemID: itemID, title: item.title, category: item.category, followsAudio: true))
    }
  }
}
