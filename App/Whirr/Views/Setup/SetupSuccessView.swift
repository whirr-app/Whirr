import DesignSystem
import SwiftUI

/// The success state, covering the whole setup screen: a filled disc grows in and a checkmark
/// draws itself across it, then the shell replaces setup after `SetupFlowMotion.successHold`.
/// Under Reduce Motion everything is shown at once and only the screen's own fade remains.
struct SetupSuccessView: View {
  let animates: Bool
  let title: String

  @State private var discScale: CGFloat
  @State private var checkProgress: CGFloat
  @State private var titleOpacity: Double

  init(animates: Bool, title: String) {
    self.animates = animates
    self.title = title
    _discScale = State(initialValue: animates ? 0.4 : 1)
    _checkProgress = State(initialValue: animates ? 0 : 1)
    _titleOpacity = State(initialValue: animates ? 0 : 1)
  }

  var body: some View {
    ZStack {
      WhirrColorToken.groupedSurface.color
        .ignoresSafeArea()

      VStack(spacing: WhirrSpacing.large) {
        mark
        Text(title)
          .font(.title2.weight(.bold))
          .multilineTextAlignment(.center)
          .opacity(titleOpacity)
      }
      .padding(WhirrSpacing.large)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityIdentifier("setup.success")
    .task {
      guard animates else { return }
      withAnimation(.spring(duration: 0.45, bounce: 0.35)) { discScale = 1 }
      withAnimation(.easeOut(duration: 0.35).delay(0.18)) { checkProgress = 1 }
      withAnimation(.easeOut(duration: 0.3).delay(0.3)) { titleOpacity = 1 }
    }
  }

  private var mark: some View {
    ZStack {
      Circle()
        .fill(.tint)
        .shadow(color: Color.black.opacity(0.15), radius: 16, y: 8)
      SetupCheckmarkShape()
        .trim(from: 0, to: checkProgress)
        .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
        .padding(34)
    }
    .frame(width: 128, height: 128)
    .scaleEffect(discScale)
  }
}

/// A checkmark drawn as one open path, short stroke first, so trimming it draws it as a hand would.
struct SetupCheckmarkShape: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
    path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.37, y: rect.maxY - rect.height * 0.1))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.12))
    return path
  }
}
