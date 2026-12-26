import DesignSystem
import SwiftUI

/// In light mode the iPad player lifts the colour around the cover. The contrast-tested base is the
/// darkest stop, so the black ink keeps its contrast everywhere. iPhone and dark mode stay flat.
/// Ignoring the safe area reaches the screen edges only because the page is presented through the
/// UIKit-owned full-screen transition; inside a sheet it stops at the card.
struct PlayerAmbientBackground: View {
  let background: Color
  var isSideBySide = false
  // A narrow iPad window keeps the same canvas as a full-screen iPad.
  var idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom
  /// `AmbientCanvasLatch.adoptionGeneration`. The crossfade is keyed to this rather than to
  /// `background` so it runs only for a palette that arrived late: an advance onto an item whose
  /// palette was already derived changes colour with its cover, on one frame.
  var adoptionGeneration: Int = 0

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    canvas
      .ignoresSafeArea()
      .animation(
        PlayerMotion.ambientAdoptionAnimation(reduceMotion: reduceMotion),
        value: adoptionGeneration)
  }

  @ViewBuilder private var canvas: some View {
    if idiom == .pad && colorScheme == .light {
      GeometryReader { proxy in
        let span = max(proxy.size.width, proxy.size.height)
        RadialGradient(
          colors: [background.mix(with: .white, by: 0.36), background],
          center: isSideBySide ? UnitPoint(x: 0.25, y: 0.5) : UnitPoint(x: 0.5, y: 0.33),
          startRadius: span * 0.12,
          endRadius: span * 0.68)
      }
    } else {
      background
    }
  }
}
