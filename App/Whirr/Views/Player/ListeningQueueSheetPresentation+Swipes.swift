import ABSApi
import AppModel
import DesignSystem
import Persistence

/// The leading swipes, Move to Top and Move to Bottom (UN.5). A swipe is a dragging movement, so
/// each is also in the row's long-press menu (SC 2.5.7), built from the same values. Pure.
nonisolated extension ListeningQueueSheetPresentation {
  enum QueueJump: String, Sendable, Equatable, CaseIterable {
    case top = "move-to-top"
    case bottom = "move-to-bottom"

    var label: String {
      switch self {
      case .top: "Move to Top"
      case .bottom: "Move to Bottom"
      }
    }

    var systemImage: String {
      switch self {
      case .top: "arrow.up.to.line"
      case .bottom: "arrow.down.to.line"
      }
    }

    var hint: String {
      switch self {
      case .top: "Plays this next."
      case .bottom: "Moves this to the end of Up Next."
      }
    }

    var contextAction: MediaContextAction {
      MediaContextAction(id: rawValue, label: label, hint: hint, systemImage: systemImage)
    }
  }

  /// Move to Top on every row but the first; Move to Bottom on every row but the last.
  static func queueJumps(position: Int, total: Int) -> [QueueJump] {
    var jumps: [QueueJump] = []
    if position > 0 { jumps.append(.top) }
    if position < total - 1 { jumps.append(.bottom) }
    return jumps
  }

  /// The position a jump moves a row to, in `ListeningQueueModel.move(rowID:to:)`'s terms.
  static func destination(of jump: QueueJump, total: Int) -> Int {
    switch jump {
    case .top: 0
    case .bottom: max(total - 1, 0)
    }
  }
}
