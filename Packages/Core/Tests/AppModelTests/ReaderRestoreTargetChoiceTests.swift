import Foundation
import ReaderCore
import Testing

@testable import AppModel

/// Which stored value reopens the book.
@Suite struct ReaderRestoreTargetChoiceTests {
  private static let cfi = "epubcfi(/6/8!/4/10/1:0)"
  private static let position = ReadingPosition(
    href: "chapter3.xhtml", progression: 0.4, totalProgression: 0.3)
  private static var positionJSON: String {
    String(decoding: try! JSONEncoder().encode(position), as: UTF8.self)
  }

  @Test func thisDevicesPositionWinsOverAServerCFI() {
    #expect(
      ReaderRestoreTarget.choose(
        readingPositionJSON: Self.positionJSON, ebookProgress: 0.3, ebookLocation: Self.cfi)
        == .position(Self.position))
  }

  @Test func aParsableCFICarriesTheFraction() {
    #expect(
      ReaderRestoreTarget.choose(
        readingPositionJSON: nil, ebookProgress: 0.3, ebookLocation: Self.cfi)
        == .serverLocation(cfi: Self.cfi, totalProgression: 0.3))
    #expect(
      ReaderRestoreTarget.choose(readingPositionJSON: nil, ebookProgress: nil, ebookLocation: Self.cfi)
        == .serverLocation(cfi: Self.cfi, totalProgression: nil))
  }

  @Test func anUnparsableCFIFallsBackToTheFraction() {
    for location in ["epubcfi(/6/8)", "chapter3.xhtml", ""] {
      #expect(
        ReaderRestoreTarget.choose(
          readingPositionJSON: nil, ebookProgress: 0.3, ebookLocation: location)
          == .totalProgression(0.3))
    }
  }

  @Test func anUndecodablePositionIsSkipped() {
    #expect(
      ReaderRestoreTarget.choose(
        readingPositionJSON: "{", ebookProgress: 0.3, ebookLocation: Self.cfi)
        == .serverLocation(cfi: Self.cfi, totalProgression: 0.3))
  }

  @Test func anEmptyRowHasNoTarget() {
    #expect(
      ReaderRestoreTarget.choose(readingPositionJSON: nil, ebookProgress: nil, ebookLocation: nil)
        == nil)
  }
}
