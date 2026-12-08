import AppModel
import Persistence
import SwiftUI

extension ExpandedPlayerView {
  /// Read from here: offered for a book whose audio is on the phone
  /// and which has a readable ebook; hidden, not explained, otherwise. Choosing it pauses
  /// the book and raises the reader to find the audio's place.
  var readFromHere: (() -> Void)? {
    guard let onReadFromHere, episodeID == nil, isDownloaded(itemID),
      case .loaded(let item) = itemModel?.state, item.serverItemId == itemID,
      item.hasReadableEbook
    else { return nil }
    let itemID = itemID
    let playback = playback
    return {
      Task {
        guard let request = await playback.readFromHereRequest(itemID: itemID) else { return }
        onReadFromHere(
          ReaderPresentationItem(
            itemID: itemID, title: item.title, category: item.category, pickUp: request))
      }
    }
  }

  /// Read Along: offered exactly when Read from here is. It raises the
  /// reader already following the audio, without pausing the book or taking a pick-up request.
  var readAlong: (() -> Void)? {
    guard let onReadFromHere, episodeID == nil, isDownloaded(itemID),
      case .loaded(let item) = itemModel?.state, item.serverItemId == itemID,
      item.hasReadableEbook
    else { return nil }
    let itemID = itemID
    return {
      onReadFromHere(
        ReaderPresentationItem(
          itemID: itemID, title: item.title, category: item.category, followsAudio: true))
    }
  }
}
