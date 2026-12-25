import AppModel
import DesignSystem
import SwiftUI

/// The mini player's long-press menu: Mark as Finished, then Close Player in red, and the same two
/// actions for VoiceOver.
///
/// A modifier of its own, outside `MiniPlayerContainerView`, for two reasons. An open menu rebuilt
/// by a progress tick visibly pulses, so the view that builds it must read no playback state: its
/// inputs are the bar's title and a finish position that changes only with the loaded item, and
/// an unchanged set never re-runs this body. And `MenuPlayheadIsolationTests` refuses
/// `.contextMenu` in any view that reads the playhead, as the container does.
struct MiniPlayerMenu: ViewModifier {
  let playback: PlaybackModel
  /// Nil in compositions without the shell's item actions, which offer Close Player alone.
  let actions: ItemActionsModel?
  let itemID: String
  let episodeID: String?
  /// Where Mark as Finished leaves a library title's position
  /// (`ExpandedPlayerPresentation.finishDurationSeconds`); `nil` writes zero.
  let finishDuration: Double?

  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif

  func body(content: Content) -> some View {
    #if DEBUG
      let _ = renderProbe?.count("MiniPlayerMenu")
    #endif
    let finish = ItemContextMenuPresentation.progressEntry(.markAsFinished)
    content
      .contextMenu {
        if actions != nil {
          Button(finish.title, systemImage: finish.systemImage, action: markAsFinished)
          Divider()
        }
        Button(PlaybackCopy.closePlayer, systemImage: "xmark", role: .destructive, action: close)
      }
      .accessibilityActions {
        if actions != nil {
          Button(finish.title, action: markAsFinished)
        }
        Button(PlaybackCopy.closePlayer, action: close)
      }
  }

  /// The full player's Mark as Finished: a playing title stops first, and the next Up Next row is
  /// prepared paused. With none, the bar goes, since it never shows a finished title.
  func markAsFinished() {
    guard let actions else { return }
    let progress = PodcastEpisodeProgressActions(actions: actions, playback: playback)
    Task {
      await progress.markAsFinished(itemID: itemID, episodeID: episodeID, duration: finishDuration)
    }
  }

  /// Stops playback and forgets the last-played title, so the bar goes. The shell animates the
  /// accessory out when the identity clears.
  func close() {
    Task { await playback.close() }
  }
}
