import DesignSystem
import SwiftUI

/// Owned by the settings page so recycling a form row cannot restart the example.
struct AdSkipExamplePlayback {
  static let duration = 1.9
  private var hasAppeared = false
  private(set) var started: Date?

  mutating func start(reduceMotion: Bool, replay: Bool = false) {
    defer { hasAppeared = true }
    guard !reduceMotion, replay || !hasAppeared else { return }
    started = .now
  }

  mutating func stop() {
    started = nil
  }
}

struct AdSkipExample: View {
  @Binding var playback: AdSkipExamplePlayback
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if reduceMotion {
        waveform
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Playback skips a recognised ad.")
      } else {
        Button {
          playback.start(reduceMotion: reduceMotion, replay: true)
        } label: {
          waveform.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Replay ad skip example")
        .accessibilityHint("Playback skips a recognised ad.")
      }
    }
    .onAppear { playback.start(reduceMotion: reduceMotion) }
    .onChange(of: reduceMotion) { _, _ in playback.stop() }
    .onDisappear { playback.stop() }
    .task(id: playback.started) {
      guard playback.started != nil else { return }
      try? await Task.sleep(for: .seconds(AdSkipExamplePlayback.duration))
      if !Task.isCancelled { playback.stop() }
    }
  }

  private var waveform: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      ZStack(alignment: .topLeading) {
        bars
          .frame(width: width, height: 54)
          .offset(y: 24)
        arrow(width: width)
          .stroke(AppChrome.brandTint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        if let start = playback.started, !reduceMotion {
          TimelineView(.animation) { timeline in
            Circle()
              .fill(.primary)
              .frame(width: 8, height: 8)
              .position(playhead(at: timeline.date.timeIntervalSince(start), width: width))
          }
        }
      }
    }
    .frame(maxWidth: 310)
    .frame(height: 80)
  }

  private static let heights: [CGFloat] = [
    8, 14, 23, 12, 32, 45, 22, 13, 18, 31, 43, 53, 32, 24, 13, 20, 32, 19,
    12, 7, 14, 26, 36, 20, 27, 18, 10, 17, 24, 13, 29,
    19, 8, 14, 24, 44, 32, 19, 11, 20, 29, 48, 54, 34, 16, 26, 17, 11, 6,
  ]

  private var bars: some View {
    HStack(spacing: 2) {
      ForEach(Self.heights.indices, id: \.self) { index in
        Capsule()
          .fill((18...30).contains(index) ? Color.secondary.opacity(0.45) : AppChrome.brandTint)
          .frame(height: Self.heights[index])
      }
    }
  }

  private func arrow(width: CGFloat) -> Path {
    let end = width * 0.63
    return Path { path in
      path.move(to: CGPoint(x: width * 0.37, y: 32))
      path.addQuadCurve(to: CGPoint(x: end, y: 32), control: CGPoint(x: width / 2, y: -20))
      path.move(to: CGPoint(x: end - 10, y: 29))
      path.addLine(to: CGPoint(x: end, y: 32))
      path.addLine(to: CGPoint(x: end + 1, y: 22))
    }
  }

  /// The middle 400 ms trace the same quadratic curve as the arrow, extended to the bars.
  private func playhead(at seconds: Double, width: CGFloat) -> CGPoint {
    let t = min(max(seconds, 0), AdSkipExamplePlayback.duration)
    if t < 0.75 { return CGPoint(x: width * 0.325 * t / 0.75, y: 51) }
    if t > 1.15 { return CGPoint(x: width * (0.675 + 0.325 * (t - 1.15) / 0.75), y: 51) }
    let jump = (t - 0.75) / 0.4
    return CGPoint(x: width * (0.325 + 0.35 * jump), y: 51 - 180 * jump * (1 - jump))
  }
}
