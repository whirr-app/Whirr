import SwiftUI

/// A sleep timer duration row's menu glyph: a clock face whose hands show that row's stop time,
/// drawn at the weight of the neighbouring SF Symbols. A native menu takes an image, not a live
/// view, so the face is rendered once per stop time as a template the menu tints like a symbol.
enum SleepTimerClockGlyph {
  static func image(at date: Date) -> Image {
    let renderer = ImageRenderer(
      content: Face(hands: SleepTimerMenuPresentation.clockHands(at: date)))
    renderer.scale = 3
    guard let uiImage = renderer.uiImage else { return Image(systemName: "clock") }
    return Image(uiImage: uiImage.withRenderingMode(.alwaysTemplate))
  }

  private struct Face: View {
    let hands: SleepTimerMenuPresentation.ClockHands

    var body: some View {
      Canvas { context, size in
        let line: CGFloat = 1.6
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2 - line / 2
        let dial = CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: dial), with: .color(.black), lineWidth: line)

        var handPath = Path()
        for (degrees, length) in [
          (hands.hourDegrees, radius * 0.48), (hands.minuteDegrees, radius * 0.7),
        ] {
          let radians = CGFloat(degrees) * .pi / 180
          handPath.move(to: center)
          handPath.addLine(
            to: CGPoint(x: center.x + sin(radians) * length, y: center.y - cos(radians) * length))
        }
        context.stroke(
          handPath, with: .color(.black), style: StrokeStyle(lineWidth: line, lineCap: .round))
      }
      .frame(width: 20, height: 20)
    }
  }
}
