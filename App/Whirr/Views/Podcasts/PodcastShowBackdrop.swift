import DesignSystem
import SwiftUI

/// Reuse the image that the cover decoded. Only the backdrop observes its arrival.
@MainActor
@Observable
final class PodcastShowBackdropState {
  var image: UIImage?
  var coverMidY: CGFloat?
}

/// The list clips row backgrounds at the navigation bar. Position the blur behind the list
/// using the cover's centre, so only this layer updates as the header scrolls.
struct PodcastShowBackdrop: View {
  static let height: CGFloat = 340
  let state: PodcastShowBackdropState
  let wash: CoverWash?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    if contrast == .standard, !reduceTransparency, let image = state.image, let midY = state.coverMidY {
      GeometryReader { proxy in
        let top = midY - proxy.frame(in: .global).minY - Self.height * 0.57
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: proxy.size.width, height: proxy.size.height)
          .clipped()
          .blur(radius: 24, opaque: true)
          .saturation(scheme == .light ? 1.4 : 1)
          .opacity(scheme == .light ? PodcastHeaderInk.lightBackdropOpacity(on: wash) : 0.75)
          // Keep the strongest colour near the artwork and protect the title and toolbar.
          .mask {
            LinearGradient(
              stops: [
                .init(color: .black, location: 0.15),
                .init(color: .black.opacity(0.8), location: 0.45),
              ], startPoint: .leading, endPoint: .trailing)
          }
          .mask {
            LinearGradient(
              stops: [
                .init(color: .black.opacity(0.55), location: 0),
                .init(color: .black, location: 0.32),
                .init(color: .black, location: 0.6),
                .init(color: .black.opacity(0.55), location: 0.77),
                .init(color: .clear, location: 1),
              ], startPoint: .top, endPoint: .bottom)
          }
          // A pull can expose the top edge. Stretch the masked image back to the top
          // while its bottom fade continues to travel with the cover.
          .scaleEffect(y: 1 + max(0, top) / Self.height, anchor: .bottom)
          .offset(y: top)
      }
      .frame(height: Self.height)
      .transaction { $0.animation = nil }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}
