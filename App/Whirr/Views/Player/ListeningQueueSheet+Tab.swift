import DesignSystem
import SwiftUI

extension ListeningQueueSheet {
  @ViewBuilder var tabContent: some View {
    if UIDevice.current.userInterfaceIdiom == .pad {
      GeometryReader { proxy in
        // Compare the full window height with the player's breakpoint. The tab bar and
        // mini-player already take their insets out of the available content height.
        let page = CGSize(
          width: proxy.size.width,
          height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom)
        let current = nowPlayingCard
        if let column = ListeningQueueSheetPresentation.tabPlayerColumn(
          page: page, hasCard: current != nil, accessibility: dynamicTypeSize.isAccessibilitySize),
          let card = current
        {
          splitTab(card: card, column: column)
        } else {
          contentBody
            .frame(maxWidth: ExpandedPlayerLayoutPresentation.regularColumnMaximum)
            .frame(maxWidth: .infinity)
        }
      }
    } else {
      contentBody
    }
  }

  private func splitTab(
    card: ListeningQueueSheetPresentation.NowPlayingCard, column: CGFloat
  ) -> some View {
    let gap = InlineUpNextPresentation.columnGap
    let padding = WhirrSpacing.large
    return HStack(alignment: .top, spacing: gap) {
      ScrollView {
        nowPlayingButton(card, artworkSize: column - 2 * padding)
          .padding(padding - EditorialCardSurfaceModifier.contentPadding)
          .editorialCardSurface(anchorWash ?? .neutral)
      }
      .frame(width: column)
      .scrollBounceBehavior(.basedOnSize)
      VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
        titleStack(alignment: .leading, large: true)
          .padding(.horizontal, ListeningQueueSheetPresentation.nextCardInset)
        sectionedList(queueLayout, split: true)
      }
    }
    .frame(width: column / InlineUpNextPresentation.playerShare + gap)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.top, WhirrSpacing.xLarge)
    .task(id: washRequest) { await resolveWashes(washRequest, largeAnchor: true) }
  }
}
