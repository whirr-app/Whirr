import AppModel
import Foundation

/// What differs when the queue is the podcasts-only mode's Up Next tab rather than a sheet: the
/// header total moves from the bar into the list, the empty panel names episodes only and offers
/// Latest Episodes, and the Cleared panel times out with the Undo it offers.
extension ListeningQueueSheetPresentation {
  /// The tab's root title sits large in the shell's bar, which has no room for the total beneath
  /// it, so the total leads the list instead. The sheet and the inline queue keep it in their
  /// title stacks.
  static func showsHeaderRow(style: ListeningQueueSheet.Style, summary: HeaderSummary?) -> Bool {
    style == .tab && summary != nil
  }

  /// Only the tab can offer a way out of an empty queue: the sheet sits over a screen the
  /// listener can already browse, and the inline queue over the player.
  static func offersBrowseAction(style: ListeningQueueSheet.Style) -> Bool {
    style == .tab
  }

  /// The player's queue has the room below its title row to centre a symbol, and the editorial
  /// panel there read as a second "Up Next" heading over an empty screen. The sheet and the tab
  /// keep the editorial panel.
  static func usesSymbolEmptyState(style: ListeningQueueSheet.Style) -> Bool {
    style == .inline
  }

  static let emptySymbol = "text.line.first.and.arrowtriangle.forward"

  /// The tab lives in the podcasts-only mode, which has no books to queue.
  static func emptyMessage(style: ListeningQueueSheet.Style) -> String {
    style == .tab ? tabEmptyMessage : emptyMessage
  }

  static let tabEmptyMessage = "Use Play Next or Add to Up Next from any episode."
  static let browseLatestLabel = "Browse Latest Episodes"
  static let browseLatestHint = "Opens the newest episodes from your shows."

  /// How long the Cleared panel stays after a Clear: as long as the model will honour Undo. The
  /// model's own check runs on read and is not observable, so the view has to time it out.
  static let clearedPanelLifetime = Duration.seconds(ListeningQueueModel.clearUndoLifetime)
}
