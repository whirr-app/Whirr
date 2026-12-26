import SwiftUI

extension EnvironmentValues {
  @Entry var lightCardBadgeFill: Color? = nil
}

/// The media kinds `HomeCardView` badges a cover with.
/// Mirrors `Persistence.ItemMediaCategory`, plus an audiobook that also carries a readable EPUB,
/// but is decoupled from it: this target imports no `Persistence` (ARCHITECTURE.md layering), so
/// the App target maps its category to this kind at the call site, as `DownloadControlKind` does
/// for `Persistence.ItemDownloadStatus`.
public enum MediaKindBadge: Sendable, Equatable, CaseIterable {
  case audiobook
  case podcast
  case ebook
  case audiobookAndEbook

  /// The symbol that pictures this kind on a surface with room for one glyph. Lives on the kind,
  /// not `MediaKindBadgeView`, because other surfaces (a filtered empty state, say) must use the
  /// same one. A dual-format item is pictured by its primary medium, its audio.
  public var symbolName: String { symbolNames[0] }

  /// Every glyph the badge draws, in order. SF Symbols has no combined headphones-and-book
  /// symbol, so the dual-format badge draws the two single-medium glyphs side by side.
  public var symbolNames: [String] {
    switch self {
    case .audiobook: return ["headphones"]
    case .podcast: return ["antenna.radiowaves.left.and.right"]
    case .ebook: return ["book"]
    case .audiobookAndEbook:
      return MediaKindBadge.audiobook.symbolNames + MediaKindBadge.ebook.symbolNames
    }
  }
}

/// A small media-kind badge overlaid on a cover in Home cards and Library rows. The symbol is
/// fixed per kind (unlike a download control's `systemImage`) because the kinds are a closed set.
/// The label is caller-supplied so copy stays owned by `HomeRowPresentation.badgeLabel`.
public struct MediaKindBadgeView: View {
  public let kind: MediaKindBadge
  public let label: String

  public init(kind: MediaKindBadge, label: String) {
    self.kind = kind
    self.label = label
  }

  public var systemImage: String { kind.symbolName }

  public var systemImages: [String] { kind.symbolNames }

  public var accessibilityLabel: String { label }

  public var body: some View {
    CoverBadgeSymbolView(systemImages: systemImages, label: accessibilityLabel)
  }
}

/// The disc a cover's corner marks are drawn in: a caption-scaled symbol on a translucent disc.
/// Shared so a media-kind badge and a source mark on the same grid read as one family. A `nil`
/// label leaves no accessibility element, for callers that already combine their children into
/// one utterance. Several symbols share one pill, the disc stretched to fit them.
public struct CoverBadgeSymbolView: View {
  public let systemImages: [String]
  public let label: String?

  public var systemImage: String { systemImages[0] }

  public init(systemImage: String, label: String? = nil) {
    self.init(systemImages: [systemImage], label: label)
  }

  public init(systemImages: [String], label: String? = nil) {
    precondition(systemImages.isEmpty == false, "A cover badge draws at least one symbol")
    self.systemImages = systemImages
    self.label = label
  }

  public var body: some View {
    HStack(spacing: WhirrSpacing.xxSmall) {
      ForEach(systemImages, id: \.self) { Image(systemName: $0) }
    }
    .font(WhirrTypeToken.caption.font)
    .modifier(CoverMarkDisc(isPill: systemImages.count > 1))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label ?? "")
    .accessibilityHidden(label == nil)
  }
}

/// The marks a cover carries in its top corners: what the item is, on the trailing end, and what
/// state it is in, on the leading end.
///
/// Passed to the view that draws the artwork, not overlaid on the frame by the caller: a fitted
/// cover whose shape differs from its frame is inset on two sides, so a mark on the frame's
/// corner would float beside the art.
public struct CoverArtworkMarks: Equatable, Sendable {
  /// The playback-state symbol, which each screen's own projection chooses.
  public var stateSymbol: String?
  /// The media kind, which owns its own symbol.
  public var mediaKind: MediaKindBadge?
  /// Where the item came from, for a grid whose tiles are all one media kind (a podcast grid
  /// mixing server shows with followed feeds). Drawn in the same trailing corner as the kind, so
  /// set one or the other; `mediaKind` wins if both are set.
  public var sourceSymbol: String?
  /// A number of new things inside, such as a show's recent unplayed releases. Drawn in the
  /// leading corner, so `stateSymbol` wins if both are set. Zero or less draws nothing.
  public var count: Int?

  public static let none = CoverArtworkMarks()

  public init(
    stateSymbol: String? = nil, mediaKind: MediaKindBadge? = nil, sourceSymbol: String? = nil,
    count: Int? = nil
  ) {
    self.stateSymbol = stateSymbol
    self.mediaKind = mediaKind
    self.sourceSymbol = sourceSymbol
    self.count = count
  }

  public var isEmpty: Bool {
    stateSymbol == nil && mediaKind == nil && sourceSymbol == nil && Self.countText(count) == nil
  }

  /// 1–99 literally, more as `99+`, and nothing for zero, a negative or no count.
  public static func countText(_ count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return count > 99 ? "99+" : String(count)
  }
}

/// Draws `CoverArtworkMarks` in the corners of whatever it covers, at opposite ends of the top
/// edge so the two never collide.
///
/// Decorative and silent: every surface using it combines its whole tile into one spoken sentence
/// that already names the kind and the state.
public struct CoverArtworkMarksOverlay: View {
  public let marks: CoverArtworkMarks

  public init(marks: CoverArtworkMarks) {
    self.marks = marks
  }

  /// The largest text size whose marks still fit a cover this many points across.
  public nonisolated static func typeSizeCap(forCoverSide side: CGFloat) -> DynamicTypeSize {
    switch side {
    case ..<64: .xLarge
    case ..<100: .xxxLarge
    default: .accessibility2
    }
  }

  public var body: some View {
    Color.clear
      .overlay {
        if marks.isEmpty == false {
          // Read here, not passed in: callers know the size they request, not the size a fitted
          // cover is drawn at.
          GeometryReader { proxy in
            corners
              .dynamicTypeSize(
                ...Self.typeSizeCap(forCoverSide: min(proxy.size.width, proxy.size.height)))
          }
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var corners: some View {
    Color.clear
      .overlay(alignment: .topLeading) {
        if let stateSymbol = marks.stateSymbol {
          CoverMarkView(systemImage: stateSymbol)
            .padding(WhirrSpacing.xxSmall)
        } else if let countText = CoverArtworkMarks.countText(marks.count) {
          CoverCountMarkView(text: countText)
            .padding(WhirrSpacing.xxSmall)
        }
      }
      .overlay(alignment: .topTrailing) {
        if let mediaKind = marks.mediaKind {
          MediaKindBadgeView(kind: mediaKind, label: "")
            .padding(WhirrSpacing.xxSmall)
        } else if let sourceSymbol = marks.sourceSymbol {
          CoverBadgeSymbolView(systemImage: sourceSymbol)
            .padding(WhirrSpacing.xxSmall)
        }
      }
  }
}

/// A state mark on a cover (finished, in progress) in `MediaKindBadgeView`'s shape: the same disc
/// and caption-scaled symbol, so the two marks on one cover read as one family. Tinted, not
/// coloured: the app's chrome is a neutral tint (`AppChrome.tint`), not a green "done".
///
/// The symbol is caller-supplied since each screen's projection decides which states a cover can
/// be in. A `nil` label leaves no accessibility element, for callers that already combine their
/// children into one utterance.
public struct CoverMarkView: View {
  public let systemImage: String
  public let label: String?

  public init(systemImage: String, label: String? = nil) {
    self.systemImage = systemImage
    self.label = label
  }

  public var body: some View {
    Image(systemName: systemImage)
      .font(WhirrTypeToken.caption.font.weight(.bold))
      .foregroundStyle(.tint)
      .modifier(CoverMarkDisc())
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label ?? "")
      .accessibilityHidden(label == nil)
  }
}

/// A count on a cover, on the same disc as the other marks: a circle for one digit, a capsule for
/// more. Silent, like the overlay that draws it; the tile speaks the count in its own value.
struct CoverCountMarkView: View {
  let text: String

  /// The stronger endpoint gives both the digits and the outline at least 4.5:1 on an opaque fill.
  nonisolated static func ink(on fill: WhirrRGBColor) -> WhirrRGBColor {
    let black = WhirrRGBColor(0, 0, 0)
    let white = WhirrRGBColor(1, 1, 1)
    return contrastRatio(black, fill) >= contrastRatio(white, fill) ? black : white
  }

  var body: some View {
    // The hidden symbol sizes the disc exactly as `CoverMarkView`'s, so one digit is a circle of
    // the same diameter and more digits only widen it. The digits add width, never height.
    ZStack {
      Image(systemName: "circle")
        .font(WhirrTypeToken.caption.font.weight(.bold))
        .hidden()
      Text(text)
        .font(WhirrTypeToken.caption.font.weight(.semibold).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .frame(height: 0)
    }
    .modifier(CoverMarkDisc(isPill: text.count > 1, isCount: true))
  }
}

/// The disc a cover mark sits on: the shared badge fill. On a drained dark wash
/// (`CoverWash.drainsDark`) the disc takes the cover's colour and the glyph the card's, so the
/// marks carry the colour the card gave up, as they do on the light card.
///
/// A single glyph keeps the circle; `isPill` stretches it to a capsule for a row of glyphs.
private struct CoverMarkDisc: ViewModifier {
  @Environment(\.lightCardBadgeFill) private var lightCardBadgeFill
  var isPill = false
  var isCount = false

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.drainedCoverWash) private var drainedCoverWash

  func body(content: Content) -> some View {
    if isPill {
      disc(content, in: Capsule())
    } else {
      disc(content, in: Circle())
    }
  }

  @ViewBuilder
  private func disc(_ content: Content, in shape: some InsettableShape) -> some View {
    let mark = WashInk.drainedMark(
      colorScheme: colorScheme, wash: drainedCoverWash,
      increasedContrast: colorSchemeContrast == .increased)
    if isCount {
      // Keep the backing opaque so bright artwork cannot wash out the small digits.
      let grey = BadgeFill.decide(
        colorScheme: colorScheme, reduceTransparency: true,
        increasedContrast: colorSchemeContrast == .increased
      ).white
      let fill = mark?.rgbColor ?? WhirrRGBColor(grey, grey, grey)
      let ink = CoverCountMarkView.ink(on: fill).color
      content
        .foregroundStyle(ink)
        .padding(WhirrSpacing.xxSmall)
        .background(shape.fill(fill.color))
        .overlay(shape.strokeBorder(ink, lineWidth: 1.5))
    } else if let lightCardBadgeFill {
      content
        .foregroundStyle(.black)
        .tint(.black)
        .padding(WhirrSpacing.xxSmall)
        .background(shape.fill(lightCardBadgeFill))
    } else if let drainedCoverWash, let mark {
      // The tint as well as the foreground: a state mark draws its glyph in the tint.
      content
        .foregroundStyle(drainedCoverWash.dark.color)
        .tint(drainedCoverWash.dark.color)
        .padding(WhirrSpacing.xxSmall)
        .background(shape.fill(mark.color))
    } else {
      content
        .padding(WhirrSpacing.xxSmall)
        .badgeBackground(in: shape)
    }
  }
}
