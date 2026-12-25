import ABSApi
import DesignSystem
import Foundation
import Persistence
import SwiftUI
import Testing
import UIKit

@testable import Whirr

/// A show tile's height must not depend on its text: a grid row of tiles with a one-line title or
/// no publisher beside a two-line title and a publisher would otherwise be ragged.
@MainActor
@Suite("Podcast show tile height")
struct PodcastShowTileHeightTests {
  private static let width: CGFloat = 164
  private static let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility2]

  @Test("title length and a missing publisher leave the tile's height unchanged")
  func textNeverChangesHeight() throws {
    for size in Self.sizes {
      let baseline = try height(title: "Show", author: "Publisher", size: size)
      #expect(baseline > 0)
      let longTitle = String(repeating: "A long podcast title ", count: 6)
      #expect(try height(title: longTitle, author: "Publisher", size: size) == baseline, "\(size)")
      #expect(try height(title: "Show", author: nil, size: size) == baseline, "\(size)")
      #expect(try height(title: longTitle, author: nil, size: size) == baseline, "\(size)")
    }
  }

  @Test("a reserved recovery line is as tall as a shown one")
  func reservedRecoveryLineMatchesShown() throws {
    for size in Self.sizes {
      let shown = try height(title: "Show", author: "Publisher", attentionRow: .shown, size: size)
      let reserved = try height(
        title: "Show", author: "Publisher", attentionRow: .reserved, size: size)
      #expect(shown == reserved, "\(size)")
      #expect(shown > (try height(title: "Show", author: "Publisher", size: size)), "\(size)")
    }
  }

  @Test("a Compact tile's height ignores its text, with and without a wash, and is shorter")
  func compactTextNeverChangesHeight() throws {
    let compactSizes: [DynamicTypeSize] = [.large, .xxxLarge]
    for wash in [nil, CoverWash.from(hue: 0.4, saturation: 0.8, brightness: 0.6)] {
      for size in compactSizes {
        let measure = { (title: String, author: String?) in
          try self.height(
            title: title, author: author, size: size, isCompact: true, wash: wash,
            width: PodcastShowGridDensity.compactTileWidth)
        }
        let baseline = try measure("Show", "Publisher")
        #expect(baseline > 0)
        let longTitle = String(repeating: "A long podcast title ", count: 6)
        #expect(try measure(longTitle, "Publisher") == baseline, "\(size) wash: \(wash != nil)")
        #expect(try measure("Show", nil) == baseline, "\(size) wash: \(wash != nil)")
        let standard = try height(
          title: "Show", author: "Publisher", size: size, wash: wash,
          width: PodcastShowGridDensity.compactTileWidth)
        #expect(baseline < standard, "\(size) wash: \(wash != nil)")
      }
    }
  }

  @Test func libraryRowSpeaksFullStatusAndExpandsAtAccessibilitySizes() throws {
    let server = try ABSServerConfig(url: #require(URL(string: "https://books.example.test")))
    let title = "A very long show about the history of the world in a hundred objects"
    let row = PodcastLibraryShowRow(
      show: ItemSummary(
        serverItemId: "rss:1", mediaKind: "podcast", title: title, author: "Publisher",
        durationSeconds: nil, category: .podcast, serverUpdatedAt: nil),
      coverClient: CoverImageClient(server: server), status: "250 unplayed, 2 in progress", onSelect: {})
    #expect(row.spokenLabel == "\(title), Publisher, 250 unplayed, 2 in progress")
    func measure(_ size: DynamicTypeSize) -> CGSize {
      let host = UIHostingController(
        rootView: row.frame(width: 288).environment(\.dynamicTypeSize, size))
      return host.sizeThatFits(in: CGSize(width: 288, height: CGFloat.greatestFiniteMagnitude))
    }
    let regular = measure(.large)
    let accessible = measure(.accessibility5)
    #expect(regular.height >= 68)
    #expect(accessible.width == regular.width)
    #expect(accessible.height > regular.height)
  }

  /// The row's cover mark is decorative, as a tile's is, so the row speaks the source it marks.
  @Test func libraryRowSpeaksItsSourceMark() throws {
    let server = try ABSServerConfig(url: #require(URL(string: "https://books.example.test")))
    let row = PodcastLibraryShowRow(
      show: ItemSummary(
        serverItemId: "abs-show", mediaKind: "podcast", title: "Show", author: "Publisher",
        durationSeconds: nil, category: .podcast, serverUpdatedAt: nil),
      coverClient: CoverImageClient(server: server), status: nil, sourceMark: .server, onSelect: {})
    #expect(row.spokenLabel == "Show, Publisher, \(PodcastsViewPresentation.serverProvenanceLabel)")
  }

  private func height(
    title: String, author: String?,
    attentionRow: PodcastsViewPresentation.ShowTileAttentionRow = .omitted,
    size: DynamicTypeSize, isCompact: Bool = false, wash: CoverWash? = nil,
    width: CGFloat? = nil
  ) throws -> CGFloat {
    let width = width ?? Self.width
    let server = try ABSServerConfig(url: #require(URL(string: "https://books.example.test")))
    let tile = PodcastShowTileView(
      show: ItemSummary(
        serverItemId: "show", mediaKind: "podcast", title: title, author: author,
        durationSeconds: nil, category: .podcast, serverUpdatedAt: nil),
      coverClient: CoverImageClient(server: server), cardSize: 160, wash: wash,
      attentionRow: attentionRow, isCompact: isCompact, onSelect: {})
    let host = UIHostingController(
      rootView: tile.frame(width: width).environment(\.dynamicTypeSize, size))
    return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
      .height
  }
}
