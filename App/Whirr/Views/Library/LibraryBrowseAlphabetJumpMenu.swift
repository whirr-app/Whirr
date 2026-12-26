import DesignSystem
import SwiftUI

/// A larger alternative to the compact List's A-Z rail. A Menu keeps the control near the mode
/// picker with a normal touch target and the same complete alphabet as the compact list, without a
/// custom overlay on scroll content.
struct LibraryBrowseAlphabetJumpMenu: View {
  let availableSectionIDs: Set<String>
  let isQueryEffective: Bool
  let onSelect: (String) -> Void

  var body: some View {
    if LibraryBrowseLayoutPresentation.indexMenuIsVisible(isQueryEffective: isQueryEffective) {
      Menu {
        ForEach(LibraryBrowsePresentation.alphabetIndexTitles, id: \.self) { sectionID in
          Button(sectionID) {
            onSelect(sectionID)
          }
          .disabled(availableSectionIDs.contains(sectionID) == false)
        }
      } label: {
        HStack(spacing: WhirrSpacing.xxSmall) {
          Text("A–Z")
          Image(systemName: "chevron.down")
            .imageScale(.small)
        }
        .font(.subheadline.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .foregroundStyle(WhirrColorToken.brandInk.color)
        .padding(.horizontal, WhirrSpacing.small)
        .padding(.vertical, WhirrSpacing.xSmall)
        .background(WhirrColorToken.surfaceSecondary.color, in: Capsule())
        .frame(minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
        .contentShape(.rect)
      }
      .menuIndicator(.hidden)
      .accessibilityLabel("Jump to letter")
      .accessibilityIdentifier(LibraryAccessibilityID.indexMenu)
    }
  }
}
