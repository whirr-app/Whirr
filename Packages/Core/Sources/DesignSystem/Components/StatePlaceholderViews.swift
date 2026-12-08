import SwiftUI

// First-load placeholders for screens whose layout is known before their data is: a column of
// list rows, or a stack of horizontal shelves. They stand in for `LoadingStateView` so the screen
// arrives in its own shape and the content fades in over it instead of replacing a spinner.
//
// The sample strings are never read: they are redacted to bars and the whole placeholder is one
// accessibility element carrying the caller's loading message. They exist only to give the bars
// varied widths, so they are verbatim and unlocalised.

private let placeholderFill = Color.secondary.opacity(0.18)

/// Redacted stand-ins for a list of cover-and-text rows.
public struct PlaceholderRowsView: View {
  let rowCount: Int
  let coverSize: CGFloat
  let accessibilityLabel: String

  public static let maximumRowCount = 12

  public init(
    rowCount: Int = 8, coverSize: CGFloat = WhirrMetric.thumbnailCoverSize, accessibilityLabel: String
  ) {
    self.rowCount = rowCount
    self.coverSize = coverSize
    self.accessibilityLabel = accessibilityLabel
  }

  static func resolvedRowCount(_ count: Int) -> Int {
    min(max(count, 1), maximumRowCount)
  }

  private static let titleSamples = [
    "Xxxxxxxxxxxxxxxxxxxxxxxx", "Xxxxxxxxxxxxxxx", "Xxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "Xxxxxxxxxxxxxxxxxx",
  ]
  private static let subtitleSamples = ["Xxxxxxxxxxxx", "Xxxxxxxxxxxxxxxxxx", "Xxxxxxxxx"]

  static func titleSample(forRow row: Int) -> String {
    titleSamples[row % titleSamples.count]
  }

  static func subtitleSample(forRow row: Int) -> String {
    subtitleSamples[row % subtitleSamples.count]
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
      ForEach(0..<Self.resolvedRowCount(rowCount), id: \.self) { row in
        HStack(spacing: WhirrSpacing.small) {
          RoundedRectangle(cornerRadius: WhirrSpacing.xSmall, style: .continuous)
            .fill(placeholderFill)
            .frame(width: coverSize, height: coverSize)
          VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
            Text(verbatim: Self.titleSample(forRow: row))
              .font(WhirrTypeToken.body.font)
            Text(verbatim: Self.subtitleSample(forRow: row))
              .font(WhirrTypeToken.subheadline.font)
          }
        }
      }
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.top, WhirrSpacing.small)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .redacted(reason: .placeholder)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }
}

/// Redacted stand-ins for a page of horizontal shelves: a header bar over a row of cards.
public struct PlaceholderShelvesView: View {
  let shelfCount: Int
  let cardWidth: CGFloat
  let coverSize: CGFloat
  let horizontalInset: CGFloat
  let accessibilityLabel: String

  public static let maximumShelfCount = 4

  public init(
    shelfCount: Int = 3,
    cardWidth: CGFloat,
    coverSize: CGFloat,
    horizontalInset: CGFloat = WhirrSpacing.medium,
    accessibilityLabel: String
  ) {
    self.shelfCount = shelfCount
    self.cardWidth = cardWidth
    self.coverSize = coverSize
    self.horizontalInset = horizontalInset
    self.accessibilityLabel = accessibilityLabel
  }

  static func resolvedShelfCount(_ count: Int) -> Int {
    min(max(count, 1), maximumShelfCount)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xLarge) {
      ForEach(0..<Self.resolvedShelfCount(shelfCount), id: \.self) { shelf in
        VStack(alignment: .leading, spacing: WhirrSpacing.small) {
          Text(verbatim: PlaceholderRowsView.subtitleSample(forRow: shelf + 1))
            .font(WhirrTypeToken.headline.font)
          // Clipped rather than scrolled: three cards always overflow a phone, which is the cue
          // that the real shelf scrolls sideways.
          HStack(alignment: .top, spacing: WhirrSpacing.small) {
            ForEach(0..<6, id: \.self) { card in
              VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
                RoundedRectangle(cornerRadius: WhirrSpacing.small, style: .continuous)
                  .fill(placeholderFill)
                  .frame(width: coverSize, height: coverSize)
                Text(verbatim: PlaceholderRowsView.titleSample(forRow: card + shelf))
                  .font(WhirrTypeToken.subheadline.font)
                  .lineLimit(1)
              }
              .frame(width: cardWidth, alignment: .leading)
            }
          }
          .fixedSize(horizontal: true, vertical: false)
        }
      }
    }
    .padding(.horizontal, horizontalInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .redacted(reason: .placeholder)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }
}
