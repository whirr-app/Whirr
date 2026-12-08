import SwiftUI

public enum MarqueePassPhase: Sendable, Equatable {
  case atStart
  case travelling
}

/// Pure layout and timing decisions for a single-line marquee.
public struct MarqueeTextGeometry: Sendable, Equatable {
  private static let overflowEpsilon: CGFloat = 0.5

  // The pace, curve, gap and pause are measured from screen recordings of the system Music mini
  // player, which travels one way only and lets a copy of the line follow it round.

  /// Pause at the start of the line before each pass.
  public static let dwellSeconds: Double = 4.4
  /// Average pace of a pass. The curve sets off faster than this and finishes slower.
  public static let defaultPointsPerSecond: CGFloat = 35
  public static let minimumTravelSeconds: Double = 0.5
  /// Space between the end of the line and the copy that follows it.
  public static let loopGap: CGFloat = 32
  /// A pass sets off at speed, peaks early, and spends most of its time slowing into the start.
  public static let travelCurve = UnitCurve.bezier(
    startControlPoint: travelCurveControlPoints.start,
    endControlPoint: travelCurveControlPoints.end
  )
  /// `travelCurve`'s control points, which Core Animation needs as numbers.
  public static let travelCurveControlPoints = (
    start: UnitPoint(x: 0.28, y: 0.30),
    end: UnitPoint(x: 0.58, y: 1.0)
  )
  /// The default fade width before capping it for small columns.
  public static let defaultEdgeFadeWidth: CGFloat = 20

  /// The width of the fade at one edge of an overflowing line. Keeping this per-edge lets a
  /// future offset animation give the leading and trailing edges different widths. Unresolved or
  /// non-positive widths do not produce a fade, and a narrow column never becomes all fade.
  public static func edgeFadeWidth(
    overflow: CGFloat,
    availableWidth: CGFloat
  ) -> CGFloat {
    guard
      overflow.isFinite,
      availableWidth.isFinite,
      overflow > overflowEpsilon,
      availableWidth > 0
    else {
      return 0
    }

    return min(defaultEdgeFadeWidth, availableWidth / 3)
  }

  /// Whether the measured line should use the visual overflow treatment. Accessibility sizes
  /// remain a plain wrapped block, and unresolved measurements must not flash a
  /// fade while layout is still settling. This is a visual decision, so it does not inspect the
  /// Reduce Motion setting.
  public static func isOverflowing(
    contentWidth: CGFloat,
    availableWidth: CGFloat,
    isAccessibilitySize: Bool = false
  ) -> Bool {
    guard
      isAccessibilitySize == false,
      contentWidth.isFinite,
      availableWidth.isFinite,
      contentWidth > 0,
      availableWidth > 0
    else {
      return false
    }

    return contentWidth - availableWidth > overflowEpsilon
  }

  public static func shouldScroll(
    contentWidth: CGFloat,
    availableWidth: CGFloat,
    reduceMotion: Bool,
    isAccessibilitySize: Bool = false,
    isSuspended: Bool = false
  ) -> Bool {
    guard
      isSuspended == false,
      isAccessibilitySize == false,
      reduceMotion == false,
      contentWidth.isFinite,
      availableWidth.isFinite,
      availableWidth > 0
    else {
      return false
    }

    return isOverflowing(
      contentWidth: contentWidth,
      availableWidth: availableWidth,
      isAccessibilitySize: isAccessibilitySize
    )
  }

  /// How far one pass travels: the whole line and the gap after it, so the copy that follows lands
  /// exactly where the line began. Zero when the line fits or a width is unresolved.
  public static func loopDistance(
    contentWidth: CGFloat,
    availableWidth: CGFloat
  ) -> CGFloat {
    guard isOverflowing(contentWidth: contentWidth, availableWidth: availableWidth) else {
      return 0
    }
    return contentWidth + loopGap
  }

  public static func travelDuration(
    distance: CGFloat,
    pointsPerSecond: CGFloat
  ) -> Double {
    guard distance.isFinite, pointsPerSecond.isFinite, pointsPerSecond > 0 else {
      return minimumTravelSeconds
    }

    return max(Double(max(0, distance) / pointsPerSecond), minimumTravelSeconds)
  }

  /// The fade at each edge for a cycle phase. Only the hidden side fades: the start dwell must
  /// leave the prefix clear, and a travelling line has text cut off on both sides.
  public static func edgeFades(
    phase: MarqueePassPhase,
    distance: CGFloat,
    availableWidth: CGFloat
  ) -> (leading: CGFloat, trailing: CGFloat) {
    let leadingOverflow = phase == .atStart ? 0 : distance
    return (
      leading: edgeFadeWidth(overflow: leadingOverflow, availableWidth: availableWidth),
      trailing: edgeFadeWidth(overflow: distance, availableWidth: availableWidth)
    )
  }

  /// Where the label sits in its column. An overflowing line is always flush leading because a
  /// faded, unellipsized line centred in its column would hide the start that identifies it. Text
  /// that fits keeps the caller's alignment.
  public static func restingAlignment(
    for requested: Alignment,
    isOverflowing: Bool
  ) -> Alignment {
    isOverflowing ? .leading : requested
  }

  /// The single-line form is the normal marquee shape. Accessibility sizes wrap to two so larger
  /// text is not forced through a fixed-height single line.
  public static func resolvedLineLimit(isAccessibilitySize: Bool) -> Int {
    isAccessibilitySize ? 2 : 1
  }
}

/// A label that reveals overflowing content the way the system players do: it dwells at the
/// start, then travels left with a copy of the line following it round, easing to a stop where it
/// began, and repeats for as long as it is active. Text that fits, Reduce Motion, and accessibility
/// Dynamic Type sizes all stay static; the last wraps to the resolved multiline limit.
///
/// Colour it with `ink`, not `.foregroundStyle`: a foreground style set around a `MarqueeText` is
/// ignored. The looping line lives in a hosted view that cannot follow an inherited style across a
/// light/dark switch, so the colour is named here and resolved in the caller's environment.
public struct MarqueeText: View {
  private let text: String
  private let font: Font
  private let pointsPerSecond: CGFloat
  private let isActive: Bool
  private let alignment: Alignment
  private let ink: Color

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.isMarqueeSuspended) private var isSuspended
  /// Handed whole to the looping line, which SwiftUI draws in a hosted view that does not inherit
  /// it, so the line keeps the caller's type size and other settings. It also resolves `ink`.
  @Environment(\.self) private var environment
  @State private var contentWidth: CGFloat = 0

  /// - Parameter ink: The text colour. Pass it here: a `.foregroundStyle` around this view is
  ///   ignored. A plain `Color`, so not a gradient or a hierarchical style such as `.secondary`;
  ///   a colour with opacity is fine.
  public init(
    _ text: String,
    font: Font,
    pointsPerSecond: CGFloat = MarqueeTextGeometry.defaultPointsPerSecond,
    isActive: Bool = true,
    alignment: Alignment = .leading,
    ink: Color = .primary
  ) {
    self.text = text
    self.font = font
    self.pointsPerSecond = pointsPerSecond
    self.isActive = isActive
    self.alignment = alignment
    self.ink = ink
  }

  public var body: some View {
    let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
    sizingText
      .hidden()
      .overlay {
        GeometryReader { container in
          let availableWidth = container.size.width
          let distance = MarqueeTextGeometry.loopDistance(
            contentWidth: contentWidth,
            availableWidth: availableWidth
          )
          let shouldScroll =
            isActive
            && MarqueeTextGeometry.shouldScroll(
              contentWidth: contentWidth,
              availableWidth: availableWidth,
              reduceMotion: reduceMotion,
              isAccessibilitySize: isAccessibilitySize,
              isSuspended: isSuspended
            )
          let isOverflowing = MarqueeTextGeometry.isOverflowing(
            contentWidth: contentWidth,
            availableWidth: availableWidth,
            isAccessibilitySize: isAccessibilitySize
          )

          let resolvedAlignment = MarqueeTextGeometry.restingAlignment(
            for: alignment, isOverflowing: isOverflowing)
          let loop =
            shouldScroll && Self.playsLoops
            ? MarqueeTextGeometry.loopTimeline(distance: distance, pointsPerSecond: pointsPerSecond)
            : nil

          let clippedContent = ZStack(alignment: resolvedAlignment) {
            if let loop {
              loopingText(loop, distance: distance, availableWidth: availableWidth)
            } else if isOverflowing {
              overflowingRestingText
            } else {
              restingText(alignment: resolvedAlignment)
            }

            contentMeasurement
          }
          .frame(
            width: container.size.width, height: container.size.height,
            alignment: resolvedAlignment
          )
          .clipped()

          // A mask reads the alpha of what it renders, so the opaque fill has to stop where the
          // gradient starts: a gradient layered over a full-width fill would leave every pixel
          // opaque and fade nothing. Not overflowing → no mask at all; masking forces an
          // offscreen pass that text which fits must not pay. A looping line masks itself.
          if isOverflowing, loop == nil {
            clippedContent.mask {
              edgeFadeMask(
                MarqueeTextGeometry.edgeFades(
                  phase: .atStart, distance: distance, availableWidth: availableWidth))
            }
          } else {
            clippedContent
          }
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(text))
  }

  /// The resting fade: the hidden trailing side only, so the prefix that identifies the line stays
  /// clear.
  private func edgeFadeMask(_ fades: (leading: CGFloat, trailing: CGFloat)) -> some View {
    HStack(spacing: 0) {
      LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
        .frame(width: fades.leading)
      Color.white
      LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
        .frame(width: fades.trailing)
    }
  }

  private var sizingText: some View {
    Text(text)
      .font(font)
      .lineLimit(resolvedLineLimit)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: alignment)
  }

  private func restingText(alignment: Alignment) -> some View {
    Text(text)
      .font(font)
      .foregroundStyle(ink)
      .lineLimit(resolvedLineLimit)
      .frame(maxWidth: .infinity, alignment: alignment)
  }

  private var overflowingRestingText: some View {
    Text(text)
      .font(font)
      .foregroundStyle(ink)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
  }

  /// The loop runs in Core Animation where UIKit exists. Elsewhere an overflowing line rests.
  private static var playsLoops: Bool {
    #if canImport(UIKit) && !os(watchOS)
      true
    #else
      false
    #endif
  }

  @ViewBuilder
  private func loopingText(
    _ timeline: MarqueeLoopTimeline, distance: CGFloat, availableWidth: CGFloat
  ) -> some View {
    #if canImport(UIKit) && !os(watchOS)
      let line = HStack(spacing: MarqueeTextGeometry.loopGap) {
        Text(text)
        // The copy that follows the line round. Spoken once, by the label on the whole marquee.
        Text(text)
      }
      .font(font)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .environment(\.self, environment)
      // Resolved here, in the caller's tree. The hosted view resolves semantic ink such as
      // `.primary` against the scheme it started in, not the one handed down, so a switch between
      // light and dark would leave the line in the old ink.
      .foregroundStyle(ink.resolve(in: environment))

      MarqueeLoopHost(
        content: line,
        timeline: timeline,
        // A new title or a material layout change restarts the cycle from the leading edge.
        identity: MarqueeAnimationIdentity(text: text, distance: distance),
        fadeWidths: MarqueeTextGeometry.edgeFades(
          phase: .travelling, distance: distance, availableWidth: availableWidth)
      )
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    #else
      overflowingRestingText
    #endif
  }

  private var contentMeasurement: some View {
    // Load-bearing, not a leftover: `contentWidth` decides `isOverflowing`, `shouldScroll`, and the
    // scroll distance, and the visible resting text is `maxWidth: .infinity`, so it reports the
    // column's width rather than its own and cannot detect the fits-to-overflows transition.
    Text(text)
      .font(font)
      .lineLimit(resolvedLineLimit)
      .fixedSize(horizontal: true, vertical: false)
      .hidden()
      .accessibilityHidden(true)
      .background {
        GeometryReader { measurement in
          Color.clear
            .onAppear {
              contentWidth = measurement.size.width
            }
            .onChange(of: measurement.size.width) { _, width in
              contentWidth = width
            }
        }
      }
  }

  private var resolvedLineLimit: Int {
    MarqueeTextGeometry.resolvedLineLimit(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
  }
}

/// Whole-point bucketing avoids restarting the loop for sub-pixel measurement jitter while layout
/// settles.
struct MarqueeAnimationIdentity: Hashable {
  let text: String
  let roundedDistance: CGFloat

  init(text: String, distance: CGFloat) {
    self.text = text
    roundedDistance = distance.rounded()
  }
}

extension EnvironmentValues {
  /// Holds every `MarqueeText` below at rest, at the start of its line, for as long as it is set.
  /// Clearing it starts each cycle again from the leading edge. For a host that hides or replaces
  /// the label for a moment and needs it back where a still copy left off.
  @Entry public var isMarqueeSuspended = false
}
