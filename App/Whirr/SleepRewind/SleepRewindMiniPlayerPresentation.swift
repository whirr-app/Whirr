import AppModel
import Foundation

/// What the mini player shows of a sleep rewind offer. Pure,
/// so the precedence is pinned without a view. The bar only names the offer; its tap opens the
/// expanded player, whose banner holds the actions.
nonisolated enum SleepRewindMiniPlayerPresentation {
  struct Subtitle: Equatable {
    let text: String
    let systemImage: String?
  }

  /// The offer in place of `current` when it is for this bar's book and `current` is the plain
  /// subtitle. An ad-skip receipt, the Watch indicator, an offline note or a failed start is
  /// never `isPlain`, and always wins.
  static func subtitle(
    offer: SleepRewindTarget?, itemID: String, episodeID: String?, current: Subtitle,
    isPlain: Bool
  ) -> Subtitle {
    guard showsOffer(offer, itemID: itemID, episodeID: episodeID, isPlain: isPlain), let offer
    else { return current }
    return Subtitle(text: SleepRewindCopy.miniSubtitle(target: offer), systemImage: SleepRewindCopy.symbol)
  }

  static func showsOffer(
    _ offer: SleepRewindTarget?, itemID: String, episodeID: String?, isPlain: Bool
  ) -> Bool {
    isPlain && episodeID == nil && offer?.itemID == itemID
  }

  static func expandHint(showsOffer: Bool) -> String {
    showsOffer ? "Opens the full player to rewind." : "Opens the full player."
  }
}
