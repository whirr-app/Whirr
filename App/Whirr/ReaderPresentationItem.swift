import AppModel
import Persistence
import ReaderCore

struct ReaderPresentationItem: Identifiable, Equatable {
  let itemID: String
  let title: String
  let category: ItemMediaCategory
  /// Where to land, when the reader was raised from a contents entry rather than from a Read
  /// action. `nil` opens at the saved reading position, which is every other entry point.
  var initialTarget: ReaderRestoreTarget?
  /// Read from here's request, when the player raised the reader to find the audio's place.
  var pickUp: ReaderPickUpRequest?
  /// Whether opening may offer to read on from the audio: only the plain Read path,
  /// never a contents entry or Read from here.
  var mayOfferPickUp = false
  /// Whether opening runs Go There at once: item detail's read offer was taken.
  var goesToAudio = false
  /// The player's Read Along raised the reader: it follows the playing audio from the playhead,
  /// with no return point.
  var followsAudio = false
  /// The player's Read from here had no request to hand over (its audio streamed or missing):
  /// the reader takes one once the audiobook is here, asking for it first if needed.
  var readsFromAudio = false

  var id: String { itemID }
}

/// How a plain Read opens the reader.
enum ReaderOpening: Equatable {
  /// The reader decides, and may offer Go There in its banner. Every entry point but item
  /// detail's Read button.
  case offeringPickUp
  /// Item detail already asked, and the answer was the saved page.
  case atSavedPage
  /// Item detail already asked, and the answer was Jump.
  case goingToAudio
}

/// Holds a reader request that cannot be raised yet.
///
/// ADR 0008: at regular width item detail is a shell-level `.sheet` while the reader is a
/// `.fullScreenCover` on `RootView`, an ancestor of that sheet. Asking for the cover while the
/// card stands makes SwiftUI defer it until the card goes, so Read would do nothing until a tap
/// outside. Playing drops the card when playback starts (`LibraryShellView`'s `nowPlayingIdentity`
/// observer); reading can't raise the cover alongside the dismissal, so the request parks here and
/// the card's `onDismiss` releases it.
struct ReaderPresentationRelay: Equatable {
  private(set) var pending: ReaderPresentationItem?

  /// The reader to raise now, or `nil` when the card has to drop first. A parked request replaces
  /// any earlier one: only the last Read tapped is worth honouring.
  mutating func request(
    _ item: ReaderPresentationItem,
    itemDetailPresented: Bool
  ) -> ReaderPresentationItem? {
    guard itemDetailPresented else {
      pending = nil
      return item
    }
    pending = item
    return nil
  }

  /// The parked reader, once the card's dismissal has completed. Clearing as it is handed back is
  /// what keeps a later, unrelated card dismissal from raising a reader nobody asked for.
  mutating func itemDetailDismissed() -> ReaderPresentationItem? {
    defer { pending = nil }
    return pending
  }
}
