import SwiftUI

/// How the detail page's blurb opens and closes.
///
/// SwiftUI animates the disclosure's height change only when the toggle is in a transaction;
/// otherwise `lineLimit` swaps in one frame and the page jumps. Kept here so the collapsed
/// measure, label and Reduce Motion contract are testable, like `ItemDetailPlayButtonPresentation`.
enum ItemDetailBlurbPresentation {
  /// Enough of the blurb to tell whether it is worth opening, short enough that the controls and
  /// chapters below it stay on the first screen.
  static let collapsedLineLimit = 3

  static func lineLimit(isExpanded: Bool) -> Int? {
    isExpanded ? nil : collapsedLineLimit
  }

  /// Reduce Motion suppresses the growth (ARCHITECTURE §6): `nil` makes it instant, not slower.
  /// `.snappy` at the play control's duration, so the page's two disclosures settle together.
  static func motion(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .snappy(duration: 0.28)
  }

  /// The label names what the tap does next, not the state it is in.
  static func toggleLabel(isExpanded: Bool) -> String {
    isExpanded ? "Less" : "More"
  }

  static func toggleHint(isExpanded: Bool) -> String {
    isExpanded ? "Shows less of the description" : "Shows the full description"
  }

  /// Whether the line limit hides any of the text. The tolerance absorbs layout rounding.
  static func isTruncated(collapsedHeight: CGFloat, fullHeight: CGFloat) -> Bool {
    fullHeight - collapsedHeight > 0.5
  }
}

extension View {
  /// Reports whether `text` overflows `lineLimit` lines at this view's width, so apply it to a view
  /// whose width does not depend on the answer, or layout loops.
  func measuringTruncation(
    of text: String, font: Font, lineLimit: Int, isTruncated: Binding<Bool>
  ) -> some View {
    modifier(
      TruncationMeasure(text: text, font: font, lineLimit: lineLimit, isTruncated: isTruncated))
  }
}

/// Two hidden copies, one line-limited and one full. The answer never comes from the visible text,
/// which stops being limited once expanded.
private struct TruncationMeasure: ViewModifier {
  let text: String
  let font: Font
  let lineLimit: Int
  @Binding var isTruncated: Bool

  @State private var collapsedHeight: CGFloat = 0
  @State private var fullHeight: CGFloat = 0

  func body(content: Content) -> some View {
    content.background(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        copy(lineLimit: lineLimit)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            collapsedHeight = $0
            report()
          }
        copy(lineLimit: nil)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            fullHeight = $0
            report()
          }
      }
      .hidden()
      .accessibilityHidden(true)
      .allowsHitTesting(false)
    }
  }

  /// `fixedSize` because a background is proposed the visible height, which would truncate the
  /// full copy too.
  private func copy(lineLimit: Int?) -> some View {
    Text(text)
      .font(font)
      .lineLimit(lineLimit)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func report() {
    // The two copies report separately, and the first alone would read as truncated.
    guard collapsedHeight > 0, fullHeight > 0 else { return }
    isTruncated = ItemDetailBlurbPresentation.isTruncated(
      collapsedHeight: collapsedHeight, fullHeight: fullHeight)
  }
}
