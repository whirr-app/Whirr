import SwiftUI

/// The setup sheet's picture of the mechanism: a stretch heard in one episode, the same audio
/// found in the next, and the playhead jumping it. Decorative fixed bars, not real audio.
///
/// Only opacity, colour, offset and scale animate, so no frame of the loop needs a layout pass.
/// `PhaseAnimator` stops when the sheet goes.
struct AdSkipSetupAnimation: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if reduceMotion {
        AdSkipSetupAnimationFrame(phase: .skipped)
      } else {
        PhaseAnimator(AdSkipSetupAnimationPhase.allCases) { phase in
          AdSkipSetupAnimationFrame(phase: phase)
        } animation: { phase in
          phase.animation
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(AdSkipSetupPresentation.animationLabel)
  }
}

/// About seven seconds a loop: each phase's animation, with its hold as a delay, sets how long
/// the phase before it stays up.
enum AdSkipSetupAnimationPhase: CaseIterable, Comparable {
  case listening
  case heard
  case matched
  case skipped

  /// Bars 14 to 21 of 36: the repeated stretch, the same in both episodes.
  static let stretch = 14..<22
  static let barCount = 36

  var animation: Animation {
    switch self {
    case .listening: .easeInOut(duration: 0.6).delay(2.2)
    case .heard: .easeInOut(duration: 0.5).delay(0.8)
    case .matched: .easeInOut(duration: 0.9).delay(1.0)
    case .skipped: .snappy(duration: 0.35).delay(0.9)
    }
  }

  /// Where the playhead sits along the second episode, as a fraction of its width.
  var playhead: Double {
    switch self {
    case .listening: 0.04
    case .heard: 0.2
    case .matched: Double(Self.stretch.lowerBound) / Double(Self.barCount)
    case .skipped: Double(Self.stretch.upperBound) / Double(Self.barCount)
    }
  }

  /// Nil once skipped, when the receipt takes the caption's place.
  var caption: Int? {
    switch self {
    case .listening, .heard: 0
    case .matched: 1
    case .skipped: nil
    }
  }
}

struct AdSkipSetupAnimationFrame: View {
  let phase: AdSkipSetupAnimationPhase

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      AdSkipSetupStrip(
        label: AdSkipSetupPresentation.firstEpisode, isLit: phase >= .heard, isSkipped: false,
        playhead: nil)
      AdSkipSetupStrip(
        label: AdSkipSetupPresentation.secondEpisode, isLit: phase >= .matched,
        isSkipped: phase == .skipped, playhead: phase.playhead)
      // One line at a time: a blur replace never leaves two captions legible together, as a
      // cross-fade of stacked lines did.
      ZStack {
        line
          .id(phase.caption ?? -1)
          .transition(.blurReplace)
      }
      .frame(maxWidth: .infinity, minHeight: 32)
      .padding(.top, 4)
    }
  }
}

extension AdSkipSetupAnimationFrame {
  @ViewBuilder
  private var line: some View {
    if let caption = phase.caption {
      Text(AdSkipSetupPresentation.captions[caption])
        .font(.subheadline.weight(.medium))
    } else {
      Text(AdSkipSetupPresentation.receipt)
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
    }
  }
}

private struct AdSkipSetupStrip: View {
  let label: String
  let isLit: Bool
  let isSkipped: Bool
  let playhead: Double?

  /// Fixed and decorative: a waveform's silhouette, not any episode's audio.
  private static let heights: [CGFloat] = (0..<AdSkipSetupAnimationPhase.barCount).map { index in
    let wave = sin(Double(index) * 0.9) * 0.3 + sin(Double(index) * 2.3) * 0.2
    return CGFloat(max(0.15, 0.5 + wave))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label)
        .font(.caption)
        .foregroundStyle(.secondary)
      HStack(alignment: .center, spacing: 2) {
        ForEach(0..<AdSkipSetupAnimationPhase.barCount, id: \.self) { index in
          let inStretch = AdSkipSetupAnimationPhase.stretch.contains(index)
          Capsule()
            .fill(inStretch && isLit ? AppChrome.brandTint : Color.secondary.opacity(0.35))
            .frame(height: 28)
            .scaleEffect(x: 1, y: Self.heights[index], anchor: .center)
            .opacity(inStretch && isSkipped ? 0.3 : 1)
        }
      }
      .frame(height: 28)
      .overlay(alignment: .leading) {
        if let playhead {
          GeometryReader { geometry in
            Capsule()
              .fill(Color.primary)
              .frame(width: 2, height: 36)
              .offset(x: geometry.size.width * playhead, y: -4)
          }
        }
      }
    }
  }
}
