import DesignSystem
import SwiftUI

/// One search result's content: a cover beside a text box of fixed height. The box reserves three
/// title lines over one meta line, the tallest arrangement it draws, so a one-word title and a
/// three-line one make the same card, and the text drawn is centred in it. At accessibility text
/// sizes the cover moves above the text and the card grows to fit all of it: few cards fit a screen
/// there, so a fixed height would cut text off without making the list easier to scan.
struct SearchResultCard<Cover: View, Accessory: View>: View {
  let lines: SearchCardLines
  let cover: Cover
  /// Trails the text box, centred on it (the download badge).
  let accessory: Accessory

  static var coverSize: CGFloat { SearchViewPresentation.cardCoverSize }

  static func stacksCover(at size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  init(
    lines: SearchCardLines, @ViewBuilder cover: () -> Cover,
    @ViewBuilder accessory: () -> Accessory
  ) {
    self.lines = lines
    self.cover = cover()
    self.accessory = accessory()
  }

  var body: some View {
    let layout =
      Self.stacksCover(at: dynamicTypeSize)
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: WhirrSpacing.small))
      : AnyLayout(HStackLayout(alignment: .center, spacing: WhirrSpacing.small))
    layout {
      cover
        .frame(width: Self.coverSize, height: Self.coverSize)
      HStack(alignment: .center, spacing: WhirrSpacing.xxSmall) {
        if Self.stacksCover(at: dynamicTypeSize) {
          wholeText
        } else {
          textBox
        }
        accessory
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// Every line in full, the series on its own line: the card's height follows its text.
  private var wholeText: some View {
    arrangement(meta: lines.metaArrangements.first ?? [], isFallback: false)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Three title lines over one meta line is taller than two over two, since a title line is
  /// taller than a meta line, so this box holds every arrangement that fits whole.
  private var textBox: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      reservedLines(SearchViewPresentation.cardLongTitleLineCount, font: titleFont)
      reservedLines(1, font: metaFont)
    }
    .hidden()
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .leading) { arrangements }
  }

  /// Arrangements are measured unlimited, so one fits only if all of it fits. The last is the
  /// fallback ViewThatFits draws when none fits, so only it is limited: its title stops at three
  /// lines and its meta line takes what height is left.
  private var arrangements: some View {
    let options = lines.metaArrangements
    let last = options.indices.last
    return ViewThatFits(in: .vertical) {
      ForEach(options.indices, id: \.self) { index in
        arrangement(meta: options[index], isFallback: index == last)
      }
    }
  }

  private func arrangement(meta: [String], isFallback: Bool) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      Text(lines.title)
        .font(titleFont)
        .lineLimit(isFallback ? SearchViewPresentation.cardLongTitleLineCount : nil)
        .layoutPriority(1)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(meta.indices, id: \.self) { index in
          Text(meta[index])
            .font(metaFont)
        }
      }
      .foregroundStyle(WashInk.secondary)
    }
  }

  private func reservedLines(_ count: Int, font: Font) -> some View {
    Text(Array(repeating: "X", count: count).joined(separator: "\n"))
      .font(font)
      .lineLimit(count)
  }

  private var titleFont: Font { WhirrTypeToken.headline.font }
  private var metaFont: Font { WhirrTypeToken.caption.font }
}
