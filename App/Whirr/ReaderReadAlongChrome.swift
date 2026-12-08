import AppModel
import ReaderCore
import SwiftUI
import UIKit

/// How the reader's chrome and the screen behave while Read Along follows the audio: the chrome
/// and the pill fade after a short pause, as a video player's do, and the screen stays on while
/// the audio plays. Pure, so it runs in plain unit tests.
enum ReaderReadAlongChrome {
  static let hideDelay: Duration = .seconds(3)

  /// Fades the chrome only while following plays: paused audio or paused following means the
  /// reader is about to reach for something.
  static func hidesChrome(status: ReadAlongStatus?, isPlaying: Bool, isPresentingSheet: Bool) -> Bool {
    status == .following && isPlaying && isPresentingSheet == false
  }

  /// The pill goes with the chrome, except while it says something the reader needs to see.
  static func showsPill(status: ReadAlongStatus, chromeVisible: Bool) -> Bool {
    chromeVisible || ReaderCopy.readAlongMessage(status) != nil
  }

  /// The reader is reading along to audio, so the screen must not sleep under them.
  static func keepsScreenAwake(status: ReadAlongStatus?, isPlaying: Bool) -> Bool {
    switch status {
    case .starting?, .following?, .pausedByUser?: isPlaying
    default: false
    }
  }
}

/// Applies `ReaderReadAlongChrome` to the reader: the fade timer, the screen's idle timer, and a
/// hold on page-move reports while the app is inactive (Control Centre, a banner), when the page
/// reports its location again without the reader moving it.
struct ReaderReadAlongChromeModifier: ViewModifier {
  let model: ReaderModel
  let renderer: any EPUBRendering
  let playback: PlaybackModel?
  let isPresentingSheet: Bool
  /// Bumped by any touch on the pill, so using it restarts the fade.
  let interaction: Int

  @Environment(\.scenePhase) private var scenePhase

  private var status: ReadAlongStatus? { model.readAlong?.status }
  private var isPlaying: Bool { playback?.isPlaybackIntended(for: model.itemID) ?? false }

  private var hides: Bool {
    ReaderReadAlongChrome.hidesChrome(
      status: status, isPlaying: isPlaying, isPresentingSheet: isPresentingSheet)
  }

  private var keepsAwake: Bool {
    ReaderReadAlongChrome.keepsScreenAwake(status: status, isPlaying: isPlaying)
  }

  private struct FadeKey: Equatable {
    let chromeVisible: Bool
    let hides: Bool
    let interaction: Int
  }

  func body(content: Content) -> some View {
    content
      .task(id: FadeKey(chromeVisible: model.isChromeVisible, hides: hides, interaction: interaction)) {
        guard model.isChromeVisible, hides else { return }
        try? await Task.sleep(for: ReaderReadAlongChrome.hideDelay)
        guard Task.isCancelled == false, hides else { return }
        model.hideChrome()
      }
      .onChange(of: keepsAwake, initial: true) { _, keepsAwake in
        UIApplication.shared.isIdleTimerDisabled = keepsAwake
      }
      .onChange(of: scenePhase) { _, phase in
        (renderer as? ReadiumEPUBRenderer)?.holdMoveReports(whileInactive: phase != .active)
      }
      .onDisappear {
        UIApplication.shared.isIdleTimerDisabled = false
        (renderer as? ReadiumEPUBRenderer)?.holdMoveReports(whileInactive: false)
      }
  }
}
