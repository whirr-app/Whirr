import DesignSystem
import SwiftUI
import Testing
import UIKit

@testable import Whirr

@MainActor
struct PodcastShowContrastTests {
  @Test("The archive line uses only the existing touch target height at default text size")
  func archiveLineHeight() throws {
    for width: CGFloat in [320, 402] {
      func height(count: Int) throws -> CGFloat {
        let header = PodcastShowEpisodeListHeader(
          filter: .all, palette: PodcastShowViewPresentation.palette(for: .neutral),
          onSelectFilter: { _ in }, archivedCount: count
        )
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(.large)
        return try #require(ImageRenderer(content: header).uiImage).size.height
      }
      let addedHeight = try height(count: 2) - height(count: 0)
      #expect(addedHeight == WhirrSpacing.xSmall + WhirrMetric.minimumTouchTarget)
    }
  }

  @Test("The archive count and both actions clear AA on light show pages")
  func archiveLine() throws {
    for hue in [0.0, 0.14, 0.38, 0.5, 0.67, 0.78, 0.93, nil] {
      let wash = CoverWash.from(hue: hue, saturation: hue == 0.38 ? 0.16 : 0.8, brightness: 0.7)
      let palette = PodcastShowViewPresentation.palette(for: wash)
      for showing in [false, true] {
        let header = PodcastShowEpisodeListHeader(
          filter: .all, palette: palette, onSelectFilter: { _ in },
          archivedCount: 2, isShowingArchived: showing
        )
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 400, height: WhirrMetric.minimumTouchTarget, alignment: .bottom)
        .clipped()
        .drawnOnCoverWash(palette.headerWash)
        .background(palette.headerWash?.pageColor ?? WhirrColorToken.editorialBackground.color)
        .environment(\.colorScheme, .light)
        .dynamicTypeSize(.large)
        let renderer = ImageRenderer(content: header)
        renderer.scale = 3
        let image = try #require(renderer.cgImage)
        let count = try contrast(image, columns: (image.width / 8)..<(image.width / 2))
        let action = try contrast(image, columns: (image.width / 2)..<image.width)
        #expect(count >= 4.5)
        #expect(action >= 4.5)
      }
    }
  }

  // Sample solid letter interiors in the bottom row, excluding the archive glyph and chips.
  private func contrast(_ image: CGImage, columns: Range<Int>) throws -> Double {
    let width = image.width
    let height = image.height
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    defer { withExtendedLifetime(context) {} }
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    func pixel(_ index: Int) -> WhirrRGBColor {
      WhirrRGBColor(
        Double(bytes[index]) / 255, Double(bytes[index + 1]) / 255, Double(bytes[index + 2]) / 255)
    }
    let ground = pixel((height - 1) * width * 4)
    var ratio = 1.0
    for y in 0..<height {
      for x in columns {
        ratio = max(ratio, contrastRatio(pixel((y * width + x) * 4), ground))
      }
    }
    return ratio
  }
}
