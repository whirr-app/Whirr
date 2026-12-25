import AppModel
import DesignSystem
import SwiftUI
import TipKit

/// The page's Look Back: the sheet's model, kept while the listener stays near where it opened so
/// reopening shows the same text.
@MainActor
@Observable
final class PlayerLookBackController {
  private(set) var model: LookBackModel?
  var isPresented = false

  private let makeDependencies: @MainActor () -> LookBackModel.Dependencies

  init(
    makeDependencies: @escaping @MainActor () -> LookBackModel.Dependencies = {
      LookBackComposition.dependencies()
    }
  ) {
    self.makeDependencies = makeDependencies
  }

  /// Pauses the book and raises the sheet, on the previous text when it still answers for the
  /// playhead. A cold launch's restored book is loaded paused first; a failed load raises
  /// nothing, and the player shows why.
  func show(itemID: String, playback: PlaybackModel) async {
    LookBackTip().invalidate(reason: .actionPerformed)
    guard await playback.loadForLookBack(itemID: itemID) else { return }
    let playhead = playback.pauseForLookBack()
    let source = playback.lookBackSource(for: itemID)
    if model?.canBeReused(for: source, playhead: playhead) != true {
      model = LookBackModel(
        source: source, playhead: playhead, dependencies: makeDependencies(),
        play: { [weak playback] offset in playback?.play(fromGlobalOffset: offset) })
    }
    isPresented = true
  }

  /// The page moved to another item: the text no longer answers for anything.
  func discard() {
    isPresented = false
    model = nil
  }
}

/// When the overflow menu offers Look Back.
nonisolated enum PlayerLookBackPresentation {
  /// Every loaded audiobook, downloaded or not: a streamed one opens on why it cannot.
  /// A cold launch's restored audiobook is offered before it loads, so Look Back is there before
  /// the first Play; choosing it loads the book paused.
  static func isOffered(
    itemID: String, episodeID: String?, loadedItemID: String?, loadedEpisodeID: String?,
    isRestoredAudiobook: Bool
  ) -> Bool {
    guard episodeID == nil else { return false }
    return (loadedEpisodeID == nil && loadedItemID == itemID) || isRestoredAudiobook
  }
}

/// The one progress cue a working placeholder shows. Transcribing animates its waveform, which is
/// progress enough; a spinner under it reads as a second, competing load. The still symbols of
/// the other working states need the spinner.
nonisolated enum LookBackWorkingIndicator: Equatable {
  case animatedSymbol
  case spinner

  init(for state: LookBackModel.State) {
    self = state == .transcribing ? .animatedSymbol : .spinner
  }
}

extension View {
  /// The Look Back sheet over the expanded player. Kept out of `ExpandedPlayerView`, as the
  /// transcript sheet is, because that file is at the size where a split is due.
  func playerLookBackSheet(
    _ controller: PlayerLookBackController, itemID: String, playback: PlaybackModel,
    accent: TranscriptAccent
  ) -> some View {
    modifier(
      PlayerLookBackSheetModifier(
        controller: controller, itemID: itemID, playback: playback, accent: accent))
  }
}

private struct PlayerLookBackSheetModifier: ViewModifier {
  @Bindable var controller: PlayerLookBackController
  let itemID: String
  let playback: PlaybackModel
  let accent: TranscriptAccent

  func body(content: Content) -> some View {
    content
      .onChange(of: itemID) { _, _ in controller.discard() }
      // Over the page like Transcript; playback is paused until a sentence is tapped.
      .sheet(isPresented: $controller.isPresented) {
        if let model = controller.model {
          LookBackSheet(model: model, playback: playback, accent: accent, style: .lookBack)
            .background { LookBackPlaybackFeed(model: model, playback: playback) }
            // Scroll-first, as the transcript sheet: the text is read by scrolling.
            .themedSheet(
              accent: accent.fill, role: .form, detents: [.medium, .large],
              contentInteraction: .scrolls)
        }
      }
  }
}
