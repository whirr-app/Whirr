import SwiftUI

/// What an episode row's play pill says and draws. The App builds it, since the durations it
/// prints are formatted there; DesignSystem draws it and never decides what a tap does.
public struct PodcastEpisodePlayPillState: Sendable, Equatable {
  /// The leading mark. `played` replaces the play glyph on a finished episode, so the pill says
  /// "done" rather than offering a resume that would land at the end.
  public enum Glyph: Sendable, Equatable, CaseIterable {
    case play
    case pause
    case played

    public var systemImage: String {
      switch self {
      case .play: "play.fill"
      case .pause: "pause.fill"
      case .played: "checkmark"
      }
    }
  }

  /// The pill's width comes from its class, not its text, so pills of one class line up down the
  /// list and a ticking remainder never makes the pill breathe. An episode in flight carries a bar
  /// as well, so its class is wider.
  public enum WidthClass: Sendable, Equatable, CaseIterable {
    case idle
    case inFlight

    /// The widest labels each class must hold. They are measured hidden in the pill's own font,
    /// so the width scales with Dynamic Type; they are never shown.
    public var templates: [String] {
      switch self {
      case .idle: ["10h 59m", "Played", "Play"]
      case .inFlight: ["10h 59m left", "Resume", "Pause"]
      }
    }

    public var drawsBar: Bool { self == .inFlight }
  }

  public let glyph: Glyph
  public let text: String
  /// How far through the episode is, drawn as a bar only part way through.
  public let progressFraction: Double?
  public let widthClass: WidthClass
  /// The tap, named as a verb with what it acts on: "Play, 1 hour 17 minutes", "Pause".
  public let accessibilityLabel: String

  public init(
    glyph: Glyph, text: String, progressFraction: Double? = nil, widthClass: WidthClass,
    accessibilityLabel: String
  ) {
    self.glyph = glyph
    self.text = text
    self.progressFraction = progressFraction
    self.widthClass = widthClass
    self.accessibilityLabel = accessibilityLabel
  }

  /// A bar means "part way through": neither end draws one, and a played episode never does,
  /// whatever position it was marked done at.
  public var visibleProgressFraction: Double? {
    // NaN fails both comparisons, so it draws no bar.
    guard glyph != .played, widthClass.drawsBar, let progressFraction,
      progressFraction > 0, progressFraction < 1
    else { return nil }
    return progressFraction
  }

  /// A finished episode's label recedes; the accent is for what to hear next. Its check keeps the
  /// accent, see `PodcastEpisodePlayPill.glyphInk`.
  public var isAccented: Bool { glyph != .played }

  /// What the pill morphs on: the tap it offers and its width class. The text and the bar tick
  /// with the playhead and are left out, so a tick never restarts the morph.
  public struct MorphKey: Hashable, Sendable {
    public let glyph: Glyph
    public let widthClass: WidthClass
  }

  public var morphKey: MorphKey { MorphKey(glyph: glyph, widthClass: widthClass) }
}

/// The episode row's play control: a capsule naming what a tap does and how long it takes. A flat
/// fill rather than glass, since podcast content surfaces never use glass: on a hued light wash a
/// deeper shade of the wash, elsewhere the shared translucent fill (`WashFill.control`).
public struct PodcastEpisodePlayPill: View {
  public let state: PodcastEpisodePlayPillState
  /// The page's mark colour, used for the glyph, bar and text while the pill is accented.
  public let accent: Color?
  public let action: () -> Void

  public static let barWidth: CGFloat = 20

  /// The episode card's play button motion, so the row's pill and the card's button change alike.
  public static func morphAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .snappy(duration: 0.28)
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  public let minimumTouchHeight: CGFloat = WhirrMetric.minimumTouchTarget

  public init(state: PodcastEpisodePlayPillState, accent: Color?, action: @escaping () -> Void) {
    self.state = state
    self.accent = accent
    self.action = action
  }

  /// The ink before the wash adjusts it: the accent for an episode still to hear, the receding
  /// secondary ink for a played one, and primary ink on a screen with no accent.
  public var ink: Color? { state.isAccented ? accent : nil }

  /// The glyph's ink: the accent in every state. A played page otherwise loses the cover's colour
  /// entirely, and the check alone is small enough not to compete with what is still to hear.
  public var glyphInk: Color? { accent }

  public var body: some View {
    Button(action: action) {
      ZStack {
        // The class's templates set the width; the visible label sits centred over them.
        ForEach(state.widthClass.templates, id: \.self) { template in
          PodcastEpisodePlayPillLabel(
            glyph: .play, text: template,
            barFraction: state.widthClass.drawsBar ? 0.5 : nil, ink: ink, glyphInk: glyphInk,
            isAccented: true
          )
          .hidden()
        }
        PodcastEpisodePlayPillLabel(
          glyph: state.glyph, text: state.text, barFraction: state.visibleProgressFraction,
          ink: ink, glyphInk: glyphInk, isAccented: state.isAccented)
      }
      // The unselected filter chip's capsule, so the page's two pill shapes share one fill.
      .padding(.horizontal, WhirrSpacing.small)
      .padding(.vertical, WhirrSpacing.xSmall)
      .background(WashFill.control, in: Capsule())
      // Outside the capsule, so the capsule grows with the template swap rather than jumping.
      .animation(Self.morphAnimation(reduceMotion: reduceMotion), value: state.morphKey)
      .frame(minHeight: minimumTouchHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(PodcastEpisodePlayPillButtonStyle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(state.accessibilityLabel)
    .accessibilityAddTraits(.isButton)
  }
}

/// One line of the pill: glyph, optional bar, text. The template copies and the visible label are
/// the same view, so the measured width is exactly the drawn one.
private struct PodcastEpisodePlayPillLabel: View {
  let glyph: PodcastEpisodePlayPillState.Glyph
  let text: String
  let barFraction: Double?
  let ink: Color?
  let glyphInk: Color?
  let isAccented: Bool

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.isOnCoverWash) private var isOnCoverWash
  @Environment(\.drainedCoverWash) private var drainedCoverWash
  @Environment(\.coverWash) private var coverWash
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: WhirrSpacing.xxSmall + 2) {
      Image(systemName: glyph.systemImage)
        .imageScale(.small)
        .foregroundStyle(accentStyle(glyphInk))
        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
      if let barFraction {
        PlaybackProgressBar(fraction: barFraction, tint: ink ?? PlaybackProgressBar.progressTint)
          .frame(width: PodcastEpisodePlayPill.barWidth)
          .transition(.opacity)
          .accessibilityHidden(true)
      }
      Text(text)
        .contentTransition(reduceMotion ? .identity : .interpolate)
        .lineLimit(1)
        .monospacedDigit()
        .foregroundStyle(isAccented ? accentStyle(ink) : AnyShapeStyle(WashInk.secondary))
    }
    .font(WhirrTypeToken.caption.font.weight(.semibold))
  }

  private func accentStyle(_ ink: Color?) -> AnyShapeStyle {
    guard let ink else { return AnyShapeStyle(.primary) }
    // On a hued light wash the pill sits on a deeper shade of it, so the accent is moved as far as
    // caption text needs there.
    if let wash = WashInk.lightWash(
      colorScheme: colorScheme, wash: coverWash,
      increasedContrast: colorSchemeContrast == .increased),
      let accent = wash.lightAccent, wash.lightControlFill != nil
    {
      return AnyShapeStyle(wash.lightControlMark(accent.rgbColor).color)
    }
    // On a dark wash an accent of the cover's own hue stops reading, so the pill takes the shared
    // ink there, exactly as the progress bar does.
    return AnyShapeStyle(
      PlaybackProgressBar.resolvedTint(
        ink, colorScheme: colorScheme, isOnWash: isOnCoverWash,
        drainedMark: WashInk.drainedMark(
          colorScheme: colorScheme, wash: drainedCoverWash,
          increasedContrast: colorSchemeContrast == .increased)))
  }
}

/// Dims on press, and recedes while disabled, without the plain style's tap-through to the row.
private struct PodcastEpisodePlayPillButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }
}
