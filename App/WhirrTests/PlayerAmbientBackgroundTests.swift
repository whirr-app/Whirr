import SwiftUI
import Testing

@testable import Whirr

@MainActor
struct PlayerAmbientBackgroundTests {
  @Test(arguments: [CGSize(width: 390, height: 844), CGSize(width: 1366, height: 1024)])
  func onlyLightPadLiftsTheArtworkRegion(size: CGSize) throws {
    let light = try samples(.light, idiom: .pad, size: size)
    #expect(light.artwork > light.edge + 10)
    #expect(abs(light.edge - 128) <= 2)
    let dark = try samples(.dark, idiom: .pad, size: size)
    #expect(dark.artwork == dark.edge)
    #expect(abs(dark.edge - 128) <= 2)
  }

  @Test(arguments: [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)])
  func phoneKeepsFlatColour(size: CGSize) throws {
    for scheme in [ColorScheme.light, .dark] {
      let phone = try samples(
        scheme, idiom: .phone, size: size, sideBySide: size.width > size.height)
      #expect(phone.artwork == phone.edge)
      #expect(abs(phone.edge - 128) <= 2)
    }
  }

  @Test func shortPadWindowLiftsTheLeftColumn() throws {
    let light = try samples(
      .light, idiom: .pad, size: CGSize(width: 844, height: 390), sideBySide: true)
    #expect(light.artwork > light.edge + 10)
    #expect(abs(light.edge - 128) <= 2)
  }

  private func samples(
    _ scheme: ColorScheme, idiom: UIUserInterfaceIdiom, size: CGSize, sideBySide: Bool = false
  ) throws
    -> (artwork: Int, edge: Int)
  {
    let renderer = ImageRenderer(
      content: PlayerAmbientBackground(
        background: Color(.sRGB, white: 0.5, opacity: 1), isSideBySide: sideBySide, idiom: idiom
      )
      .frame(width: size.width, height: size.height)
      .environment(\.colorScheme, scheme))
    let image = try #require(renderer.cgImage)
    let context = try #require(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(origin: .zero, size: size))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    func sample(x: Int, y: Int) -> Int {
      Int(bytes[y * context.bytesPerRow + x * 4])
    }
    if sideBySide {
      return (
        sample(x: image.width / 4, y: image.height / 2),
        sample(x: image.width - 1, y: image.height / 2)
      )
    }
    return (sample(x: image.width / 2, y: image.height / 3), sample(x: 0, y: image.height - 1))
  }
}
