import SwiftUI

/// Where in the book a listening sitting played: a thin track for the whole book with each played
/// span drawn over it. Decorative: the sitting's accessibility label already says where.
struct ItemDetailHistorySpanBar: View {
  /// Fractions of the book, sorted and non-overlapping.
  let spans: [ClosedRange<Double>]
  let tint: Color

  static let height: CGFloat = 4
  /// A span shorter than this still shows as a short dash, so a minute of a long book reads as a
  /// stretch listened rather than a slider thumb.
  static let minimumSpanWidth: CGFloat = 8

  var body: some View {
    Canvas { context, size in
      let radius = size.height / 2
      let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
      context.fill(track, with: .color(.secondary.opacity(0.25)))
      for span in spans {
        let rect = Self.rect(for: span, in: size)
        context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(tint))
      }
    }
    .frame(height: Self.height)
    .frame(maxWidth: .infinity)
    .accessibilityHidden(true)
  }

  /// The span's rectangle, widened to the minimum about its centre and kept inside the track.
  static func rect(for span: ClosedRange<Double>, in size: CGSize) -> CGRect {
    let start = CGFloat(span.lowerBound) * size.width
    let width = max(CGFloat(span.upperBound - span.lowerBound) * size.width, minimumSpanWidth)
    let centre = start + CGFloat(span.upperBound - span.lowerBound) * size.width / 2
    let x = min(max(centre - width / 2, 0), max(size.width - width, 0))
    return CGRect(x: x, y: 0, width: min(width, size.width), height: size.height)
  }
}
