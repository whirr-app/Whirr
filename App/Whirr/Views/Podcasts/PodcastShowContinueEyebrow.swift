import DesignSystem
import SwiftUI

/// The Continue card's label, styled as the Up Next card's "Next". A view of its own so the render
/// budget can see the slot mount: the slot's row is a `PodcastShowEpisodeRow`, like every list row.
struct PodcastShowContinueEyebrow: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PodcastShowContinueEyebrow")
    #endif
    Text(PodcastShowViewPresentation.continueEyebrow)
      .font(WhirrTypeToken.caption.font.weight(.semibold))
      .foregroundStyle(WhirrMetadataProminence.queueRowLabel.adaptiveStyle)
      .accessibilityAddTraits(.isHeader)
  }
}
