import DesignSystem
import SwiftUI
import TestSupport
import Testing
import UIKit

/// The looping marquee draws its line in a hosted view of its own. These pin that the line's ink
/// follows an appearance change made while it loops, as the mini-player title must when the
/// system switches between light and dark.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct MarqueeLoopAppearanceTests {
  private static let bounds = CGRect(x: 0, y: 0, width: 160, height: 60)

  @Test("A looping line's ink follows a switch from light to dark and back")
  func loopingInkFollowsAppearance() async {
    await withKeyWindow(bounds: Self.bounds) { scope in
      let host = scope.host(AppearanceProbe(isActive: true))
      scope.window.overrideUserInterfaceStyle = .light

      let looping = await awaitCondition("the line loops in its hosted view") {
        Self.containsLoopView(host.view)
      }
      #expect(looping == .observed)
      await Self.expectInkFollowsAppearance(in: scope.window, host: host.view)
    }
  }

  /// The control: the same probe at rest draws in SwiftUI's own tree, so a failure here is the
  /// probe's, not the loop's.
  @Test("A resting line's ink follows a switch from light to dark and back")
  func restingInkFollowsAppearance() async {
    await withKeyWindow(bounds: Self.bounds) { scope in
      let host = scope.host(AppearanceProbe(isActive: false))
      scope.window.overrideUserInterfaceStyle = .light
      #expect(Self.containsLoopView(host.view) == false)
      await Self.expectInkFollowsAppearance(in: scope.window, host: host.view)
    }
  }

  private static func expectInkFollowsAppearance(in window: UIWindow, host: UIView) async {
    #expect(await awaitInk(.dark, in: host) == .observed, "light: dark ink")
    window.overrideUserInterfaceStyle = .dark
    #expect(await awaitInk(.light, in: host) == .observed, "dark: light ink")
    window.overrideUserInterfaceStyle = .light
    #expect(await awaitInk(.dark, in: host) == .observed, "light again: dark ink")
  }

  // MARK: - Helpers

  private enum Ink { case dark, light }

  /// Mirrors the mini player: the presenting shell's scheme is read above and pinned on the
  /// content, which draws in `.primary` ink, over a mid-grey that neither ink matches.
  private struct AppearanceProbe: View {
    let isActive: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      MarqueeText(
        "A title long enough that it cannot fit and has to loop",
        font: .system(size: 22, weight: .heavy), isActive: isActive, ink: .primary
      )
      .frame(width: 120)
      .environment(\.colorScheme, colorScheme)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(white: 0.5))
    }
  }

  private static func awaitInk(_ ink: Ink, in view: UIView) async -> TestWaitOutcome {
    await awaitCondition(
      "the line draws \(ink) ink", timeout: 2,
      observing: { "luma range \(lumaRange(of: view))" },
      until: {
        let range = lumaRange(of: view)
        return switch ink {
        case .dark: range.min < 60 && range.max < 160
        case .light: range.max > 200 && range.min > 100
        }
      })
  }

  private static func containsLoopView(_ view: UIView) -> Bool {
    String(describing: type(of: view)) == "MarqueeLoopView"
      || view.subviews.contains(where: containsLoopView)
  }

  /// The darkest and lightest luma drawn, in 0...255. The mid-grey ground sits at about 128, so
  /// text ink pulls one end of the range away from it.
  private static func lumaRange(of view: UIView) -> (min: Int, max: Int) {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
      view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
    }
    guard let cg = image.cgImage else { return (128, 128) }
    let width = cg.width
    let height = cg.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return (128, 128) }
    context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

    var low = 255
    var high = 0
    for offset in stride(from: 0, to: pixels.count, by: 4) {
      let luma =
        (299 * Int(pixels[offset]) + 587 * Int(pixels[offset + 1]) + 114 * Int(pixels[offset + 2]))
        / 1000
      low = min(low, luma)
      high = max(high, luma)
    }
    return (low, high)
  }
}
